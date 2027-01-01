package proxy

import (
	"bufio"
	"context"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

// h1PoolTestSession is a session with an injected dialer and no TLS fixture.
// The pipe server speaks the same HTTP/1.1 CONNECT exchange as the real H1
// client, while keeping the tests deterministic and offline.
func newH1PoolTestSession(t *testing.T, maxConnections, idleTarget int, timeout time.Duration, dial h1DialFunc) *h1ProxySession {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	s := &h1ProxySession{
		proxyURL:       &url.URL{Scheme: "https", Host: "example.com"},
		proxyHost:      "example.com:443",
		timeout:        timeout,
		token:          "good",
		ctx:            ctx,
		cancel:         cancel,
		dialFn:         dial,
		connections:    make(map[*h1PoolConn]struct{}),
		changed:        make(chan struct{}),
		maxConnections: maxConnections,
		idleTarget:     idleTarget,
		tunnels:        make(map[*h1Tunnel]struct{}),
	}
	s.alive.Store(true)
	t.Cleanup(func() { _ = s.Close() })
	return s
}

// h1PoolPipeDialer returns one pipe per dial. behavior values are echo, hold,
// error, and close. The server handles exactly one CONNECT on each pipe.
func h1PoolPipeDialer(dials *atomic.Int32, behavior func(int) string) h1DialFunc {
	return func(context.Context) (net.Conn, error) {
		id := int(dials.Add(1))
		client, server := net.Pipe()
		go func() {
			defer server.Close()
			br := bufio.NewReader(server)
			if _, err := http.ReadRequest(br); err != nil {
				return
			}
			switch behavior(id) {
			case "close":
				return
			case "error":
				_, _ = io.WriteString(server, "HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\n\r\n")
				return
			case "hold":
				_, _ = io.WriteString(server, "HTTP/1.1 200 Connection Established\r\n\r\n")
				_, _ = io.Copy(io.Discard, br)
			case "silent":
				_, _ = io.Copy(io.Discard, br)
			default:
				_, _ = io.WriteString(server, "HTTP/1.1 200 Connection Established\r\n\r\n")
				_, _ = io.Copy(server, br)
			}
		}()
		return client, nil
	}
}

func seedH1PoolIdle(t *testing.T, s *h1ProxySession) *h1PoolConn {
	t.Helper()
	s.mu.Lock()
	reserved := s.reserveDialLocked()
	s.mu.Unlock()
	if !reserved {
		t.Fatal("could not reserve test connection")
	}
	pc, err := s.dialReserved(true)
	if err != nil {
		t.Fatalf("seed idle connection: %v", err)
	}
	return pc
}

func waitH1PoolCondition(t *testing.T, timeout time.Duration, condition func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for !condition() {
		if time.Now().After(deadline) {
			t.Fatal("condition was not met before timeout")
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func h1PoolIdleCount(s *h1ProxySession) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.idle)
}

func h1PoolUsedConnections(s *h1ProxySession) int {
	s.mu.Lock()
	defer s.mu.Unlock()
	return len(s.connections) + s.dialing
}

type h1PoolTestResult struct {
	conn net.Conn
	err  error
}

func openH1PoolTestTunnel(s *h1ProxySession) <-chan h1PoolTestResult {
	result := make(chan h1PoolTestResult, 1)
	go func() {
		conn, err := s.OpenTunnel("example.com:443")
		result <- h1PoolTestResult{conn: conn, err: err}
	}()
	return result
}

func receiveH1PoolTestResult(t *testing.T, result <-chan h1PoolTestResult) h1PoolTestResult {
	t.Helper()
	select {
	case r := <-result:
		return r
	case <-time.After(5 * time.Second):
		t.Fatal("OpenTunnel did not return")
		return h1PoolTestResult{}
	}
}

func TestH1PoolPrefillsAndKeepsTunnelsIsolated(t *testing.T) {
	var dials atomic.Int32
	s := newH1PoolTestSession(t, 4, 2, time.Second, h1PoolPipeDialer(&dials, func(int) string { return "echo" }))
	s.ensureIdle()
	waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == 2 })
	if got := dials.Load(); got != 2 {
		t.Fatalf("prefill dials = %d, want 2", got)
	}

	results := make(chan h1PoolTestResult, 2)
	for i := 0; i < 2; i++ {
		go func() {
			conn, err := s.OpenTunnel("example.com:443")
			results <- h1PoolTestResult{conn: conn, err: err}
		}()
	}
	var tunnels []*h1Tunnel
	for i := 0; i < 2; i++ {
		r := receiveH1PoolTestResult(t, results)
		if r.err != nil {
			t.Fatalf("OpenTunnel: %v", r.err)
		}
		tunnel, ok := r.conn.(*h1Tunnel)
		if !ok {
			t.Fatalf("tunnel type = %T", r.conn)
		}
		tunnels = append(tunnels, tunnel)
	}
	if dials.Load() != 2 {
		t.Fatalf("idle connections were not reused: dials = %d", dials.Load())
	}
	if tunnels[0].pool == tunnels[1].pool {
		t.Fatal("two active tunnels share one upstream connection")
	}

	if _, err := io.WriteString(tunnels[0], "first"); err != nil {
		t.Fatal(err)
	}
	buf := make([]byte, 5)
	if _, err := io.ReadFull(tunnels[0], buf); err != nil || string(buf) != "first" {
		t.Fatalf("first tunnel echo = %q, %v", buf, err)
	}
	_ = tunnels[1].SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	if _, err := tunnels[1].Read(make([]byte, 1)); err == nil {
		t.Fatal("second tunnel received the first tunnel's bytes")
	}
	_ = tunnels[1].SetReadDeadline(time.Time{})
	for _, tunnel := range tunnels {
		_ = tunnel.Close()
	}
	waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == 2 })
	if got := dials.Load(); got != 4 {
		t.Fatalf("refill dials = %d, want 4 total", got)
	}
	if used := h1PoolUsedConnections(s); used > 4 {
		t.Fatalf("pool used %d connections, bound is 4", used)
	}
}

func TestH1PoolBoundsConcurrentRequests(t *testing.T) {
	var dials atomic.Int32
	s := newH1PoolTestSession(t, 3, 0, 5*time.Second, h1PoolPipeDialer(&dials, func(int) string { return "hold" }))
	const requests = 6
	results := make(chan h1PoolTestResult, requests)
	for i := 0; i < requests; i++ {
		go func() {
			conn, err := s.OpenTunnel("example.com:443")
			results <- h1PoolTestResult{conn: conn, err: err}
		}()
	}

	held := make([]net.Conn, 0, 3)
	for len(held) < 3 {
		r := receiveH1PoolTestResult(t, results)
		if r.err != nil {
			t.Fatalf("OpenTunnel: %v", r.err)
		}
		held = append(held, r.conn)
	}
	time.Sleep(100 * time.Millisecond)
	if got := dials.Load(); got != 3 {
		t.Fatalf("dials while all slots are active = %d, want 3", got)
	}
	if used := h1PoolUsedConnections(s); used > 3 {
		t.Fatalf("pool used %d connections, bound is 3", used)
	}
	for _, conn := range held {
		_ = conn.Close()
	}
	for i := 3; i < requests; i++ {
		r := receiveH1PoolTestResult(t, results)
		if r.err != nil {
			t.Fatalf("waiting OpenTunnel: %v", r.err)
		}
		_ = r.conn.Close()
	}
	if got := dials.Load(); got != requests {
		t.Fatalf("total dials = %d, want %d", got, requests)
	}
	if used := h1PoolUsedConnections(s); used > 3 {
		t.Fatalf("pool used %d connections after waiters finished, bound is 3", used)
	}
}

func TestH1PoolDefaultLimitsSupportTwelveAndBoundBurst(t *testing.T) {
	var dials atomic.Int32
	s := newH1PoolTestSession(t, h1MaxConnections, h1IdleTarget, 5*time.Second, h1PoolPipeDialer(&dials, func(int) string { return "hold" }))
	s.ensureIdle()
	waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == h1IdleTarget })

	const requests = 20
	results := make(chan h1PoolTestResult, requests)
	for i := 0; i < requests; i++ {
		go func() {
			conn, err := s.OpenTunnel("example.com:443")
			results <- h1PoolTestResult{conn: conn, err: err}
		}()
	}
	held := make([]net.Conn, 0, h1MaxConnections)
	for len(held) < h1MaxConnections {
		r := receiveH1PoolTestResult(t, results)
		if r.err != nil {
			t.Fatalf("OpenTunnel within default bound: %v", r.err)
		}
		held = append(held, r.conn)
	}
	time.Sleep(100 * time.Millisecond)
	if got := dials.Load(); got != h1MaxConnections {
		t.Fatalf("dials with all default slots active = %d, want %d", got, h1MaxConnections)
	}
	if used := h1PoolUsedConnections(s); used != h1MaxConnections {
		t.Fatalf("used connections = %d, want hard limit %d", used, h1MaxConnections)
	}
	select {
	case r := <-results:
		if r.conn != nil {
			_ = r.conn.Close()
		}
		t.Fatalf("request beyond hard limit completed early: %v", r.err)
	case <-time.After(50 * time.Millisecond):
	}

	for _, conn := range held {
		_ = conn.Close()
	}
	for i := h1MaxConnections; i < requests; i++ {
		r := receiveH1PoolTestResult(t, results)
		if r.err != nil {
			t.Fatalf("waiting request beyond bound: %v", r.err)
		}
		_ = r.conn.Close()
	}
	waitH1PoolCondition(t, time.Second, func() bool {
		return h1PoolIdleCount(s) == h1IdleTarget && h1PoolUsedConnections(s) == h1IdleTarget
	})
	if used := h1PoolUsedConnections(s); used > h1MaxConnections {
		t.Fatalf("pool used %d connections after burst, hard limit is %d", used, h1MaxConnections)
	}
	// Every tunnel consumes its connection. Maintaining eight idle entries
	// after 20 tunnels therefore requires 20 consumed dials plus 8 refills.
	if got := dials.Load(); got != requests+h1IdleTarget {
		t.Fatalf("total dials after settled burst = %d, want %d", got, requests+h1IdleTarget)
	}
}

func TestH1PoolRefillsWhileLongLivedTunnelStaysOpen(t *testing.T) {
	var dials atomic.Int32
	s := newH1PoolTestSession(t, 4, 2, time.Second, h1PoolPipeDialer(&dials, func(int) string { return "echo" }))
	s.ensureIdle()
	waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == 2 })

	longLived := receiveH1PoolTestResult(t, openH1PoolTestTunnel(s))
	if longLived.err != nil {
		t.Fatalf("long-lived OpenTunnel: %v", longLived.err)
	}
	defer longLived.conn.Close()

	// Each short tunnel consumes an idle connection. Closing it must refill
	// the pool even though the long-lived tunnel remains active. A refill rule
	// that waits for all active tunnels to drain would fail here.
	for i := 0; i < 4; i++ {
		short := receiveH1PoolTestResult(t, openH1PoolTestTunnel(s))
		if short.err != nil {
			t.Fatalf("short OpenTunnel %d: %v", i, short.err)
		}
		if err := short.conn.Close(); err != nil {
			t.Fatalf("close short tunnel %d: %v", i, err)
		}
		waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == 2 })
	}

	if used := h1PoolUsedConnections(s); used != 3 {
		t.Fatalf("used connections with one active tunnel = %d, want one active plus two idle", used)
	}
	if _, err := io.WriteString(longLived.conn, "still-open"); err != nil {
		t.Fatalf("long-lived tunnel was closed during refill: %v", err)
	}
	buf := make([]byte, len("still-open"))
	if _, err := io.ReadFull(longLived.conn, buf); err != nil || string(buf) != "still-open" {
		t.Fatalf("long-lived tunnel echo = %q, %v", buf, err)
	}
}

func TestH1PoolConcurrentChurn(t *testing.T) {
	var dials atomic.Int32
	s := newH1PoolTestSession(t, 4, 2, 5*time.Second, h1PoolPipeDialer(&dials, func(int) string { return "echo" }))
	const workers = 12
	const iterations = 8
	start := make(chan struct{})
	errs := make(chan error, workers)
	var wg sync.WaitGroup
	for worker := 0; worker < workers; worker++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			for iteration := 0; iteration < iterations; iteration++ {
				err := func() error {
					conn, err := s.OpenTunnel("example.com:443")
					if err != nil {
						return err
					}
					defer conn.Close()
					if err := conn.SetDeadline(time.Now().Add(2 * time.Second)); err != nil {
						return err
					}
					if _, err := io.WriteString(conn, "ping"); err != nil {
						return err
					}
					buf := make([]byte, 4)
					if _, err := io.ReadFull(conn, buf); err != nil {
						return err
					}
					if string(buf) != "ping" {
						return errors.New("tunnel returned another request's bytes")
					}
					return nil
				}()
				if err != nil {
					errs <- err
					return
				}
			}
		}()
	}
	close(start)
	wg.Wait()
	close(errs)
	for err := range errs {
		t.Error(err)
	}
	if used := h1PoolUsedConnections(s); used > 4 {
		t.Fatalf("pool used %d connections after churn, bound is 4", used)
	}
}

func TestH1PoolRefillDoesNotStarveFreshPreferenceWaiter(t *testing.T) {
	var dials atomic.Int32
	s := newH1PoolTestSession(t, 1, 0, time.Second, h1PoolPipeDialer(&dials, func(int) string { return "echo" }))
	active := seedH1PoolIdle(t, s)
	// Model an active connection owning the only slot, with no idle entry.
	s.mu.Lock()
	s.idle = nil
	s.mu.Unlock()

	type acquireResult struct {
		pc       *h1PoolConn
		reserved bool
		fromIdle bool
		err      error
	}
	result := make(chan acquireResult, 1)
	go func() {
		pc, reserved, fromIdle, err := s.acquire(true)
		result <- acquireResult{pc: pc, reserved: reserved, fromIdle: fromIdle, err: err}
	}()
	waitH1PoolCondition(t, time.Second, func() bool {
		s.mu.Lock()
		defer s.mu.Unlock()
		return s.waiters == 1
	})

	// Release the active slot and reserve it for a background fill while the
	// waiter is already blocked. This is the state closeTunnel/ensureIdle can
	// produce when a request arrives during refill.
	s.mu.Lock()
	s.releasePoolConnLocked(active)
	if !s.reserveDialLocked() {
		s.mu.Unlock()
		t.Fatal("could not reserve refill slot")
	}
	s.notifyLocked()
	s.mu.Unlock()
	_ = active.close()
	if _, err := s.dialReserved(true); err != nil {
		t.Fatalf("complete background fill: %v", err)
	}

	select {
	case r := <-result:
		if r.err != nil {
			t.Fatalf("waiter starved by refill: %v", r.err)
		}
		if r.reserved || !r.fromIdle || r.pc == nil {
			t.Fatalf("waiter result = reserved %v, fromIdle %v, pc %p; want idle fallback", r.reserved, r.fromIdle, r.pc)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("waiter did not use the refilled idle connection")
	}
}

func TestH1PoolMultipleSessionsAreIndependent(t *testing.T) {
	var dialsA, dialsB atomic.Int32
	a := newH1PoolTestSession(t, 2, 1, time.Second, h1PoolPipeDialer(&dialsA, func(int) string { return "echo" }))
	b := newH1PoolTestSession(t, 2, 1, time.Second, h1PoolPipeDialer(&dialsB, func(int) string { return "echo" }))
	a.ensureIdle()
	b.ensureIdle()
	waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(a) == 1 && h1PoolIdleCount(b) == 1 })

	connA, err := a.OpenTunnel("example.com:443")
	if err != nil {
		t.Fatalf("session A OpenTunnel: %v", err)
	}
	defer connA.Close()
	connB, err := b.OpenTunnel("example.com:443")
	if err != nil {
		t.Fatalf("session B OpenTunnel: %v", err)
	}
	defer connB.Close()
	if connA.(*h1Tunnel).pool == connB.(*h1Tunnel).pool {
		t.Fatal("different H1 sessions share a pool connection")
	}
	if usedA, usedB := h1PoolUsedConnections(a), h1PoolUsedConnections(b); usedA > 2 || usedB > 2 || usedA+usedB > 4 {
		t.Fatalf("per-session bounds exceeded: A=%d B=%d total=%d", usedA, usedB, usedA+usedB)
	}

	// Closing one session must not close or invalidate the other session's
	// active tunnel. The two sessions have independent 2-connection limits;
	// their combined resource use is therefore the sum of those limits.
	_ = a.Close()
	if _, err := io.WriteString(connB, "still-open"); err != nil {
		t.Fatalf("session B tunnel after session A close: %v", err)
	}
	buf := make([]byte, len("still-open"))
	if _, err := io.ReadFull(connB, buf); err != nil || string(buf) != "still-open" {
		t.Fatalf("session B echo after session A close = %q, %v", buf, err)
	}
}

func TestH1PoolWaitTimeoutAndCloseCancellation(t *testing.T) {
	t.Run("wait timeout", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 1, 0, 100*time.Millisecond, h1PoolPipeDialer(&dials, func(int) string { return "hold" }))
		first := receiveH1PoolTestResult(t, openH1PoolTestTunnel(s))
		if first.err != nil {
			t.Fatalf("first OpenTunnel: %v", first.err)
		}
		second := receiveH1PoolTestResult(t, openH1PoolTestTunnel(s))
		var timeout *tunnelOpenTimeoutError
		if !errors.As(second.err, &timeout) {
			t.Fatalf("second OpenTunnel error = %v, want tunnelOpenTimeoutError", second.err)
		}
		_ = first.conn.Close()
		third := receiveH1PoolTestResult(t, openH1PoolTestTunnel(s))
		if third.err != nil {
			t.Fatalf("OpenTunnel after releasing slot: %v", third.err)
		}
		_ = third.conn.Close()
	})

	t.Run("close cancels dial", func(t *testing.T) {
		started := make(chan struct{})
		s := newH1PoolTestSession(t, 1, 0, 5*time.Second, func(ctx context.Context) (net.Conn, error) {
			close(started)
			<-ctx.Done()
			return nil, ctx.Err()
		})
		result := openH1PoolTestTunnel(s)
		select {
		case <-started:
		case <-time.After(time.Second):
			t.Fatal("dial did not start")
		}
		_ = s.Close()
		r := receiveH1PoolTestResult(t, result)
		if !errors.Is(r.err, ErrNoUsableSession) {
			t.Fatalf("OpenTunnel after Close error = %v, want ErrNoUsableSession", r.err)
		}
	})
}

func TestH1PoolConnectTimeoutAndClose(t *testing.T) {
	t.Run("CONNECT timeout releases the connection", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 1, 0, 75*time.Millisecond, h1PoolPipeDialer(&dials, func(int) string { return "silent" }))
		_, err := s.OpenTunnel("example.com:443")
		var timeout *tunnelOpenTimeoutError
		if !errors.As(err, &timeout) {
			t.Fatalf("OpenTunnel error = %v, want tunnelOpenTimeoutError", err)
		}
		if used := h1PoolUsedConnections(s); used != 0 {
			t.Fatalf("timed-out CONNECT still occupies %d pool slots", used)
		}
	})

	t.Run("Close interrupts CONNECT", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 1, 0, 5*time.Second, h1PoolPipeDialer(&dials, func(int) string { return "silent" }))
		result := openH1PoolTestTunnel(s)
		waitH1PoolCondition(t, time.Second, func() bool { return dials.Load() == 1 })
		_ = s.Close()
		r := receiveH1PoolTestResult(t, result)
		if r.err == nil {
			_ = r.conn.Close()
			t.Fatal("OpenTunnel succeeded after the session closed during CONNECT")
		}
		if used := h1PoolUsedConnections(s); used != 0 {
			t.Fatalf("closed session retains %d pool slots", used)
		}
	})
}

func TestH1PoolFailureHandling(t *testing.T) {
	t.Run("stale idle connection is replaced", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 2, 0, time.Second, h1PoolPipeDialer(&dials, func(id int) string {
			if id == 1 {
				return "close"
			}
			return "echo"
		}))
		seedH1PoolIdle(t, s)
		conn, err := s.OpenTunnel("example.com:443")
		if err != nil {
			t.Fatalf("OpenTunnel after stale idle connection: %v", err)
		}
		_ = conn.Close()
		if got := dials.Load(); got != 2 {
			t.Fatalf("dials = %d, want stale connection plus one fresh dial", got)
		}
	})

	t.Run("expired idle connection is not used", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 2, 0, time.Second, h1PoolPipeDialer(&dials, func(int) string { return "echo" }))
		pc := seedH1PoolIdle(t, s)
		pc.at = time.Now().Add(-h1SpareAge - time.Second)
		conn, err := s.OpenTunnel("example.com:443")
		if err != nil {
			t.Fatalf("OpenTunnel with expired idle connection: %v", err)
		}
		_ = conn.Close()
		if !pc.released {
			t.Fatal("expired idle connection was not released")
		}
		if got := dials.Load(); got != 2 {
			t.Fatalf("dials = %d, want expired connection plus one fresh dial", got)
		}
	})

	t.Run("HTTP error is final and releases slot", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 2, 0, time.Second, h1PoolPipeDialer(&dials, func(int) string { return "error" }))
		_, err := s.OpenTunnel("example.com:443")
		var connectErr *proxyConnectHTTPError
		if !errors.As(err, &connectErr) || connectErr.statusCode != http.StatusBadRequest {
			t.Fatalf("OpenTunnel error = %v, want HTTP 400", err)
		}
		if got := dials.Load(); got != 1 {
			t.Fatalf("HTTP error was retried: dials = %d", got)
		}
		if used := h1PoolUsedConnections(s); used != 0 {
			t.Fatalf("failed connection still occupies %d pool slots", used)
		}
	})

	t.Run("CONNECT failure refills idle pool", func(t *testing.T) {
		var dials atomic.Int32
		s := newH1PoolTestSession(t, 1, 1, time.Second, h1PoolPipeDialer(&dials, func(int) string { return "error" }))
		_, err := s.OpenTunnel("example.com:443")
		var connectErr *proxyConnectHTTPError
		if !errors.As(err, &connectErr) || connectErr.statusCode != http.StatusBadRequest {
			t.Fatalf("OpenTunnel error = %v, want HTTP 400", err)
		}
		waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == 1 })
		if got := dials.Load(); got != 2 {
			t.Fatalf("dials after failed CONNECT and refill = %d, want 2", got)
		}
	})

	t.Run("dial failure releases slot and refills", func(t *testing.T) {
		var dials, pipeDials atomic.Int32
		dial := h1PoolPipeDialer(&pipeDials, func(int) string { return "echo" })
		s := newH1PoolTestSession(t, 1, 1, time.Second, func(ctx context.Context) (net.Conn, error) {
			if dials.Add(1) == 1 {
				return nil, errors.New("injected dial failure")
			}
			return dial(ctx)
		})
		_, err := s.OpenTunnel("example.com:443")
		if err == nil {
			t.Fatal("injected dial failure succeeded")
		}
		waitH1PoolCondition(t, time.Second, func() bool { return h1PoolIdleCount(s) == 1 })
		if used := h1PoolUsedConnections(s); used != 1 {
			t.Fatalf("failed dial left %d pool slots, want one idle refill", used)
		}
		if got := dials.Load(); got != 2 {
			t.Fatalf("dials after failed open and refill = %d, want 2", got)
		}
		conn, err := s.OpenTunnel("example.com:443")
		if err != nil {
			t.Fatalf("OpenTunnel after dial failure: %v", err)
		}
		_ = conn.Close()
	})
}
