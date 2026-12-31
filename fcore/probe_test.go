package fcore

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func plainDial(ctx context.Context, network, address string) (net.Conn, error) {
	var d net.Dialer
	return d.DialContext(ctx, network, address)
}

func TestMeasureCompleteDownload(t *testing.T) {
	body := strings.Repeat("x", 300*1024)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(body))
	}))
	defer server.Close()

	result := measure(plainDial, ProbeRequest{URL: server.URL, MaxBytes: 1 << 20})
	if result.Error != "" || !result.Complete || result.CutOff {
		t.Fatalf("unexpected result %+v", result)
	}
	if result.Bytes != int64(len(body)) || result.FirstByteMs < 0 {
		t.Fatalf("bytes %d first %d", result.Bytes, result.FirstByteMs)
	}
}

func TestMeasureStopsAtMaxBytes(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		chunk := []byte(strings.Repeat("y", 64*1024))
		for i := 0; i < 64; i++ {
			if _, err := w.Write(chunk); err != nil {
				return
			}
		}
	}))
	defer server.Close()

	result := measure(plainDial, ProbeRequest{URL: server.URL, MaxBytes: 100 * 1024})
	if !result.Complete || result.Bytes < 100*1024 || result.Bytes > 200*1024 {
		t.Fatalf("unexpected result %+v", result)
	}
}

// DPI-like cut-off: a few KB pass, then the flow stops.
func TestMeasureDetectsCutOff(t *testing.T) {
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "1048576")
		_, _ = w.Write([]byte(strings.Repeat("z", 4*1024)))
		w.(http.Flusher).Flush()
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}))
	defer func() {
		close(release)
		server.Close()
	}()

	start := time.Now()
	result := measure(plainDial, ProbeRequest{
		URL:       server.URL,
		StallMs:   300,
		TimeoutMs: 5000,
	})
	if !result.CutOff || !result.Stalled || result.Complete || result.Bytes != 4*1024 {
		t.Fatalf("unexpected result %+v", result)
	}
	if time.Since(start) > 3*time.Second {
		t.Fatalf("stall was not detected early: %v", time.Since(start))
	}
}

func TestMeasureReportsHTTPErrors(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusForbidden)
	}))
	defer server.Close()

	result := measure(plainDial, ProbeRequest{URL: server.URL})
	if result.Error != "status 403" || result.Bytes != 0 || result.FirstByteMs != -1 {
		t.Fatalf("unexpected result %+v", result)
	}
}

func TestInvokeValidatesRequests(t *testing.T) {
	var res response
	if err := json.Unmarshal([]byte(Invoke(`{"method":"version"}`)), &res); err != nil {
		t.Fatal(err)
	}
	if !res.Success {
		t.Fatalf("version failed: %+v", res)
	}
	for _, input := range []string{
		`not json`,
		`{"method":"nope"}`,
		`{"method":"probeDownload","payload":{}}`,
	} {
		if err := json.Unmarshal([]byte(Invoke(input)), &res); err != nil {
			t.Fatal(err)
		}
		if res.Success || res.Err == "" {
			t.Fatalf("%s: expected an error, got %+v", input, res)
		}
	}
}

// A real Xray instance with a freedom outbound downloads through core.Dial.
func TestProbeDownloadThroughXray(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(strings.Repeat("q", 64*1024)))
	}))
	defer server.Close()

	result, err := ProbeDownload(ProbeRequest{
		XrayJSON:    `{"outbounds":[{"tag":"node","protocol":"freedom"}]}`,
		OutboundTag: "node",
		URL:         server.URL,
	})
	if err != nil {
		t.Fatal(err)
	}
	if !result.Complete || result.Bytes != 64*1024 {
		t.Fatalf("unexpected result %+v", result)
	}
}

// A stall after the cut-off range is a stall, not a cut-off.
func TestMeasureLateStallIsNotCutOff(t *testing.T) {
	release := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "1048576")
		_, _ = w.Write([]byte(strings.Repeat("z", 100*1024)))
		w.(http.Flusher).Flush()
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}))
	defer func() {
		close(release)
		server.Close()
	}()

	result := measure(plainDial, ProbeRequest{URL: server.URL, StallMs: 300})
	if !result.Stalled || result.CutOff || result.Complete {
		t.Fatalf("unexpected result %+v", result)
	}
}

// Throttling after the first bytes: the end is far slower than the start.
func TestMeasureDetectsDrop(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		flusher := w.(http.Flusher)
		_, _ = w.Write([]byte(strings.Repeat("a", 64*1024)))
		flusher.Flush()
		for i := 0; i < 16; i++ {
			time.Sleep(60 * time.Millisecond)
			if _, err := w.Write([]byte(strings.Repeat("b", 8*1024))); err != nil {
				return
			}
			flusher.Flush()
		}
	}))
	defer server.Close()

	result := measure(plainDial, ProbeRequest{URL: server.URL, StallMs: 2000})
	if !result.Complete || !result.Drop || result.EndKbps >= result.StartKbps {
		t.Fatalf("unexpected result %+v", result)
	}
}

func TestWindowSpeeds(t *testing.T) {
	base := time.Unix(0, 0)
	samples := []sample{
		{base, 1024},
		{base.Add(10 * time.Millisecond), 33 * 1024},
		{base.Add(1000 * time.Millisecond), 161 * 1024},
		{base.Add(2000 * time.Millisecond), 289 * 1024},
	}
	start, end := windowSpeeds(samples, 32*1024, 128*1024)
	if start != 26214 || end != 1048 {
		t.Fatalf("start %d end %d", start, end)
	}
	if s, e := windowSpeeds(samples[:2], 32*1024, 128*1024); s == 0 || e != 0 {
		t.Fatalf("short transfer: %d %d", s, e)
	}
}

func TestAfterSkip(t *testing.T) {
	at := time.Unix(0, 0)
	samples := []sample{
		{at: at, bytes: 32 * 1024},
		{at: at.Add(400 * time.Millisecond), bytes: 128 * 1024},
		{at: at.Add(500 * time.Millisecond), bytes: 256 * 1024},
	}
	// 128 KiB in 100 ms after the ramp: 10 485 kbit/s.
	if got := afterSkip(samples, 128*1024); got != 10485 {
		t.Fatalf("after skip %d", got)
	}
	if got := afterSkip(samples, 0); got != 0 {
		t.Fatalf("skip off %d", got)
	}
	if got := afterSkip(samples, 300*1024); got != 0 {
		t.Fatalf("nothing after skip %d", got)
	}
}

func TestMeasureSkipsRampUp(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		flusher := w.(http.Flusher)
		// A slow start, then fast: the slow part must not lower the speed.
		for i := 0; i < 4; i++ {
			_, _ = w.Write([]byte(strings.Repeat("s", 32*1024)))
			flusher.Flush()
			time.Sleep(60 * time.Millisecond)
		}
		_, _ = w.Write([]byte(strings.Repeat("f", 128*1024)))
	}))
	defer server.Close()

	whole := measure(plainDial, ProbeRequest{URL: server.URL, MaxBytes: 256 * 1024})
	skipped := measure(plainDial, ProbeRequest{
		URL: server.URL, MaxBytes: 256 * 1024, SkipBytes: 128 * 1024,
	})
	if !skipped.Complete || skipped.Kbps <= whole.Kbps {
		t.Fatalf("whole %+v skipped %+v", whole, skipped)
	}
}
