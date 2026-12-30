package proxy

import (
	"bufio"
	"crypto/tls"
	"errors"
	"crypto/x509"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/dayanvpn/dayanvpn/core/internal/guardian"
	"golang.org/x/net/http2"
)

// controllerTransportFixture is a loopback TLS proxy with the same ALPN and
// CONNECT behavior as the upstream sessions. It can reject the next TCP
// connection and change the protocols offered to later connections. Tests use
// Go's TLS hello so a Firefox-to-Go retry cannot obscure the connection being
// tested; the Firefox hello has its own tests in upstream_tls_test.go.
type controllerTransportFixture struct {
	target   *url.URL
	listener net.Listener
	config   *tls.Config

	mu     sync.Mutex
	protos []string

	failNext     atomic.Bool
	connections  atomic.Int32
}

func newControllerTransportFixture(t *testing.T, protos ...string) *controllerTransportFixture {
	t.Helper()
	certificateServer := httptest.NewUnstartedServer(nil)
	certificateServer.StartTLS()
	t.Cleanup(certificateServer.Close)
	pool := x509.NewCertPool()
	pool.AddCert(certificateServer.Certificate())
	previousRoots := upstreamRoots.Load()
	previousGoTLS := upstreamGoTLS.Load()
	upstreamRoots.Store(pool)
	upstreamGoTLS.Store(true)
	t.Cleanup(func() {
		upstreamRoots.Store(previousRoots)
		upstreamGoTLS.Store(previousGoTLS)
	})

	listener, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = listener.Close() })
	f := &controllerTransportFixture{
		target:   &url.URL{Scheme: "https", Host: listener.Addr().String()},
		listener: listener,
		config:   certificateServer.TLS.Clone(),
		protos:   append([]string(nil), protos...),
	}
	go f.serve()
	return f
}

func (f *controllerTransportFixture) setProtos(protos ...string) {
	f.mu.Lock()
	f.protos = append([]string(nil), protos...)
	f.mu.Unlock()
}

func (f *controllerTransportFixture) serve() {
	for {
		conn, err := f.listener.Accept()
		if err != nil {
			return
		}
		f.connections.Add(1)
		go f.serveConn(conn)
	}
}

func (f *controllerTransportFixture) serveConn(raw net.Conn) {
	defer raw.Close()
	if f.failNext.CompareAndSwap(true, false) {
		return
	}
	f.mu.Lock()
	config := f.config.Clone()
	config.NextProtos = append([]string(nil), f.protos...)
	// Do not rely on Go's TLS server to reject a non-mutual ALPN offer:
	// some versions continue with an empty negotiated protocol. The H1-only
	// startup test must exercise a real negotiation failure, not a silent H1
	// connection to an H2-only fixture.
	config.GetConfigForClient = func(hello *tls.ClientHelloInfo) (*tls.Config, error) {
		if len(hello.SupportedProtos) > 0 && len(config.NextProtos) > 0 {
			for _, offered := range hello.SupportedProtos {
				for _, supported := range config.NextProtos {
					if offered == supported {
						return config, nil
					}
				}
			}
			return nil, errors.New("no mutual ALPN protocol")
		}
		return config, nil
	}
	f.mu.Unlock()
	server := tls.Server(raw, config)
	if err := server.Handshake(); err != nil {
		return
	}
	if server.ConnectionState().NegotiatedProtocol == alpnH2 {
		(&http2.Server{}).ServeConn(server, &http2.ServeConnOpts{Handler: http.HandlerFunc(controllerTransportEcho)})
		return
	}

	// HTTP/1.1 CONNECT, including bytes buffered after the request headers.
	// io.Copy(server, br) writes those bytes back to the client, making an
	// echo tunnel without contacting an external destination.
	br := bufio.NewReader(server)
	req, err := http.ReadRequest(br)
	if err != nil {
		return
	}
	if req.Method != http.MethodConnect || req.Header.Get("Proxy-Authorization") != "Bearer good" {
		_, _ = io.WriteString(server, "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
		return
	}
	_, _ = io.WriteString(server, "HTTP/1.1 200 Connection Established\r\n\r\n")
	_, _ = io.Copy(server, br)
}

type controllerTransportFlushWriter struct{ http.ResponseWriter }

func (w controllerTransportFlushWriter) Write(p []byte) (int, error) {
	n, err := w.ResponseWriter.Write(p)
	w.ResponseWriter.(http.Flusher).Flush()
	return n, err
}

func controllerTransportEcho(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodConnect || r.Header.Get("Proxy-Authorization") != "Bearer good" {
		http.Error(w, "local fixture auth or method rejected", http.StatusBadRequest)
		return
	}
	w.WriteHeader(http.StatusOK)
	w.(http.Flusher).Flush()
	_, _ = io.Copy(controllerTransportFlushWriter{w}, r.Body)
}

func newControllerTransportController(t *testing.T, f *controllerTransportFixture, preferred string) *Controller {
	t.Helper()
	controller, err := NewController(ControllerConfig{
		ProxyURL:   f.target,
		Pass:       &guardian.ProxyPassInfo{RawToken: "good", Claims: guardian.ProxyPassClaims{Exp: time.Now().Add(time.Hour).Unix()}},
		Transports: TransportOrder(preferred),
		Sessions:   1,
		Timeout:    3 * time.Second,
	})
	if err != nil {
		t.Fatalf("NewController(%s): %v", preferred, err)
	}
	t.Cleanup(func() { _ = controller.Close() })
	return controller
}

func checkControllerTransportTunnel(t *testing.T, controller *Controller) {
	t.Helper()
	conn, err := controller.OpenTunnel("example.com:443")
	if err != nil {
		t.Fatalf("OpenTunnel through %s: %v", controller.Transport(), err)
	}
	defer conn.Close()
	// H2 CONNECT streams intentionally do not support net.Conn deadlines;
	// H1 streams do. Use a bounded read for both instead of requiring H1's
	// deadline API on an H2 stream.
	_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
	if _, err := io.WriteString(conn, "ping"); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 4)
	readDone := make(chan error, 1)
	go func() {
		_, err := io.ReadFull(conn, buf)
		readDone <- err
	}()
	select {
	case err := <-readDone:
		if err != nil || string(buf) != "ping" {
			t.Fatalf("echo through %s = %q, %v", controller.Transport(), buf, err)
		}
	case <-time.After(5 * time.Second):
		t.Fatalf("echo through %s timed out", controller.Transport())
	}
}

// An H1-only client cannot negotiate with an H2-only server. Controller
// startup must then establish H2 and carry a real CONNECT exchange on it.
func TestControllerH1FailureFallsBackToH2(t *testing.T) {
	fixture := newControllerTransportFixture(t, alpnH2)
	controller := newControllerTransportController(t, fixture, TransportH1)
	if got := controller.Transport(); got != TransportH2 {
		t.Fatalf("transport=%s, want %s", got, TransportH2)
	}
	checkControllerTransportTunnel(t, controller)
}

// With no ALPN, H2 negotiation fails but H1 is allowed. The explicit H2
// choice must remain in the order while the controller uses the H1 fallback.
func TestControllerH2NegotiationFailureFallsBackToH1(t *testing.T) {
	fixture := newControllerTransportFixture(t)
	controller := newControllerTransportController(t, fixture, TransportH2)
	if got := controller.Transport(); got != TransportH1 {
		t.Fatalf("transport=%s, want %s", got, TransportH1)
	}
	checkControllerTransportTunnel(t, controller)
}

// Reconnect must not bypass fallback. The first new H1 TCP connection is
// rejected; the next transport is H2, and its session must carry a tunnel.
func TestControllerReconnectFallsBackToH2(t *testing.T) {
	fixture := newControllerTransportFixture(t)
	controller := newControllerTransportController(t, fixture, TransportH1)
	if got := controller.Transport(); got != TransportH1 {
		t.Fatalf("initial transport=%s, want %s", got, TransportH1)
	}
	fixture.setProtos(alpnH2)
	fixture.failNext.Store(true)
	if err := controller.Reconnect(); err != nil {
		t.Fatalf("Reconnect: %v", err)
	}
	if got := controller.Transport(); got != TransportH2 {
		t.Fatalf("transport after Reconnect=%s, want %s", got, TransportH2)
	}
	checkControllerTransportTunnel(t, controller)
}
