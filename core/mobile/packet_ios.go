//go:build (ios || darwin) && with_gvisor

package mobile

import (
	"context"
	"encoding/hex"
	"errors"
	"net"
	"net/netip"
	"strconv"
	"sync"

	"github.com/sagernet/gvisor/pkg/buffer"
	"github.com/sagernet/gvisor/pkg/tcpip"
	"github.com/sagernet/gvisor/pkg/tcpip/header"
	"github.com/sagernet/gvisor/pkg/tcpip/link/channel"
	"github.com/sagernet/gvisor/pkg/tcpip/stack"
	tunpkg "github.com/sagernet/sing-tun"
	singbuf "github.com/sagernet/sing/common/buf"
	M "github.com/sagernet/sing/common/metadata"
	N "github.com/sagernet/sing/common/network"

	coretun "github.com/dayanvpn/dayanvpn/core/internal/tun"
)

var packetBridge = &iosPacketBridge{}

type iosPacketBridge struct {
	mu      sync.Mutex
	running bool
	cancel  context.CancelFunc
	stack   tunpkg.Stack
	tun     *iosPacketTun
	statsTx uint64
	statsRx uint64
	dns     *coretun.FakeDNS
	dialer  coretun.Dialer
	udpDial coretun.UDPDialer
}

type iosPacketTun struct {
	ctx      context.Context
	cancel   context.CancelFunc
	endpoint *channel.Endpoint
	out      chan []byte
	mtu      uint32
	closed   chan struct{}
	close    sync.Once
}

func (t *iosPacketTun) Read(p []byte) (int, error) {
	select {
	case pkt := <-t.out:
		n := copy(p, pkt)
		return n, nil
	case <-t.ctx.Done():
		return 0, net.ErrClosed
	case <-t.closed:
		return 0, net.ErrClosed
	}
}

func (t *iosPacketTun) Write(p []byte) (int, error) {
	return t.WritePacketBytes(p)
}

func (t *iosPacketTun) WritePacketBytes(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	protocol := header.IPv4ProtocolNumber
	if p[0]>>4 == 6 {
		protocol = header.IPv6ProtocolNumber
	}
	pkt := stack.NewPacketBuffer(stack.PacketBufferOptions{
		Payload: buffer.MakeWithData(append([]byte(nil), p...)),
	})
	pkt.NetworkProtocolNumber = protocol
	t.endpoint.InjectInbound(protocol, pkt)
	pkt.DecRef()
	return len(p), nil
}

func (t *iosPacketTun) Name() (string, error) { return "packet-tunnel", nil }
func (t *iosPacketTun) Start() error          { return nil }
func (t *iosPacketTun) Close() error {
	t.close.Do(func() {
		t.cancel()
		close(t.closed)
		t.endpoint.Close()
	})
	return nil
}
func (t *iosPacketTun) UpdateRouteOptions(tunpkg.Options) error { return nil }

func (t *iosPacketTun) NewEndpoint() (stack.LinkEndpoint, stack.NICOptions, error) {
	return t.endpoint, stack.NICOptions{}, nil
}

func (t *iosPacketTun) WritePacket(pkt *stack.PacketBuffer) (int, error) {
	var total int
	for _, view := range pkt.AsSlices() {
		p := append([]byte(nil), view...)
		select {
		case t.out <- p:
			total += len(p)
		case <-t.ctx.Done():
			return total, net.ErrClosed
		case <-t.closed:
			return total, net.ErrClosed
		}
	}
	return total, nil
}

type iosPacketHandler struct{ bridge *iosPacketBridge }

func (h *iosPacketHandler) JudgeFlow(network uint8, source, destination netip.AddrPort, _ []byte) tunpkg.FlowVerdict {
	if network == 6 {
		return tunpkg.FlowVerdict{Action: tunpkg.ActionAccept}
	}
	if network == 17 {
		if destination.Port() == 53 {
			return tunpkg.FlowVerdict{Action: tunpkg.ActionHijackDNS}
		}
		return tunpkg.FlowVerdict{Action: tunpkg.ActionAccept}
	}
	return tunpkg.FlowVerdict{Action: tunpkg.ActionReject}
}

func (h *iosPacketHandler) NewDNSPacket(payload []byte, _, destination M.Socksaddr, writer N.PacketWriter) {
	reply, err := h.bridge.dns.Answer(payload)
	if err != nil {
		return
	}
	_ = writer.WritePacket(singbuf.As(reply), destination)
}

func (h *iosPacketHandler) NewConnectionEx(ctx context.Context, conn net.Conn, source, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	if h.bridge.dialer == nil {
		_ = conn.Close()
		if onClose != nil {
			onClose(errors.New("packet tunnel proxy is unavailable"))
		}
		return
	}
	target, ok := h.bridge.dns.Target(destination.AddrPort())
	if !ok {
		_ = conn.Close()
		if onClose != nil {
			onClose(errors.New("unknown DNS target"))
		}
		return
	}
	go func() {
		proxyConn, err := h.bridge.dialer(ctx, target)
		if err != nil {
			_ = conn.Close()
			if onClose != nil {
				onClose(err)
			}
			return
		}
		coretun.Relay(conn, proxyConn)
		if onClose != nil {
			onClose(nil)
		}
	}()
	_ = source
}

func (h *iosPacketHandler) NewPacketConnectionEx(ctx context.Context, conn N.PacketConn, source, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	go h.bridge.relayUDP(ctx, conn, source, destination, onClose)
}

func (b *iosPacketBridge) relayUDP(ctx context.Context, conn N.PacketConn, source, destination M.Socksaddr, onClose N.CloseHandlerFunc) {
	association, err := b.udpDial(ctx)
	if err != nil {
		_ = conn.Close()
		if onClose != nil {
			onClose(err)
		}
		return
	}
	defer association.Close()
	defer conn.Close()

	readDone := make(chan struct{})
	go func() {
		defer close(readDone)
		buf := make([]byte, 65535)
		for {
			packet := singbuf.With(buf)
			dest, err := conn.ReadPacket(packet)
			n := packet.Len()
			if err != nil {
				return
			}
			target, ok := b.dns.Target(dest.AddrPort())
			if !ok {
				continue
			}
			_ = association.Send(target, buf[:n])
		}
	}()

	reply := make([]byte, 65535)
	for {
		n, from, err := association.Recv(reply)
		if err != nil {
			select {
			case <-ctx.Done():
				break
			default:
			}
			break
		}
		host, portText, err := net.SplitHostPort(from)
		if err != nil {
			continue
		}
		port, err := strconv.ParseUint(portText, 10, 16)
		if err != nil {
			continue
		}
		addr, err := netip.ParseAddr(host)
		if err != nil {
			continue
		}
		_ = conn.WritePacket(singbuf.As(reply[:n]), M.SocksaddrFromNetIP(netip.AddrPortFrom(addr, uint16(port))))
	}
	<-readDone
	if onClose != nil {
		onClose(nil)
	}
	_ = source
	_ = destination
}

// PacketStart starts the real Go userspace TCP/IP stack and SOCKS bridge for
// packets supplied by Apple's NEPacketTunnelFlow.
func PacketStart(mtu int32) error {
	packetBridge.mu.Lock()
	defer packetBridge.mu.Unlock()
	if packetBridge.running {
		return nil
	}
	mu.Lock()
	d := running
	mu.Unlock()
	if d == nil {
		return errors.New("the Go core does not run")
	}
	addr, user, password, err := d.OpenTunListener()
	if err != nil {
		return err
	}
	dialer, err := coretun.SOCKS5Dialer(addr, user, password)
	if err != nil {
		return err
	}
	udpDial := func(ctx context.Context) (*coretun.UDPAssociation, error) {
		return coretun.SOCKS5Associate(ctx, addr, user, password)
	}
	ctx, cancel := context.WithCancel(context.Background())
	endpoint := channel.New(1024, uint32(mtu), "")
	packetTun := &iosPacketTun{
		ctx: ctx, cancel: cancel, endpoint: endpoint,
		out: make(chan []byte, 4096), mtu: uint32(mtu),
		closed: make(chan struct{}),
	}
	bridge := packetBridge
	bridge.cancel = cancel
	bridge.tun = packetTun
	bridge.dns = coretun.NewDesktopFakeDNS()
	bridge.dialer = dialer
	bridge.udpDial = udpDial
	bridge.statsTx = 0
	bridge.statsRx = 0

	options := tunpkg.Options{
		Name:         "packet-tunnel",
		MTU:          uint32(mtu),
		Inet4Address: []netip.Prefix{netip.MustParsePrefix("172.19.0.1/30")},
		Inet6Address: []netip.Prefix{netip.MustParsePrefix("fdfe:dcba:9876::1/126")},
		DNSMode:      tunpkg.DNSModeHijack,
		DNSAddress:   []netip.Addr{netip.MustParseAddr("172.19.0.2")},
	}
	s, err := tunpkg.NewStack("gvisor", tunpkg.StackOptions{
		Context:    ctx,
		Tun:        packetTun,
		TunOptions: options,
		UDPTimeout: 0,
		Handler:    &iosPacketHandler{bridge: bridge},
	})
	if err != nil {
		cancel()
		return err
	}
	if err := s.Start(); err != nil {
		cancel()
		return err
	}
	bridge.stack = s
	bridge.running = true
	return nil
}

// PacketWrite injects one IP packet read from NEPacketTunnelFlow.
func PacketWrite(data []byte) error {
	packetBridge.mu.Lock()
	t := packetBridge.tun
	running := packetBridge.running
	packetBridge.statsRx += uint64(len(data))
	packetBridge.mu.Unlock()
	if !running || t == nil {
		return errors.New("the iOS packet tunnel is not running")
	}
	_, err := t.WritePacketBytes(data)
	return err
}

// PacketWriteHex accepts one hexadecimal-encoded IP packet from Swift.
func PacketWriteHex(encoded string) error {
	packet, err := hex.DecodeString(encoded)
	if err != nil {
		return err
	}
	return PacketWrite(packet)
}

// PacketRead returns one IP packet generated for NEPacketTunnelFlow, or nil.
func PacketRead() []byte {
	packetBridge.mu.Lock()
	t := packetBridge.tun
	running := packetBridge.running
	packetBridge.mu.Unlock()
	if !running || t == nil {
		return nil
	}
	select {
	case packet := <-t.out:
		packetBridge.mu.Lock()
		packetBridge.statsTx += uint64(len(packet))
		packetBridge.mu.Unlock()
		return packet
	default:
		return nil
	}
}

// PacketReadHex returns one hexadecimal-encoded IP packet, or "".
func PacketReadHex() string {
	packet := PacketRead()
	if len(packet) == 0 {
		return ""
	}
	return hex.EncodeToString(packet)
}

// PacketRunning reports whether the Go packet bridge is started.
func PacketRunning() bool {
	packetBridge.mu.Lock()
	defer packetBridge.mu.Unlock()
	return packetBridge.running
}

// PacketStats returns "txBytes,rxBytes".
func PacketStats() string {
	packetBridge.mu.Lock()
	defer packetBridge.mu.Unlock()
	return strconv.FormatUint(packetBridge.statsTx, 10) + "," + strconv.FormatUint(packetBridge.statsRx, 10)
}

// PacketStop closes the Go packet bridge and listener.
func PacketStop() {
	packetBridge.mu.Lock()
	if !packetBridge.running {
		packetBridge.mu.Unlock()
		return
	}
	s := packetBridge.stack
	t := packetBridge.tun
	cancel := packetBridge.cancel
	packetBridge.running = false
	packetBridge.stack = nil
	packetBridge.tun = nil
	packetBridge.mu.Unlock()
	if s != nil {
		_ = s.Close()
	}
	if t != nil {
		_ = t.Close()
	}
	if cancel != nil {
		cancel()
	}
	StopTun()
}
