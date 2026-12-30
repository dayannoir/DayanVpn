package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"time"

	"github.com/dayanvpn/dayanvpn/core/internal/config"
	"github.com/dayanvpn/dayanvpn/core/internal/service"
	"github.com/dayanvpn/dayanvpn/core/internal/tunapi"
)

// benchmarkOptions are deliberately explicit: a benchmark changes the VPN
// route and writes network measurements, so it must not inherit the default
// data directory or choose a Speedtest server on its own.
type benchmarkOptions struct {
	enabled          bool
	speedtest        string
	serverID         int
	trials           int
	interval         time.Duration
	settle           time.Duration
	connectTimeout   time.Duration
	speedtestTimeout time.Duration
	ipVersion        string
	outputDir        string
}

func (o benchmarkOptions) validate() error {
	if strings.TrimSpace(o.speedtest) == "" {
		return errors.New("-benchmark requires -speedtest PATH")
	}
	if o.serverID <= 0 {
		return errors.New("-benchmark requires a positive -speedtest-server-id")
	}
	if o.trials <= 0 {
		return errors.New("-benchmark-trials must be positive")
	}
	if o.interval < 0 || o.settle < 0 {
		return errors.New("benchmark interval and settling time cannot be negative")
	}
	if o.connectTimeout <= 0 || o.speedtestTimeout <= 0 {
		return errors.New("benchmark timeouts must be positive")
	}
	if o.ipVersion != "ipv4" && o.ipVersion != "ipv6" {
		return errors.New("-benchmark-ip-version must be ipv4 or ipv6")
	}
	return nil
}

type benchmarkTraffic struct {
	Up       int64 `json:"up"`
	Down     int64 `json:"down"`
	DirectUp int64 `json:"direct_up"`
	DirectDown int64 `json:"direct_down"`
}

// benchmarkStatus is the sanitized part of /api/status needed to prove that
// an arm stayed on the same engine, transport, upstream, and TUN route.
type benchmarkStatus struct {
	Phase              string          `json:"phase"`
	Transport          string          `json:"transport,omitempty"`
	Upstream           string          `json:"upstream,omitempty"`
	StartedAt          time.Time       `json:"started_at,omitempty"`
	TunSupported       bool            `json:"tun_supported"`
	TunState           string          `json:"tun_state,omitempty"`
	TunUpstreamProgram string          `json:"tun_upstream_program,omitempty"`
	SystemProxy        string          `json:"system_proxy"`
	SystemProxyTaken   string          `json:"system_proxy_taken,omitempty"`
	CorePID            int             `json:"core_pid,omitempty"`
	PassAccepting      bool            `json:"pass_accepting"`
	PassLastError      string          `json:"pass_last_error,omitempty"`
	ExitIPv4           string          `json:"exit_ipv4,omitempty"`
	ExitIPv6           string          `json:"exit_ipv6,omitempty"`
	ExitCountry        string          `json:"exit_country,omitempty"`
	Traffic            *benchmarkTraffic `json:"traffic,omitempty"`
}

type benchmarkLatency struct {
	IQM   *float64 `json:"iqm"`
	Low   *float64 `json:"low"`
	High  *float64 `json:"high"`
	Jitter *float64 `json:"jitter"`
}

type benchmarkDirection struct {
	Bandwidth *float64          `json:"bandwidth"`
	Bytes     *int64            `json:"bytes"`
	Elapsed   *float64          `json:"elapsed"`
	Latency   *benchmarkLatency `json:"latency"`
}

type benchmarkPing struct {
	Latency *float64 `json:"latency"`
	Jitter  *float64 `json:"jitter"`
	Low     *float64 `json:"low"`
	High    *float64 `json:"high"`
}

// speedtestPayload mirrors Ookla's result JSON. Pointers distinguish a missing
// metric from a measured zero; missing required metrics invalidate a trial.
type speedtestPayload struct {
	Type      string `json:"type"`
	Timestamp string `json:"timestamp"`
	Ping      *benchmarkPing `json:"ping"`
	Download  *benchmarkDirection `json:"download"`
	Upload    *benchmarkDirection `json:"upload"`
	PacketLoss *float64 `json:"packetLoss"`
	ISP       string `json:"isp"`
	Interface struct {
		InternalIP      string `json:"internalIp"`
		ExternalIP      string `json:"externalIp"`
		ExternalIPSnake string `json:"external_ip"`
		Name            string `json:"name"`
		IsVPN           *bool  `json:"isVpn"`
		IsVPNSnake      *bool  `json:"is_vpn"`
	} `json:"interface"`
	Server struct {
		ID       int    `json:"id"`
		Host     string `json:"host"`
		Name     string `json:"name"`
		Country  string `json:"country"`
		Sponsor  string `json:"sponsor"`
	} `json:"server"`
	Result struct {
		URL string `json:"url"`
	} `json:"result"`
	Error   string `json:"error"`
	Message string `json:"message"`
}

func (p *speedtestPayload) externalIP() string {
	if p.Interface.ExternalIP != "" {
		return p.Interface.ExternalIP
	}
	return p.Interface.ExternalIPSnake
}

type speedtestMetrics struct {
	Timestamp               string   `json:"timestamp"`
	DownloadMbps            float64  `json:"download_mbps"`
	UploadMbps              float64  `json:"upload_mbps"`
	IdleLatencyMS           float64  `json:"idle_latency_ms"`
	DownloadLoadedLatencyMS float64  `json:"download_loaded_latency_ms"`
	UploadLoadedLatencyMS   float64  `json:"upload_loaded_latency_ms"`
	PacketLossPercent       *float64 `json:"packet_loss_percent,omitempty"`
	ServerID                int      `json:"server_id"`
	ServerHost              string   `json:"server_host,omitempty"`
	ExternalIP              string   `json:"external_ip"`
	ResultURL               string   `json:"result_url,omitempty"`
	DownloadBytes           int64    `json:"download_bytes"`
	UploadBytes             int64    `json:"upload_bytes"`
}

type benchmarkProcessTimes struct {
	kernel time.Duration
	user   time.Duration
}

func (t benchmarkProcessTimes) total() time.Duration { return t.kernel + t.user }

type benchmarkCPU struct {
	ElapsedSeconds      float64 `json:"elapsed_seconds"`
	SpeedtestCPUSeconds float64 `json:"speedtest_cpu_seconds,omitempty"`
	CoreCPUSeconds      float64 `json:"core_cpu_seconds,omitempty"`
	SpeedtestCPUPercent float64 `json:"speedtest_cpu_percent,omitempty"`
	CoreCPUPercent      float64 `json:"core_cpu_percent,omitempty"`
	SpeedtestError      string  `json:"speedtest_error,omitempty"`
	CoreError           string  `json:"core_error,omitempty"`
}

type benchmarkRecord struct {
	Sequence           int               `json:"sequence"`
	Trial              int               `json:"trial"`
	Kind               string            `json:"kind"`
	RequestedTransport string            `json:"requested_transport,omitempty"`
	StartedAt          time.Time         `json:"started_at"`
	FinishedAt         time.Time         `json:"finished_at"`
	StatusBefore       *benchmarkStatus  `json:"status_before,omitempty"`
	StatusAfter        *benchmarkStatus  `json:"status_after,omitempty"`
	Metrics            *speedtestMetrics `json:"metrics,omitempty"`
	CPU                *benchmarkCPU     `json:"cpu,omitempty"`
	ProxiedBytesDelta  int64             `json:"proxied_bytes_delta,omitempty"`
	DirectBytesDelta   int64             `json:"direct_bytes_delta,omitempty"`
	StdoutFile         string            `json:"stdout_file,omitempty"`
	StderrFile         string            `json:"stderr_file,omitempty"`
	Error              string            `json:"error,omitempty"`
}

type benchmarkMeasurement struct {
	metrics    *speedtestMetrics
	cpu        *benchmarkCPU
	stdoutFile string
	stderrFile string
}

type benchmarkRunner struct {
	opts       benchmarkOptions
	paths      service.DataPaths
	client     *service.Client
	outputDir  string
	speedtest  string
	coreCmd    *exec.Cmd
	coreDone   chan struct{}
	coreErr    error
	coreOut    *os.File
	coreErrOut *os.File
	ownsCore   bool
	corePID    int

	original       config.Config
	originalStatus benchmarkStatus
	originalOn     bool
	snapshotTaken  bool

	records       []benchmarkRecord
	sequence      int
	directExit    string
	vpnExit       string
	serverHost    string
	expectedUpstream string
}

func runBenchmark(paths service.DataPaths, opts commandOptions) (retErr error) {
	if err := opts.benchmark.validate(); err != nil {
		return err
	}
	if runtime.GOOS != "windows" {
		return errors.New("the controlled Speedtest A/B harness requires Windows")
	}
	speedtest, err := filepath.Abs(opts.benchmark.speedtest)
	if err != nil {
		return err
	}
	info, err := os.Stat(speedtest)
	if err != nil {
		return fmt.Errorf("speedtest executable: %w", err)
	}
	if info.IsDir() {
		return errors.New("-speedtest must name speedtest.exe, not a directory")
	}
	r := &benchmarkRunner{
		opts:      opts.benchmark,
		paths:     paths,
		client:    service.NewClient(paths),
		speedtest: speedtest,
	}
	if err := r.initOutput(); err != nil {
		return err
	}
	defer func() {
		// Cleanup and reporting are both best-effort, but neither may hide the
		// original measurement error. A failed restore is reported explicitly.
		retErr = errors.Join(retErr, r.cleanup(), r.writeReports())
		if r.outputDir != "" {
			fmt.Printf("benchmark results: %s\n", r.outputDir)
		}
	}()
	if err := r.connect(); err != nil {
		return err
	}
	if err := r.snapshot(); err != nil {
		return err
	}
	if err := r.preflight(); err != nil {
		return err
	}
	return r.run()
}

func (r *benchmarkRunner) initOutput() error {
	dir := strings.TrimSpace(r.opts.outputDir)
	if dir == "" {
		dir = filepath.Join(os.TempDir(), "dayanvpn-benchmark", time.Now().UTC().Format("20060102T150405.000Z"))
	}
	abs, err := filepath.Abs(dir)
	if err != nil {
		return err
	}
	if entries, err := os.ReadDir(abs); err == nil && len(entries) != 0 {
		return fmt.Errorf("benchmark output directory %s is not empty", abs)
	} else if err != nil && !os.IsNotExist(err) {
		return err
	}
	if err := os.MkdirAll(abs, 0o700); err != nil {
		return err
	}
	r.outputDir = abs
	return nil
}

func (r *benchmarkRunner) connect() error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	_, err := r.status(ctx)
	cancel()
	if err == nil {
		return nil
	}
	exe, err := os.Executable()
	if err != nil {
		return fmt.Errorf("find the core executable: %w", err)
	}
	r.coreOut, err = os.Create(filepath.Join(r.outputDir, "core.stdout"))
	if err != nil {
		return err
	}
	r.coreErrOut, err = os.Create(filepath.Join(r.outputDir, "core.stderr"))
	if err != nil {
		_ = r.coreOut.Close()
		return err
	}
	r.coreCmd = exec.Command(exe, "-app", "-data-dir", r.paths.Dir)
	r.coreCmd.Stdout = r.coreOut
	r.coreCmd.Stderr = r.coreErrOut
	r.coreCmd.Stdin = os.Stdin
	if err := r.coreCmd.Start(); err != nil {
		return fmt.Errorf("start the desktop core: %w", err)
	}
	r.ownsCore = true
	r.corePID = r.coreCmd.Process.Pid
	r.coreDone = make(chan struct{})
	go func() {
		r.coreErr = r.coreCmd.Wait()
		close(r.coreDone)
	}()
	deadline := time.Now().Add(30 * time.Second)
	for {
		ctx, cancel := context.WithTimeout(context.Background(), time.Second)
		_, statusErr := r.status(ctx)
		cancel()
		if statusErr == nil {
			return nil
		}
		select {
		case <-r.coreDone:
			return fmt.Errorf("desktop core exited before its API became ready: %v (last API error: %v)", r.coreErr, statusErr)
		default:
		}
		if time.Now().After(deadline) {
			return fmt.Errorf("desktop core API did not become ready: %w", statusErr)
		}
		time.Sleep(500 * time.Millisecond)
	}
}

func (r *benchmarkRunner) status(ctx context.Context) (service.StatusView, error) {
	var view service.StatusView
	if err := r.client.Do(ctx, http.MethodGet, "/api/status", nil, &view); err != nil {
		return service.StatusView{}, err
	}
	if view.Pass != nil && view.Pass.PID > 0 {
		r.corePID = view.Pass.PID
	}
	return view, nil
}

func (r *benchmarkRunner) settings(ctx context.Context) (config.Config, error) {
	var view struct {
		Config config.Config `json:"config"`
	}
	if err := r.client.Do(ctx, http.MethodGet, "/api/settings", nil, &view); err != nil {
		return config.Config{}, err
	}
	return view.Config, nil
}

func (r *benchmarkRunner) putSettings(ctx context.Context, cfg config.Config) error {
	return r.client.Do(ctx, http.MethodPut, "/api/settings", map[string]any{"config": cfg}, nil)
}

func (r *benchmarkRunner) power(ctx context.Context, on bool) error {
	return r.client.Do(ctx, http.MethodPost, "/api/power", map[string]bool{"on": on}, nil)
}

func captureBenchmarkStatus(view service.StatusView) benchmarkStatus {
	st := benchmarkStatus{
		Phase:        view.State.Phase,
		TunSupported: view.TunSupported,
		SystemProxy:  view.SystemProxy,
	}
	if view.Proxy != nil {
		st.Transport = view.Proxy.Transport
		st.Upstream = view.Proxy.Upstream
		st.StartedAt = view.Proxy.StartedAt
	}
	if view.Tun != nil {
		st.TunState = view.Tun.State
		st.TunUpstreamProgram = view.Tun.UpstreamProgram
	}
	if view.SystemProxyTaken != nil {
		st.SystemProxyTaken = view.SystemProxyTaken.By
		if st.SystemProxyTaken == "" {
			st.SystemProxyTaken = "another program changed the system proxy"
		}
	}
	if view.Pass != nil {
		st.CorePID = view.Pass.PID
		st.PassAccepting = view.Pass.Accepting
		st.PassLastError = view.Pass.LastError
	}
	if view.Exit != nil {
		st.ExitIPv4 = view.Exit.IPv4
		st.ExitIPv6 = view.Exit.IPv6
		st.ExitCountry = view.Exit.CountryCode
	}
	if view.Traffic != nil {
		st.Traffic = &benchmarkTraffic{
			Up: view.Traffic.Up, Down: view.Traffic.Down,
			DirectUp: view.Traffic.DirectUp, DirectDown: view.Traffic.DirectDown,
		}
	}
	return st
}

func (r *benchmarkRunner) snapshot() error {
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	cfg, err := r.settings(ctx)
	if err != nil {
		return fmt.Errorf("read settings before benchmark: %w", err)
	}
	view, err := r.status(ctx)
	if err != nil {
		return fmt.Errorf("read VPN state before benchmark: %w", err)
	}
	r.original = cfg
	r.originalStatus = captureBenchmarkStatus(view)
	r.originalOn = view.State.Phase != service.PhaseOff
	r.snapshotTaken = true
	return nil
}

func (r *benchmarkRunner) preflight() error {
	view, err := r.status(context.Background())
	if err != nil {
		return err
	}
	if !view.TunSupported || view.Tun == nil {
		return errors.New("benchmark requires the desktop app core with TUN support; a terminal-only or system-proxy-only core is not a valid whole-system test")
	}
	if r.original.Proxy.Server == "" {
		return errors.New("benchmark requires an exact proxy.server; recommended/fastest location selection can change the upstream between arms")
	}
	if view.Accounts["total"] == 0 {
		return errors.New("benchmark requires at least one configured account")
	}
	if view.SystemProxyTaken != nil {
		return errors.New("another program has replaced the system proxy; close other VPN/proxy programs before benchmarking")
	}
	base := filepath.Base(r.speedtest)
	for _, program := range r.original.Tun.Programs {
		if !program.UDPOnly && tunapi.MatchProgram(program.Name, base) {
			return fmt.Errorf("tun.programs excludes %s from the VPN; remove that exclusion or choose another Speedtest executable", base)
		}
	}
	if view.Tun.UpstreamProgram != "" && tunapi.MatchProgram(view.Tun.UpstreamProgram, base) {
		return fmt.Errorf("the upstream-proxy program %s would make Speedtest bypass the TUN", base)
	}
	return nil
}

func (r *benchmarkRunner) run() error {
	ctx := context.Background()
	// The direct baseline is measured before and after the alternating pairs.
	// A changed direct exit or a VPN exit equal to it invalidates the run.
	if err := r.runArm(ctx, "direct", 0); err != nil {
		return err
	}
	for trial := 1; trial <= r.opts.trials; trial++ {
		first, second := "h1", "h2"
		if trial%2 == 0 {
			first, second = second, first
		}
		for _, arm := range []string{first, second} {
			if err := r.runArm(ctx, arm, trial); err != nil {
				return err
			}
			if r.opts.interval > 0 {
				select {
				case <-time.After(r.opts.interval):
				case <-ctx.Done():
					return ctx.Err()
				}
			}
		}
	}
	return r.runArm(ctx, "direct", r.opts.trials+1)
}

func (r *benchmarkRunner) runArm(ctx context.Context, arm string, trial int) (retErr error) {
	r.sequence++
	rec := benchmarkRecord{
		Sequence: r.sequence,
		Trial:    trial,
		Kind:     arm,
		StartedAt: time.Now().UTC(),
	}
	if arm != "direct" {
		rec.RequestedTransport = arm
	}
	defer func() {
		if retErr != nil {
			rec.Error = retErr.Error()
		}
		rec.FinishedAt = time.Now().UTC()
		r.records = append(r.records, rec)
	}()

	// Always start from off. This closes the previous engine/TUN route and
	// prevents a session from one transport being reused in the next arm.
	opCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	err := r.power(opCtx, false)
	cancel()
	if err != nil {
		return fmt.Errorf("turn off before %s arm: %w", arm, err)
	}
	if err := r.waitArm(arm == "direct", ""); err != nil {
		return fmt.Errorf("wait for off state before %s arm: %w", arm, err)
	}

	settingsCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
	cfg, err := r.settings(settingsCtx)
	cancel()
	if err != nil {
		return fmt.Errorf("read settings for %s arm: %w", arm, err)
	}
	next := cfg
	next.Proxy.IPVersion = r.opts.ipVersion
	next.Proxy.UpstreamConnections = 1
	next.Proxy.IdleSleep = 0
	next.Network.WarpEnabled = false
	next.Network.WarpOnly = false
	next.Network.WarpAlways = false
	next.Network.UpstreamProxyEnabled = false
	next.Routing.Enabled = false
	if arm == "direct" {
		next.SystemProxy.Mode = config.SystemProxyClear
	} else {
		next.Proxy.Transport = arm
		next.SystemProxy.Mode = config.SystemProxyTun
	}
	settingsCtx, cancel = context.WithTimeout(ctx, 20*time.Second)
	err = r.putSettings(settingsCtx, next)
	cancel()
	if err != nil {
		return fmt.Errorf("save %s arm settings: %w", arm, err)
	}
	if arm != "direct" {
		powerCtx, cancel := context.WithTimeout(ctx, 20*time.Second)
		err = r.power(powerCtx, true)
		cancel()
		if err != nil {
			return fmt.Errorf("turn on %s arm: %w", arm, err)
		}
	}
	if err := r.waitArm(arm == "direct", arm); err != nil {
		return fmt.Errorf("wait for %s arm: %w", arm, err)
	}
	if r.opts.settle > 0 {
		time.Sleep(r.opts.settle)
	}

	statusCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	beforeView, err := r.status(statusCtx)
	cancel()
	if err != nil {
		return fmt.Errorf("read %s status before Speedtest: %w", arm, err)
	}
	before := captureBenchmarkStatus(beforeView)
	rec.StatusBefore = &before
	if err := r.validateArmStatus(before, arm); err != nil {
		return err
	}
	if arm != "direct" && r.expectedUpstream != "" && before.Upstream != r.expectedUpstream {
		return fmt.Errorf("upstream changed from %s to %s before %s arm", r.expectedUpstream, before.Upstream, arm)
	}
	if arm != "direct" && before.Traffic == nil {
		return errors.New("core traffic counters were unavailable before Speedtest; cannot prove that the VPN carried the test")
	}

	measureCtx, cancel := context.WithTimeout(ctx, r.opts.speedtestTimeout)
	measurement, measureErr := r.measure(measureCtx, rec.Sequence, arm)
	cancel()
	rec.Metrics = measurement.metrics
	rec.CPU = measurement.cpu
	rec.StdoutFile = measurement.stdoutFile
	rec.StderrFile = measurement.stderrFile

	statusCtx, cancel = context.WithTimeout(ctx, 15*time.Second)
	afterView, statusErr := r.status(statusCtx)
	cancel()
	if statusErr != nil {
		return errors.Join(measureErr, fmt.Errorf("read %s status after Speedtest: %w", arm, statusErr))
	}
	after := captureBenchmarkStatus(afterView)
	rec.StatusAfter = &after
	if err := r.validateArmStatus(after, arm); err != nil {
		return errors.Join(measureErr, err)
	}
	if arm != "direct" {
		if !before.StartedAt.Equal(after.StartedAt) || before.CorePID != after.CorePID {
			return errors.Join(measureErr, errors.New("the core engine restarted during Speedtest; the trial is invalid"))
		}
		if before.Traffic == nil || after.Traffic == nil {
			return errors.Join(measureErr, errors.New("core traffic counters were unavailable; cannot prove that Speedtest used the VPN"))
		}
		rec.ProxiedBytesDelta = (after.Traffic.Up + after.Traffic.Down) - (before.Traffic.Up + before.Traffic.Down)
		rec.DirectBytesDelta = (after.Traffic.DirectUp + after.Traffic.DirectDown) - (before.Traffic.DirectUp + before.Traffic.DirectDown)
		if rec.ProxiedBytesDelta <= 0 {
			return errors.Join(measureErr, fmt.Errorf("core observed no proxied Speedtest bytes (delta %d); the trial may have bypassed the VPN", rec.ProxiedBytesDelta))
		}
	}
	if measureErr != nil {
		return measureErr
	}
	if err := r.checkIdentity(rec.Kind, measurement.metrics); err != nil {
		return err
	}
	if arm != "direct" {
		r.expectedUpstream = before.Upstream
	}
	return nil
}

func (r *benchmarkRunner) validateArmStatus(st benchmarkStatus, arm string) error {
	if arm == "direct" {
		if st.Phase != service.PhaseOff {
			return fmt.Errorf("direct arm is not off (phase %q)", st.Phase)
		}
		if !st.TunSupported || st.TunState != service.TunOff {
			return fmt.Errorf("direct arm still has TUN state %q", st.TunState)
		}
		return nil
	}
	if st.Phase != service.PhaseRunning || !st.PassAccepting {
		return fmt.Errorf("%s arm is not ready (phase %q, pass accepting=%v)", arm, st.Phase, st.PassAccepting)
	}
	if st.Transport != arm || st.Upstream == "" {
		return fmt.Errorf("%s arm has active transport %q and upstream %q", arm, st.Transport, st.Upstream)
	}
	if !st.TunSupported || st.TunState != service.TunOn {
		return fmt.Errorf("%s arm has TUN state %q", arm, st.TunState)
	}
	if st.TunUpstreamProgram != "" && tunapi.MatchProgram(st.TunUpstreamProgram, filepath.Base(r.speedtest)) {
		return fmt.Errorf("%s arm excludes Speedtest through the upstream-proxy program %s", arm, st.TunUpstreamProgram)
	}
	return nil
}

// waitArm waits for the requested state, using the same validation as the
// post-measurement check. A failed arm can never be measured as ready.
func (r *benchmarkRunner) waitArm(off bool, arm string) error {
	deadline := time.Now().Add(r.opts.connectTimeout)
	var lastErr error
	for {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		view, err := r.status(ctx)
		cancel()
		if err == nil {
			st := captureBenchmarkStatus(view)
			if off {
				lastErr = r.validateArmStatus(st, "direct")
			} else {
				lastErr = r.validateArmStatus(st, arm)
			}
			if lastErr == nil {
				return nil
			}
		} else {
			lastErr = err
		}
		if time.Now().After(deadline) {
			return lastErr
		}
		time.Sleep(500 * time.Millisecond)
	}
}

func (r *benchmarkRunner) checkIdentity(arm string, metrics *speedtestMetrics) error {
	if metrics == nil {
		return errors.New("Speedtest produced no validated metrics")
	}
	if r.serverHost != "" && metrics.ServerHost != r.serverHost {
		return fmt.Errorf("Speedtest server host changed from %q to %q", r.serverHost, metrics.ServerHost)
	}
	if r.serverHost == "" {
		r.serverHost = metrics.ServerHost
	}
	if arm == "direct" {
		if r.directExit != "" && metrics.ExternalIP != r.directExit {
			return fmt.Errorf("direct exit changed from %s to %s", r.directExit, metrics.ExternalIP)
		}
		if r.directExit == "" {
			r.directExit = metrics.ExternalIP
		}
		return nil
	}
	if r.directExit != "" && metrics.ExternalIP == r.directExit {
		return fmt.Errorf("VPN arm exit %s equals the direct exit; Speedtest may have bypassed DayanVPN", metrics.ExternalIP)
	}
	if r.vpnExit != "" && metrics.ExternalIP != r.vpnExit {
		return fmt.Errorf("VPN exit changed from %s to %s between transports", r.vpnExit, metrics.ExternalIP)
	}
	r.vpnExit = metrics.ExternalIP
	return nil
}

func (r *benchmarkRunner) measure(ctx context.Context, sequence int, arm string) (measurement benchmarkMeasurement, retErr error) {
	prefix := fmt.Sprintf("%03d-%s", sequence, arm)
	measurement.stdoutFile = prefix + ".stdout"
	measurement.stderrFile = prefix + ".stderr"
	defer func() {
		if retErr != nil && measurement.cpu == nil {
			measurement.cpu = &benchmarkCPU{}
		}
	}()
	if err := ctx.Err(); err != nil {
		return measurement, err
	}
	args := []string{
		"--accept-license", "--accept-gdpr",
		"-f", "json", "-p", "no", "-s", strconv.Itoa(r.opts.serverID),
	}
	cmd := exec.Command(r.speedtest, args...)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	started := time.Now()
	if err := cmd.Start(); err != nil {
		_ = r.writeRaw(measurement.stdoutFile, stdout.Bytes())
		_ = r.writeRaw(measurement.stderrFile, stderr.Bytes())
		return measurement, fmt.Errorf("start Speedtest: %w", err)
	}

	speedStart, speedStartErr := readBenchmarkProcessTimes(cmd.Process.Pid)
	coreStart, coreStartErr := r.readCoreTimes()
	lastSpeed, lastCore := speedStart, coreStart
	lastSpeedErr, lastCoreErr := speedStartErr, coreStartErr
	done := make(chan error, 1)
	go func() { done <- cmd.Wait() }()
	ticker := time.NewTicker(250 * time.Millisecond)
	defer ticker.Stop()
	var waitErr error
	timedOut := false
	for waiting := true; waiting; {
		select {
		case waitErr = <-done:
			waiting = false
		case <-ticker.C:
			if sample, err := readBenchmarkProcessTimes(cmd.Process.Pid); err == nil {
				lastSpeed, lastSpeedErr = sample, nil
			} else {
				lastSpeedErr = err
			}
			if sample, err := r.readCoreTimes(); err == nil {
				lastCore, lastCoreErr = sample, nil
			} else {
				lastCoreErr = err
			}
		case <-ctx.Done():
			timedOut = true
			_ = cmd.Process.Kill()
			waitErr = <-done
			waiting = false
		}
	}
	elapsed := time.Since(started)
	// The process handle usually remains queryable after Wait on Windows. If
	// it does not, the last periodic sample is used and the error is recorded.
	if sample, err := readBenchmarkProcessTimes(cmd.Process.Pid); err == nil {
		lastSpeed, lastSpeedErr = sample, nil
	} else if speedStartErr == nil {
		lastSpeedErr = err
	}
	if sample, err := r.readCoreTimes(); err == nil {
		lastCore, lastCoreErr = sample, nil
	} else if coreStartErr == nil {
		lastCoreErr = err
	}
	cpu := &benchmarkCPU{ElapsedSeconds: elapsed.Seconds()}
	cpu.SpeedtestCPUSeconds, cpu.SpeedtestCPUPercent, cpu.SpeedtestError = benchmarkCPUDelta(speedStart, lastSpeed, speedStartErr, lastSpeedErr, elapsed)
	cpu.CoreCPUSeconds, cpu.CoreCPUPercent, cpu.CoreError = benchmarkCPUDelta(coreStart, lastCore, coreStartErr, lastCoreErr, elapsed)
	measurement.cpu = cpu
	_ = r.writeRaw(measurement.stdoutFile, stdout.Bytes())
	_ = r.writeRaw(measurement.stderrFile, stderr.Bytes())
	if timedOut {
		return measurement, fmt.Errorf("Speedtest exceeded -benchmark-speedtest-timeout: %w", ctx.Err())
	}
	if waitErr != nil {
		return measurement, fmt.Errorf("Speedtest failed: %w (stderr: %s)", waitErr, strings.TrimSpace(stderr.String()))
	}
	payload, err := parseSpeedtestPayload(stdout.Bytes(), r.opts.serverID)
	if err != nil {
		return measurement, err
	}
	metrics, err := speedtestMetricsFromPayload(payload)
	if err != nil {
		return measurement, err
	}
	measurement.metrics = metrics
	return measurement, nil
}

func (r *benchmarkRunner) readCoreTimes() (benchmarkProcessTimes, error) {
	if r.corePID <= 0 {
		return benchmarkProcessTimes{}, errors.New("core PID is not available")
	}
	return readBenchmarkProcessTimes(r.corePID)
}

func (r *benchmarkRunner) writeRaw(name string, data []byte) error {
	return os.WriteFile(filepath.Join(r.outputDir, name), data, 0o600)
}

func parseSpeedtestPayload(data []byte, serverID int) (*speedtestPayload, error) {
	var payload speedtestPayload
	if err := json.Unmarshal(bytes.TrimSpace(data), &payload); err != nil {
		return nil, fmt.Errorf("parse Speedtest JSON: %w", err)
	}
	if payload.Type != "result" {
		if payload.Error != "" || payload.Message != "" {
			return nil, fmt.Errorf("Speedtest returned %s: %s %s", payload.Type, payload.Error, payload.Message)
		}
		return nil, fmt.Errorf("Speedtest returned type %q, not result", payload.Type)
	}
	if payload.Server.ID != serverID {
		return nil, fmt.Errorf("Speedtest server ID=%d, requested %d", payload.Server.ID, serverID)
	}
	return &payload, nil
}

func speedtestMetricsFromPayload(p *speedtestPayload) (*speedtestMetrics, error) {
	if p.Ping == nil || p.Ping.Latency == nil {
		return nil, errors.New("Speedtest JSON is missing ping.latency")
	}
	if p.Download == nil || p.Download.Bandwidth == nil || *p.Download.Bandwidth <= 0 {
		return nil, errors.New("Speedtest JSON is missing a positive download.bandwidth")
	}
	if p.Upload == nil || p.Upload.Bandwidth == nil || *p.Upload.Bandwidth <= 0 {
		return nil, errors.New("Speedtest JSON is missing a positive upload.bandwidth")
	}
	if p.Download.Latency == nil || p.Download.Latency.IQM == nil {
		return nil, errors.New("Speedtest JSON is missing download.latency.iqm (loaded latency)")
	}
	if p.Upload.Latency == nil || p.Upload.Latency.IQM == nil {
		return nil, errors.New("Speedtest JSON is missing upload.latency.iqm (loaded latency)")
	}
	if p.externalIP() == "" {
		return nil, errors.New("Speedtest JSON is missing interface.externalIp; the exit cannot be verified")
	}
	m := &speedtestMetrics{
		Timestamp:               p.Timestamp,
		DownloadMbps:            *p.Download.Bandwidth * 8 / 1e6,
		UploadMbps:              *p.Upload.Bandwidth * 8 / 1e6,
		IdleLatencyMS:           *p.Ping.Latency,
		DownloadLoadedLatencyMS: *p.Download.Latency.IQM,
		UploadLoadedLatencyMS:   *p.Upload.Latency.IQM,
		PacketLossPercent:       p.PacketLoss,
		ServerID:                p.Server.ID,
		ServerHost:              p.Server.Host,
		ExternalIP:              p.externalIP(),
		ResultURL:               p.Result.URL,
	}
	if p.Download.Bytes != nil {
		m.DownloadBytes = *p.Download.Bytes
	}
	if p.Upload.Bytes != nil {
		m.UploadBytes = *p.Upload.Bytes
	}
	return m, nil
}

func benchmarkCPUDelta(start, end benchmarkProcessTimes, startErr, endErr error, elapsed time.Duration) (seconds, percent float64, errText string) {
	if startErr != nil {
		return 0, 0, startErr.Error()
	}
	if endErr != nil {
		return 0, 0, endErr.Error()
	}
	delta := end.total() - start.total()
	if delta < 0 {
		return 0, 0, "process CPU time moved backwards"
	}
	seconds = delta.Seconds()
	if elapsed > 0 {
		percent = seconds / elapsed.Seconds() * 100
	}
	return seconds, percent, ""
}

func (r *benchmarkRunner) cleanup() error {
	var errs []error
	if r.snapshotTaken && r.client != nil {
		ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		cfg, err := r.settings(ctx)
		if err != nil {
			errs = append(errs, fmt.Errorf("read settings for benchmark cleanup: %w", err))
		} else {
			// Restore only fields changed by the harness. In particular, do not
			// overwrite account order or dashboard credentials with a snapshot.
			cfg.Proxy = r.original.Proxy
			cfg.Network = r.original.Network
			cfg.Routing = r.original.Routing
			cfg.SystemProxy = r.original.SystemProxy
			if err := r.putSettings(ctx, cfg); err != nil {
				errs = append(errs, fmt.Errorf("restore benchmark settings: %w", err))
			}
		}
		if err := r.power(ctx, r.originalOn); err != nil {
			errs = append(errs, fmt.Errorf("restore original VPN power state: %w", err))
		}
		cancel()
	}
	if r.ownsCore && r.coreCmd != nil && r.coreCmd.Process != nil {
		select {
		case <-r.coreDone:
		default:
			ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
			_ = r.client.ExitApp(ctx)
			cancel()
			select {
			case <-r.coreDone:
			case <-time.After(5 * time.Second):
				_ = r.coreCmd.Process.Kill()
				<-r.coreDone
			}
		}
	}
	if r.coreOut != nil {
		if err := r.coreOut.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	if r.coreErrOut != nil {
		if err := r.coreErrOut.Close(); err != nil {
			errs = append(errs, err)
		}
	}
	return errors.Join(errs...)
}

type benchmarkArmSummary struct {
	Count                   int      `json:"count"`
	DownloadMbps            *float64 `json:"download_mbps_median,omitempty"`
	UploadMbps              *float64 `json:"upload_mbps_median,omitempty"`
	IdleLatencyMS           *float64 `json:"idle_latency_ms_median,omitempty"`
	DownloadLoadedLatencyMS *float64 `json:"download_loaded_latency_ms_median,omitempty"`
	UploadLoadedLatencyMS   *float64 `json:"upload_loaded_latency_ms_median,omitempty"`
}

type benchmarkSummary struct {
	GeneratedAt time.Time                       `json:"generated_at"`
	Trials      int                             `json:"trials"`
	Records     int                             `json:"records"`
	Failed      int                             `json:"failed"`
	Arms        map[string]benchmarkArmSummary `json:"arms"`
	H1MinusH2   map[string]float64              `json:"h1_minus_h2,omitempty"`
}

func (r *benchmarkRunner) summarize() benchmarkSummary {
	s := benchmarkSummary{GeneratedAt: time.Now().UTC(), Trials: r.opts.trials, Records: len(r.records), Arms: make(map[string]benchmarkArmSummary)}
	values := make(map[string]map[string][]float64)
	for _, rec := range r.records {
		if rec.Error != "" {
			s.Failed++
		}
		if rec.Metrics == nil {
			continue
		}
		if values[rec.Kind] == nil {
			values[rec.Kind] = make(map[string][]float64)
		}
		m := rec.Metrics
		values[rec.Kind]["download"] = append(values[rec.Kind]["download"], m.DownloadMbps)
		values[rec.Kind]["upload"] = append(values[rec.Kind]["upload"], m.UploadMbps)
		values[rec.Kind]["idle"] = append(values[rec.Kind]["idle"], m.IdleLatencyMS)
		values[rec.Kind]["download_loaded"] = append(values[rec.Kind]["download_loaded"], m.DownloadLoadedLatencyMS)
		values[rec.Kind]["upload_loaded"] = append(values[rec.Kind]["upload_loaded"], m.UploadLoadedLatencyMS)
	}
	for arm, metrics := range values {
		entry := benchmarkArmSummary{Count: len(metrics["download"])}
		entry.DownloadMbps = medianPointer(metrics["download"])
		entry.UploadMbps = medianPointer(metrics["upload"])
		entry.IdleLatencyMS = medianPointer(metrics["idle"])
		entry.DownloadLoadedLatencyMS = medianPointer(metrics["download_loaded"])
		entry.UploadLoadedLatencyMS = medianPointer(metrics["upload_loaded"])
		s.Arms[arm] = entry
	}
	h1, h2 := s.Arms["h1"], s.Arms["h2"]
	if h1.DownloadMbps != nil && h2.DownloadMbps != nil {
		s.H1MinusH2 = map[string]float64{
			"download_mbps": *h1.DownloadMbps - *h2.DownloadMbps,
			"upload_mbps": *h1.UploadMbps - *h2.UploadMbps,
			"idle_latency_ms": *h1.IdleLatencyMS - *h2.IdleLatencyMS,
			"download_loaded_latency_ms": *h1.DownloadLoadedLatencyMS - *h2.DownloadLoadedLatencyMS,
			"upload_loaded_latency_ms": *h1.UploadLoadedLatencyMS - *h2.UploadLoadedLatencyMS,
		}
	}
	return s
}

func medianPointer(values []float64) *float64 {
	if len(values) == 0 {
		return nil
	}
	ordered := append([]float64(nil), values...)
	for i := 1; i < len(ordered); i++ {
		for j := i; j > 0 && ordered[j] < ordered[j-1]; j-- {
			ordered[j], ordered[j-1] = ordered[j-1], ordered[j]
		}
	}
	middle := len(ordered) / 2
	var median float64
	if len(ordered)%2 == 1 {
		median = ordered[middle]
	} else {
		median = (ordered[middle-1] + ordered[middle]) / 2
	}
	return &median
}

func (r *benchmarkRunner) writeReports() error {
	if r.outputDir == "" {
		return nil
	}
	records := struct {
		Options benchmarkOptions `json:"options"`
		Records []benchmarkRecord `json:"records"`
	}{Options: r.opts, Records: r.records}
	if err := writeBenchmarkJSON(filepath.Join(r.outputDir, "records.json"), records); err != nil {
		return err
	}
	summary := r.summarize()
	if err := writeBenchmarkJSON(filepath.Join(r.outputDir, "summary.json"), summary); err != nil {
		return err
	}
	var markdown strings.Builder
	markdown.WriteString("# DayanVPN Windows transport A/B\n\n")
	markdown.WriteString("Descriptive measurements only; no throughput improvement is claimed.\n\n")
	markdown.WriteString("| Trial | Arm | Download Mbps | Upload Mbps | Idle ms | Download loaded ms | Upload loaded ms | Error |\n")
	markdown.WriteString("|---:|:---|---:|---:|---:|---:|---:|:---|\n")
	for _, rec := range r.records {
		if rec.Metrics == nil {
			fmt.Fprintf(&markdown, "| %d | %s | | | | | | %s |\n", rec.Trial, rec.Kind, rec.Error)
			continue
		}
		m := rec.Metrics
		fmt.Fprintf(&markdown, "| %d | %s | %.3f | %.3f | %.3f | %.3f | %.3f | %s |\n", rec.Trial, rec.Kind, m.DownloadMbps, m.UploadMbps, m.IdleLatencyMS, m.DownloadLoadedLatencyMS, m.UploadLoadedLatencyMS, rec.Error)
	}
	markdown.WriteString("\nRaw Speedtest stdout/stderr, sanitized status snapshots, CPU samples, and normalized records are in this directory.\n")
	return os.WriteFile(filepath.Join(r.outputDir, "summary.md"), []byte(markdown.String()), 0o600)
}

func writeBenchmarkJSON(path string, value any) error {
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, append(data, '\n'), 0o600)
}
