package fcore

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"time"

	xrayNet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/session"
	"github.com/xtls/xray-core/core"
	_ "github.com/xtls/xray-core/main/distro/all"
)

// ProbeRequest measures one node: GET URL through OutboundTag of XrayJSON
// (a configuration with outbounds only: the node and its dialer chain).
type ProbeRequest struct {
	XrayJSON    string `json:"xrayJson"`
	OutboundTag string `json:"outboundTag"`
	URL         string `json:"url"`
	// MaxBytes stops the download early once read; 0 = 512 KiB.
	MaxBytes int64 `json:"maxBytes"`
	// TimeoutMs bounds the whole probe; 0 = 15 s.
	TimeoutMs int64 `json:"timeoutMs"`
	// StallMs: no new bytes for this long after the first ones counts as a
	// stall; 0 = 2.5 s.
	StallMs int64 `json:"stallMs"`
	// A stall after StallAfterMin..StallAfterMax bytes is a cut-off (DPI
	// passes a few KB, then stops the flow). 0/0 = 1 KiB..32 KiB.
	StallAfterMin int64 `json:"stallAfterMin"`
	StallAfterMax int64 `json:"stallAfterMax"`
	// Drop: speed of the last EndWindow bytes below DropRatio times the
	// speed of the first StartWindow bytes. 0 = 0.2, 32 KiB, 128 KiB.
	DropRatio   float64 `json:"dropRatio"`
	StartWindow int64   `json:"startWindow"`
	EndWindow   int64   `json:"endWindow"`
	// SkipBytes: the first bytes (the connection speeding up) are not
	// counted in Kbps; 0 = all bytes count.
	SkipBytes int64 `json:"skipBytes"`
}

// ProbeResult is what the App ranks nodes by.
type ProbeResult struct {
	// FirstByteMs: request start to the first body byte; -1 = none.
	FirstByteMs int64 `json:"firstByteMs"`
	Bytes       int64 `json:"bytes"`
	DurationMs  int64 `json:"durationMs"`
	// Kbps over the body transfer (first byte, or the first byte after
	// SkipBytes, to the end), kilobits/s.
	Kbps int64 `json:"kbps"`
	// Complete: MaxBytes or the whole body arrived.
	Complete bool `json:"complete"`
	// Stalled: bytes arrived, then no progress for StallMs.
	Stalled bool `json:"stalled"`
	// CutOff: the stall came after StallAfterMin..StallAfterMax bytes.
	CutOff bool `json:"cutOff"`
	// Drop: the end of the transfer was much slower than its start.
	Drop      bool   `json:"drop"`
	StartKbps int64  `json:"startKbps"`
	EndKbps   int64  `json:"endKbps"`
	Error     string `json:"error,omitempty"`
}

const (
	defaultMaxBytes = 512 * 1024
	defaultTimeout  = 15 * time.Second
	defaultStall    = 2500 * time.Millisecond
	defaultStallMin = 1024
	defaultStallMax = 32 * 1024
	defaultDrop     = 0.2
	defaultStartWin = 32 * 1024
	defaultEndWin   = 128 * 1024
)

type sample struct {
	at    time.Time
	bytes int64
}

// kbps between two samples; 0 when the interval is empty.
func kbps(from, to sample) int64 {
	elapsed := to.at.Sub(from.at)
	if elapsed <= 0 || to.bytes <= from.bytes {
		return 0
	}
	return (to.bytes - from.bytes) * 8 * int64(time.Second) / int64(elapsed) / 1000
}

// windowSpeeds: speed of the first `start` bytes after the first byte and of
// the last `end` bytes; zeros when the transfer is too short for a window.
func windowSpeeds(samples []sample, start, end int64) (int64, int64) {
	if len(samples) < 2 {
		return 0, 0
	}
	first := samples[0]
	last := samples[len(samples)-1]
	var startKbps, endKbps int64
	for _, s := range samples[1:] {
		if s.bytes-first.bytes >= start {
			startKbps = kbps(first, s)
			break
		}
	}
	if last.bytes-first.bytes >= start+end {
		for i := len(samples) - 2; i >= 0; i-- {
			if last.bytes-samples[i].bytes >= end {
				endKbps = kbps(samples[i], last)
				break
			}
		}
	}
	return startKbps, endKbps
}

// afterSkip: speed from the first sample at or past skip bytes to the last
// sample; 0 when skip is off or nothing came after it.
func afterSkip(samples []sample, skip int64) int64 {
	if skip <= 0 || len(samples) < 2 {
		return 0
	}
	last := samples[len(samples)-1]
	for _, s := range samples[:len(samples)-1] {
		if s.bytes >= skip {
			return kbps(s, last)
		}
	}
	return 0
}

// ProbeDownload starts a private Xray instance with the node's outbounds
// only, so it never touches the running VPN, and measures the download.
func ProbeDownload(req ProbeRequest) (ProbeResult, error) {
	if req.XrayJSON == "" || req.OutboundTag == "" || req.URL == "" {
		return ProbeResult{}, errors.New("xrayJson, outboundTag and url are required")
	}
	config, err := core.LoadConfig("json", strings.NewReader(req.XrayJSON))
	if err != nil {
		return ProbeResult{}, fmt.Errorf("load config: %w", err)
	}
	server, err := core.New(config)
	if err != nil {
		return ProbeResult{}, fmt.Errorf("create instance: %w", err)
	}
	if err := server.Start(); err != nil {
		_ = server.Close()
		return ProbeResult{}, fmt.Errorf("start instance: %w", err)
	}
	defer server.Close()

	dial := func(ctx context.Context, network, address string) (net.Conn, error) {
		if network != "tcp" && network != "tcp4" && network != "tcp6" {
			return nil, fmt.Errorf("unsupported network %q", network)
		}
		destination, err := xrayNet.ParseDestination("tcp:" + address)
		if err != nil {
			return nil, err
		}
		ctx = session.SetForcedOutboundTagToContext(ctx, req.OutboundTag)
		return core.Dial(ctx, server, destination)
	}
	return measure(dial, req), nil
}

type dialFunc func(ctx context.Context, network, address string) (net.Conn, error)

// measure is the transport-independent part, tested with a plain dialer.
func measure(dial dialFunc, req ProbeRequest) ProbeResult {
	maxBytes := req.MaxBytes
	if maxBytes <= 0 {
		maxBytes = defaultMaxBytes
	}
	timeout := time.Duration(req.TimeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = defaultTimeout
	}
	stall := time.Duration(req.StallMs) * time.Millisecond
	if stall <= 0 {
		stall = defaultStall
	}
	stallMin, stallMax := req.StallAfterMin, req.StallAfterMax
	if stallMin <= 0 || stallMax < stallMin {
		stallMin, stallMax = defaultStallMin, defaultStallMax
	}
	dropRatio := req.DropRatio
	if dropRatio <= 0 || dropRatio >= 1 {
		dropRatio = defaultDrop
	}
	startWindow, endWindow := req.StartWindow, req.EndWindow
	if startWindow <= 0 || endWindow <= 0 {
		startWindow, endWindow = defaultStartWin, defaultEndWin
	}

	transport := &http.Transport{DialContext: dial, DisableKeepAlives: true}
	defer transport.CloseIdleConnections()
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	result := ProbeResult{FirstByteMs: -1}
	start := time.Now()
	finish := func(err error) ProbeResult {
		result.DurationMs = time.Since(start).Milliseconds()
		if err != nil {
			result.Error = err.Error()
		}
		return result
	}

	httpReq, err := http.NewRequestWithContext(ctx, http.MethodGet, req.URL, nil)
	if err != nil {
		return finish(err)
	}
	httpReq.Header.Set("Cache-Control", "no-cache")
	resp, err := transport.RoundTrip(httpReq)
	if err != nil {
		return finish(err)
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode > 299 {
		return finish(fmt.Errorf("status %d", resp.StatusCode))
	}

	// A watchdog cancels the request when no bytes arrive for `stall`.
	progress := make(chan struct{}, 1)
	stalled := make(chan struct{})
	done := make(chan struct{})
	defer close(done)
	go func() {
		timer := time.NewTimer(stall)
		defer timer.Stop()
		for {
			select {
			case <-done:
				return
			case <-progress:
				if !timer.Stop() {
					select {
					case <-timer.C:
					default:
					}
				}
				timer.Reset(stall)
			case <-timer.C:
				close(stalled)
				cancel()
				return
			}
		}
	}()

	var firstByte time.Time
	var samples []sample
	buffer := make([]byte, 32*1024)
	var readErr error
	for result.Bytes < maxBytes {
		n, err := resp.Body.Read(buffer)
		if n > 0 {
			if result.Bytes == 0 {
				firstByte = time.Now()
				result.FirstByteMs = firstByte.Sub(start).Milliseconds()
			}
			result.Bytes += int64(n)
			samples = append(samples, sample{at: time.Now(), bytes: result.Bytes})
			select {
			case progress <- struct{}{}:
			default:
			}
		}
		if err != nil {
			if !errors.Is(err, io.EOF) {
				readErr = err
			}
			break
		}
	}
	result.Complete = readErr == nil
	if !firstByte.IsZero() {
		elapsed := time.Since(firstByte)
		if elapsed > 0 {
			result.Kbps = result.Bytes * 8 * int64(time.Second) /
				int64(elapsed) / 1000
		}
	}
	if skipped := afterSkip(samples, req.SkipBytes); skipped > 0 {
		result.Kbps = skipped
	}
	result.StartKbps, result.EndKbps = windowSpeeds(samples, startWindow, endWindow)
	if result.StartKbps > 0 && result.EndKbps > 0 &&
		float64(result.EndKbps) < dropRatio*float64(result.StartKbps) {
		result.Drop = true
	}
	select {
	case <-stalled:
		result.Stalled = readErr != nil && result.Bytes > 0
	default:
	}
	if result.Stalled {
		result.CutOff = result.Bytes >= stallMin && result.Bytes <= stallMax
		return finish(errors.New("transfer stalled"))
	}
	return finish(readErr)
}
