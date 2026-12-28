package main

import (
	"strings"
	"testing"
	"time"
)

const benchmarkResultJSON = `{
  "type": "result",
  "timestamp": "2026-12-27T10:00:00Z",
  "ping": {"latency": 20.5, "jitter": 1.2},
  "download": {
    "bandwidth": 12500000,
    "bytes": 125000000,
    "elapsed": 10000,
    "latency": {"iqm": 40.25, "low": 30, "high": 80, "jitter": 2}
  },
  "upload": {
    "bandwidth": 6250000,
    "bytes": 62500000,
    "elapsed": 10000,
    "latency": {"iqm": 60.5, "low": 45, "high": 100, "jitter": 3}
  },
  "packetLoss": 0.25,
  "interface": {"externalIp": "203.0.113.10"},
  "server": {"id": 12345, "host": "speedtest.example:8080"},
  "result": {"url": "https://www.speedtest.net/result/c/example"}
}`

func TestSpeedtestMetricsUnitsAndRequiredFields(t *testing.T) {
	payload, err := parseSpeedtestPayload([]byte(benchmarkResultJSON), 12345)
	if err != nil {
		t.Fatal(err)
	}
	metrics, err := speedtestMetricsFromPayload(payload)
	if err != nil {
		t.Fatal(err)
	}
	if metrics.DownloadMbps != 100 || metrics.UploadMbps != 50 {
		t.Fatalf("bandwidth conversion = %.3f/%.3f Mbps, want 100/50 (JSON is bytes/s)", metrics.DownloadMbps, metrics.UploadMbps)
	}
	if metrics.IdleLatencyMS != 20.5 || metrics.DownloadLoadedLatencyMS != 40.25 || metrics.UploadLoadedLatencyMS != 60.5 {
		t.Fatalf("latency metrics = %+v", metrics)
	}
	if metrics.ExternalIP != "203.0.113.10" || metrics.ServerID != 12345 || metrics.PacketLossPercent == nil || *metrics.PacketLossPercent != 0.25 {
		t.Fatalf("identity/loss metrics = %+v", metrics)
	}
}

func TestSpeedtestRejectsWrongServerAndMissingLoadedLatency(t *testing.T) {
	if _, err := parseSpeedtestPayload([]byte(benchmarkResultJSON), 999); err == nil || !strings.Contains(err.Error(), "server ID") {
		t.Fatalf("wrong server error = %v", err)
	}
	for _, tc := range []struct{ name, remove, with, want string }{
		{"download loaded latency", `"latency": {"iqm": 40.25, "low": 30, "high": 80, "jitter": 2}`, `"latency": {}`, "download.latency.iqm"},
		{"upload loaded latency", `"latency": {"iqm": 60.5, "low": 45, "high": 100, "jitter": 3}`, `"latency": {}`, "upload.latency.iqm"},
		{"exit identity", `"externalIp": "203.0.113.10"`, "", "externalIp"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := strings.Replace(benchmarkResultJSON, tc.remove, tc.with, 1)
			payload, err := parseSpeedtestPayload([]byte(body), 12345)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := speedtestMetricsFromPayload(payload); err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("error = %v, want mention of %s", err, tc.want)
			}
		})
	}
}

func TestSpeedtestRejectsMalformedAndErrorResults(t *testing.T) {
	if _, err := parseSpeedtestPayload([]byte(`{"type":"error","error":"license"}`), 12345); err == nil {
		t.Fatal("error result was accepted")
	}
	if _, err := parseSpeedtestPayload([]byte(`not json`), 12345); err == nil {
		t.Fatal("malformed JSON was accepted")
	}
}

func TestBenchmarkOptionsValidate(t *testing.T) {
	valid := benchmarkOptions{speedtest: "speedtest.exe", serverID: 1, trials: 1, connectTimeout: time.Second, speedtestTimeout: time.Second, ipVersion: "ipv4"}
	if err := valid.validate(); err != nil {
		t.Fatal(err)
	}
	for name, change := range map[string]func(*benchmarkOptions){
		"server": func(o *benchmarkOptions) { o.serverID = 0 },
		"trials": func(o *benchmarkOptions) { o.trials = 0 },
		"timeout": func(o *benchmarkOptions) { o.speedtestTimeout = 0 },
		"IP version": func(o *benchmarkOptions) { o.ipVersion = "auto" },
	} {
		t.Run(name, func(t *testing.T) {
			opts := valid
			change(&opts)
			if err := opts.validate(); err == nil {
				t.Fatal("invalid options were accepted")
			}
		})
	}
}

func TestBenchmarkCPUDelta(t *testing.T) {
	start := benchmarkProcessTimes{kernel: 100 * time.Millisecond, user: 200 * time.Millisecond}
	end := benchmarkProcessTimes{kernel: 300 * time.Millisecond, user: 500 * time.Millisecond}
	seconds, percent, errText := benchmarkCPUDelta(start, end, nil, nil, 2*time.Second)
	if errText != "" || seconds != 0.5 || percent != 25 {
		t.Fatalf("CPU delta = %v seconds, %v%%, %q", seconds, percent, errText)
	}
	if _, _, errText := benchmarkCPUDelta(start, end, nil, nil, 0); errText != "" {
		t.Fatalf("zero elapsed should not invent a percentage: %q", errText)
	}
	if _, _, errText := benchmarkCPUDelta(start, start, nil, nil, time.Second); errText != "" {
		t.Fatalf("zero CPU delta: %q", errText)
	}
}

func TestMedianPointer(t *testing.T) {
	if got := medianPointer(nil); got != nil {
		t.Fatalf("empty median = %v", *got)
	}
	if got := medianPointer([]float64{9, 1, 5}); got == nil || *got != 5 {
		t.Fatalf("odd median = %v", got)
	}
	if got := medianPointer([]float64{9, 1, 5, 3}); got == nil || *got != 4 {
		t.Fatalf("even median = %v", got)
	}
}
