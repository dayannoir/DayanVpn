package proxy

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/dayanvpn/dayanvpn/core/internal/controlplane"
	"github.com/dayanvpn/dayanvpn/core/internal/logx"
)

var errProxyHTTP1Unavailable = errors.New("proxy did not take HTTP/1.1")

const (
	// h1SpareAge is how long an idle connection is used for a tunnel: an
	// idle TLS connection older than that may have been closed by the server.
	h1SpareAge = 20 * time.Second
	// h1MaxConnections bounds idle, dialing, opening, and active connections
	// in one H1 session. It is deliberately larger than a browser's usual
	// connection burst, so a full pool does not serialize an ordinary page
	// load. Requests beyond the bound wait rather than creating more sockets.
	h1MaxConnections = 16
	// h1IdleTarget is the number of TLS connections kept ready for CONNECT.
	// Refill happens after a tunnel closes, when waiting requests get first
	// chance to use the released slot.
	h1IdleTarget = 8
)

// h1DialFunc is the connection establishment operation. It is nil in
// production; tests use it to make failures and timeouts deterministic.
type h1DialFunc func(context.Context) (net.Conn, error)

// h1PoolConn is one TLS connection. A connection is in connections from
// establishment until it is closed. Only idle contains connections available
// for checkout; removing one from idle is what gives it exclusive ownership.
type h1PoolConn struct {
	conn net.Conn
	at   time.Time

	// released and the maps containing this connection are guarded by the
	// owning session's mu. closeOnce makes cleanup idempotent when Close and
	// a tunnel closing race.
	released  bool
	closeOnce sync.Once
	closeErr  error
}

func (c *h1PoolConn) close() error {
	c.closeOnce.Do(func() { c.closeErr = c.conn.Close() })
	return c.closeErr
}

// h1ProxySession is proxy.transport "h1": every tunnel is a TLS connection
// of its own to Mozilla's server carrying one HTTP/1.1 CONNECT, as a browser
// behind an HTTPS proxy does. Nothing is shared between active tunnels, so a
// network that slows or cuts long connections cuts one tunnel, not all of
// them. A bounded pool keeps TLS connections ready for a burst of tunnels;
// an active connection is never returned to the idle pool. UDP keeps its own
// HTTP/2 connection (udpUpstream), as with the other transports.
type h1ProxySession struct {
	proxyURL  *url.URL
	proxyHost string
	timeout   time.Duration
	tokenMu   sync.RWMutex
	token     string
	health    sessionFailureTracker

	ctx    context.Context
	cancel context.CancelFunc
	dialFn h1DialFunc

	mu             sync.Mutex
	closed         bool
	connections    map[*h1PoolConn]struct{}
	idle           []*h1PoolConn
	dialing        int // reservations for dials not yet in connections
	waiters        int
	changed        chan struct{}
	maxConnections int
	idleTarget     int
	// tunnels are the open tunnels, closed with the session.
	tunnels map[*h1Tunnel]struct{}
	alive   atomic.Bool
}

func newH1ProxySession(proxyURL *url.URL, token string, timeout time.Duration) (*h1ProxySession, error) {
	proxyHost := proxyURL.Host
	if proxyURL.Port() == "" {
		proxyHost = proxyURL.Hostname() + ":443"
	}
	ctx, cancel := context.WithCancel(context.Background())
	s := &h1ProxySession{
		proxyURL:       proxyURL,
		proxyHost:      proxyHost,
		timeout:        timeout,
		token:          token,
		ctx:            ctx,
		cancel:         cancel,
		connections:    make(map[*h1PoolConn]struct{}),
		changed:        make(chan struct{}),
		maxConnections: h1MaxConnections,
		idleTarget:     h1IdleTarget,
		tunnels:        make(map[*h1Tunnel]struct{}),
	}
	// The first connection shows the server takes HTTP/1.1 and becomes the
	// first idle connection. The remaining idle connections are established
	// concurrently, within the same hard bound as request dials.
	s.mu.Lock()
	reserved := s.reserveDialLocked()
	s.mu.Unlock()
	if !reserved {
		cancel()
		return nil, errors.New("HTTP/1.1 connection pool is not initialized")
	}
	if _, err := s.dialReserved(true); err != nil {
		cancel()
		return nil, err
	}
	s.alive.Store(true)
	logx.Debug("upstream HTTP/1.1 connection established proxy=%s", proxyHost)
	s.ensureIdle()
	return s, nil
}

// connectionLimit returns the configured bound, including for a zero-value
// session assembled by a package test.
func (s *h1ProxySession) connectionLimit() int {
	if s.maxConnections > 0 {
		return s.maxConnections
	}
	return h1MaxConnections
}

// reserveDialLocked reserves one slot in the hard connection bound. The
// caller must hold s.mu. A reserved dial is counted until it either joins
// connections or fails, so len(connections)+dialing never exceeds the bound.
func (s *h1ProxySession) reserveDialLocked() bool {
	if s.closed || len(s.connections)+s.dialing >= s.connectionLimit() {
		return false
	}
	s.dialing++
	return true
}

// notifyLocked wakes pool waiters after a slot, idle connection, or closed
// state changes. The channel is replaced so a waiter cannot miss a later
// notification by consuming an old close twice.
func (s *h1ProxySession) notifyLocked() {
	if s.changed == nil {
		s.changed = make(chan struct{})
		return
	}
	close(s.changed)
	s.changed = make(chan struct{})
}

// dial opens a TLS connection to the server, for HTTP/1.1. The session
// context is cancelled by Close, so an in-flight dial does not outlive the
// session. No pool mutex is held while dialing.
func (s *h1ProxySession) dial() (net.Conn, error) {
	base := s.ctx
	if base == nil {
		base = context.Background()
	}
	ctx := base
	cancel := func() {}
	if s.timeout > 0 {
		ctx, cancel = context.WithTimeout(base, s.timeout)
	}
	defer cancel()
	if s.dialFn != nil {
		return s.dialFn(ctx)
	}
	conn, _, err := dialUpstreamTLSFor(ctx, s.proxyURL, s.proxyHost, alpnH1)
	return conn, err
}

// dialReserved completes a dial for which reserveDialLocked already reserved
// a slot. asIdle atomically makes a successful fill connection available;
// request dials are left checked out for CONNECT.
func (s *h1ProxySession) dialReserved(asIdle bool) (*h1PoolConn, error) {
	conn, err := s.dial()
	s.mu.Lock()
	s.dialing--
	if s.closed {
		s.notifyLocked()
		s.mu.Unlock()
		if conn != nil {
			_ = conn.Close()
		}
		return nil, ErrNoUsableSession
	}
	if err != nil || conn == nil {
		s.notifyLocked()
		s.mu.Unlock()
		if conn != nil {
			_ = conn.Close()
		}
		if err == nil {
			err = errors.New("HTTP/1.1 dial returned no connection")
		}
		return nil, err
	}
	if s.connections == nil {
		s.connections = make(map[*h1PoolConn]struct{})
	}
	pc := &h1PoolConn{conn: conn, at: time.Now()}
	s.connections[pc] = struct{}{}
	if asIdle {
		s.idle = append(s.idle, pc)
	}
	s.notifyLocked()
	s.mu.Unlock()
	return pc, nil
}

// ensureIdle starts only the fills needed to reach idleTarget. Each fill
// reserves its slot before its goroutine starts, bounding both sockets and
// goroutines. Waiting requests suppress refill so they can use released
// capacity first.
func (s *h1ProxySession) ensureIdle() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || s.waiters > 0 || s.idleTarget <= 0 {
		return
	}
	target := min(s.idleTarget, s.connectionLimit())
	for len(s.idle)+s.dialing < target {
		if !s.reserveDialLocked() {
			return
		}
		go s.fillSpare()
	}
}

// fillSpare establishes one idle connection. A failed fill is left for a
// later request or release to replace; it does not create a retry loop.
func (s *h1ProxySession) fillSpare() {
	_, _ = s.dialReserved(true)
}

// acquire returns either an idle connection or a reserved dial. preferFresh
// is used for the one fresh attempt after an idle connection fails before the
// server answers. If all slots are occupied by refills, an idle connection is
// still a valid fallback: waiting forever for a fresh slot would starve the
// request even though usable capacity has become available.
func (s *h1ProxySession) acquire(preferFresh bool) (pc *h1PoolConn, reserved, fromIdle bool, err error) {
	for {
		s.mu.Lock()
		if s.closed {
			s.mu.Unlock()
			return nil, false, false, ErrNoUsableSession
		}
		if !preferFresh && len(s.idle) > 0 {
			pc = s.idle[0]
			s.idle[0] = nil
			s.idle = s.idle[1:]
			s.mu.Unlock()
			return pc, false, true, nil
		}
		if s.reserveDialLocked() {
			s.mu.Unlock()
			return nil, true, false, nil
		}
		if len(s.idle) > 0 {
			// This branch is reached only when preferFresh is true. Do not
			// let background fills starve a waiter that cannot reserve a dial.
			pc = s.idle[0]
			s.idle[0] = nil
			s.idle = s.idle[1:]
			s.mu.Unlock()
			return pc, false, true, nil
		}
		if s.changed == nil {
			s.changed = make(chan struct{})
		}
		s.waiters++
		changed := s.changed
		timeout := s.timeout
		s.mu.Unlock()

		var timer *time.Timer
		var timeoutC <-chan time.Time
		if timeout > 0 {
			timer = time.NewTimer(timeout)
			timeoutC = timer.C
		}
		select {
		case <-changed:
			if timer != nil {
				timer.Stop()
			}
		case <-timeoutC:
			s.mu.Lock()
			s.waiters--
			s.mu.Unlock()
			return nil, false, false, &tunnelOpenTimeoutError{timeout: timeout}
		}
		s.mu.Lock()
		s.waiters--
		s.mu.Unlock()
	}
}

// releasePoolConnLocked removes a connection from every pool collection and
// releases its slot. It is idempotent, which is required when session Close
// and an opening tunnel race.
func (s *h1ProxySession) releasePoolConnLocked(pc *h1PoolConn) {
	if pc == nil || pc.released {
		return
	}
	pc.released = true
	delete(s.connections, pc)
	for i, idle := range s.idle {
		if idle == pc {
			copy(s.idle[i:], s.idle[i+1:])
			s.idle[len(s.idle)-1] = nil
			s.idle = s.idle[:len(s.idle)-1]
			break
		}
	}
	for tunnel := range s.tunnels {
		if tunnel.pool == pc {
			delete(s.tunnels, tunnel)
		}
	}
}

func (s *h1ProxySession) releasePoolConn(pc *h1PoolConn) {
	s.mu.Lock()
	s.releasePoolConnLocked(pc)
	s.notifyLocked()
	s.mu.Unlock()
	if pc != nil {
		_ = pc.close()
	}
}

// OpenTunnel checks out an idle connection or establishes a fresh one within
// the bound. An idle connection that fails before any HTTP response is
// replaced once by a fresh connection; an HTTP response, including an error
// status, is final for that attempt.
func (s *h1ProxySession) OpenTunnel(authority string) (conn net.Conn, err error) {
	// A failed open releases its slot just like a closed tunnel. Replenish the
	// idle target after the final error, without retrying a failed fill in a
	// background loop.
	defer func() {
		if err != nil {
			s.ensureIdle()
		}
	}()
	if s.isClosed() {
		return nil, ErrNoUsableSession
	}
	preferFresh := false
	idleRetry := false
	for {
		pc, reserved, fromIdle, err := s.acquire(preferFresh)
		if err != nil {
			return nil, s.health.observe(authority, err)
		}
		if reserved {
			pc, err = s.dialReserved(false)
			if err != nil {
				return nil, s.health.observe(authority, err)
			}
			preferFresh = true
		}
		if fromIdle && time.Since(pc.at) > h1SpareAge {
			s.releasePoolConn(pc)
			if idleRetry {
				return nil, s.health.observe(authority, errors.New("HTTP/1.1 idle connection retry exhausted"))
			}
			idleRetry = true
			preferFresh = true
			continue
		}
		conn, answered, err := s.connectPool(pc, authority)
		if err == nil {
			return conn, s.health.observe(authority, nil)
		}
		s.releasePoolConn(pc)
		if answered || reserved || idleRetry {
			return nil, s.health.observe(authority, err)
		}
		// The idle connection failed before an answer. Try one fresh
		// connection rather than repeatedly consuming other idle ones. If
		// no fresh slot is available, acquire may use another idle connection
		// as a fallback instead of leaving the request starved.
		idleRetry = true
		preferFresh = true
	}
}

// connectPool sends a CONNECT for authority on pc and reads the answer;
// answered says the server answered, so another connection would not do
// better. On every error the caller releases pc; on success the tunnel owns
// it until Close.
func (s *h1ProxySession) connectPool(pc *h1PoolConn, authority string) (conn net.Conn, answered bool, err error) {
	raw := pc.conn
	if s.timeout > 0 {
		_ = raw.SetDeadline(time.Now().Add(s.timeout))
	}
	request := "CONNECT " + authority + " HTTP/1.1\r\n" +
		"Host: " + authority + "\r\n" +
		"Proxy-Authorization: Bearer " + s.bearerToken() + "\r\n" +
		// As Firefox's CONNECT.
		"User-Agent: " + controlplane.FirefoxUserAgent() + "\r\n\r\n"
	if _, err := io.WriteString(raw, request); err != nil {
		_ = pc.close()
		return nil, false, s.openError(err)
	}
	br := bufio.NewReader(raw)
	resp, err := http.ReadResponse(br, &http.Request{Method: http.MethodConnect})
	if err != nil {
		_ = pc.close()
		return nil, false, s.openError(err)
	}
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		body, _ := io.ReadAll(io.LimitReader(resp.Body, 2048))
		resp.Body.Close()
		_ = pc.close()
		return nil, true, &proxyConnectHTTPError{
			statusCode: resp.StatusCode,
			status:     resp.Status,
			body:       strings.TrimSpace(string(body)),
		}
	}
	_ = raw.SetDeadline(time.Time{})
	tunnel := &h1Tunnel{Conn: raw, r: br, session: s, pool: pc}
	if !s.track(tunnel) {
		_ = pc.close()
		return nil, true, ErrNoUsableSession
	}
	return tunnel, true, nil
}

// openError is a CONNECT that got no answer: a timeout reads as the other
// transports' open timeout, which the session's health counts.
func (s *h1ProxySession) openError(err error) error {
	if errors.Is(err, os.ErrDeadlineExceeded) {
		return &tunnelOpenTimeoutError{timeout: s.timeout}
	}
	return fmt.Errorf("proxy CONNECT over HTTP/1.1: %w", err)
}

func (s *h1ProxySession) track(t *h1Tunnel) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || t.pool.released {
		return false
	}
	if s.tunnels == nil {
		s.tunnels = make(map[*h1Tunnel]struct{})
	}
	s.tunnels[t] = struct{}{}
	return true
}

func (s *h1ProxySession) isClosed() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.closed
}

// IsAlive is true until Close: the session holds no connection whose loss
// would end it.
func (s *h1ProxySession) IsAlive() bool { return s.alive.Load() }

func (s *h1ProxySession) bearerToken() string {
	s.tokenMu.RLock()
	defer s.tokenMu.RUnlock()
	return s.token
}

func (s *h1ProxySession) UpdateToken(token string) error {
	if strings.TrimSpace(token) == "" {
		return errors.New("empty proxy session token")
	}
	s.tokenMu.Lock()
	s.token = token
	s.tokenMu.Unlock()
	return nil
}

// closeTunnel releases the exclusive connection and then replenishes idle
// capacity. The raw connection is closed, never reused for another CONNECT.
func (s *h1ProxySession) closeTunnel(t *h1Tunnel) error {
	s.mu.Lock()
	s.releasePoolConnLocked(t.pool)
	s.notifyLocked()
	closed := s.closed
	s.mu.Unlock()
	err := t.pool.close()
	if !closed {
		s.ensureIdle()
	}
	return err
}

// Close ends the session's tunnels, idle connections, and in-flight dials.
// Dialing contexts are cancelled so a slow server cannot keep a dial alive
// after the session has closed.
func (s *h1ProxySession) Close() error {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return nil
	}
	s.closed = true
	s.alive.Store(false)
	connections := make([]*h1PoolConn, 0, len(s.connections))
	for pc := range s.connections {
		pc.released = true
		connections = append(connections, pc)
	}
	s.connections = make(map[*h1PoolConn]struct{})
	s.idle = nil
	s.tunnels = make(map[*h1Tunnel]struct{})
	cancel := s.cancel
	s.notifyLocked()
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	for _, pc := range connections {
		_ = pc.close()
	}
	return nil
}

// h1Tunnel is a CONNECT tunnel over its own TLS connection; r holds what
// the server sent after its answer.
type h1Tunnel struct {
	net.Conn
	r        *bufio.Reader
	session  *h1ProxySession
	pool     *h1PoolConn
	once     sync.Once
	closeErr error
}

func (t *h1Tunnel) Read(p []byte) (int, error) { return t.r.Read(p) }

func (t *h1Tunnel) Close() error {
	t.once.Do(func() { t.closeErr = t.session.closeTunnel(t) })
	return t.closeErr
}
