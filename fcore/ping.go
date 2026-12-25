package fcore

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"time"

	xrayNet "github.com/xtls/xray-core/common/net"
	"github.com/xtls/xray-core/common/session"
	"github.com/xtls/xray-core/core"
)

// Ping modes (owner, trial run 21.12.2026).
const (
	// PingFreedoom: a first request through the node opens the connection
	// and proves the node works; the samples are later requests over that
	// same connection — the delay telephone → node → site → back, without
	// the handshakes (like «INCY Ping»).
	PingFreedoom = "freedoom"
	// PingGet: every sample a new connection through the node, GET.
	PingGet = "get"
	// PingHead: every sample a new connection through the node, HEAD.
	PingHead = "head"
)

const (
	defaultPingSamples     = 3
	defaultPingTimeout     = 4 * time.Second
	defaultPingConcurrency = 5
	maxPingSamples         = 10
)

// PingItem is one node: XrayJSON (outbounds only) and its outbound Tag.
type PingItem struct {
	XrayJSON string `json:"xrayJson"`
	Tag      string `json:"tag"`
}

// PingRequest measures Items, at most 5 at a time.
type PingRequest struct {
	Items []PingItem `json:"items"`
	URL   string     `json:"url"`
	Mode  string     `json:"mode"`
	// Samples per node; 0 = 3.
	Samples int `json:"samples"`
	// TimeoutMs per request; 0 = 4 s.
	TimeoutMs int64 `json:"timeoutMs"`
}

// PingResult: per item (same order), the delay of each sample in ms;
// -1 = no answer. Error per item when its core did not start.
type PingResult struct {
	Delays [][]int64 `json:"delays"`
	Errors []string  `json:"errors"`
}

// ProbePing starts a private Xray instance per item (never the running VPN)
// and pings the items in parallel, at most 5 at a time.
func ProbePing(req PingRequest) (PingResult, error) {
	if len(req.Items) == 0 || req.URL == "" {
		return PingResult{}, errors.New("items and url are required")
	}
	return pingItems(req, startDialer), nil
}

// startDialer starts the core of one item; close stops it.
func startDialer(item PingItem) (dial dialFunc, close func(), err error) {
	if item.XrayJSON == "" || item.Tag == "" {
		return nil, nil, errors.New("xrayJson and tag are required")
	}
	config, err := core.LoadConfig("json", strings.NewReader(item.XrayJSON))
	if err != nil {
		return nil, nil, fmt.Errorf("load config: %w", err)
	}
	server, err := core.New(config)
	if err != nil {
		return nil, nil, fmt.Errorf("create instance: %w", err)
	}
	if err := server.Start(); err != nil {
		_ = server.Close()
		return nil, nil, fmt.Errorf("start instance: %w", err)
	}
	dial = func(ctx context.Context, network, address string) (net.Conn, error) {
		if network != "tcp" && network != "tcp4" && network != "tcp6" {
			return nil, fmt.Errorf("unsupported network %q", network)
		}
		destination, err := xrayNet.ParseDestination("tcp:" + address)
		if err != nil {
			return nil, err
		}
		ctx = session.SetForcedOutboundTagToContext(ctx, item.Tag)
		return core.Dial(ctx, server, destination)
	}
	return dial, func() { _ = server.Close() }, nil
}

type dialerFactory func(item PingItem) (dialFunc, func(), error)

func pingItems(req PingRequest, start dialerFactory) PingResult {
	result := PingResult{
		Delays: make([][]int64, len(req.Items)),
		Errors: make([]string, len(req.Items)),
	}
	var wg sync.WaitGroup
	slots := make(chan struct{}, defaultPingConcurrency)
	for i, item := range req.Items {
		wg.Add(1)
		slots <- struct{}{}
		go func(i int, item PingItem) {
			defer wg.Done()
			defer func() { <-slots }()
			dial, stop, err := start(item)
			if err != nil {
				result.Errors[i] = err.Error()
				result.Delays[i] = failed(req.Samples)
				return
			}
			defer stop()
			result.Delays[i] = pingOne(dial, req)
		}(i, item)
	}
	wg.Wait()
	return result
}

func failed(samples int) []int64 {
	if samples <= 0 {
		samples = defaultPingSamples
	}
	if samples > maxPingSamples {
		samples = maxPingSamples
	}
	delays := make([]int64, samples)
	for i := range delays {
		delays[i] = -1
	}
	return delays
}

// pingOne is the transport-independent part, tested with a plain dialer.
func pingOne(dial dialFunc, req PingRequest) []int64 {
	samples := req.Samples
	if samples <= 0 {
		samples = defaultPingSamples
	}
	if samples > maxPingSamples {
		samples = maxPingSamples
	}
	timeout := time.Duration(req.TimeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = defaultPingTimeout
	}
	mode := req.Mode
	method := http.MethodGet
	if mode == PingHead {
		method = http.MethodHead
	}
	reuse := mode == PingFreedoom || mode == ""
	transport := &http.Transport{
		DialContext:         dial,
		DisableKeepAlives:   !reuse,
		MaxIdleConnsPerHost: 1,
		IdleConnTimeout:     30 * time.Second,
	}
	defer transport.CloseIdleConnections()

	delays := failed(samples)
	if reuse {
		// The first request: opens the connection, proves the node works;
		// not counted.
		if _, err := pingRequest(transport, method, req.URL, timeout*2); err != nil {
			return delays
		}
	}
	for i := 0; i < samples; i++ {
		elapsed, err := pingRequest(transport, method, req.URL, timeout)
		if err == nil {
			delays[i] = elapsed.Milliseconds()
		}
	}
	return delays
}

// pingRequest: one request; the time until the whole (small) answer is read,
// so the connection can be reused.
func pingRequest(transport *http.Transport, method, url string, timeout time.Duration) (time.Duration, error) {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	httpReq, err := http.NewRequestWithContext(ctx, method, url, nil)
	if err != nil {
		return 0, err
	}
	httpReq.Header.Set("Cache-Control", "no-cache")
	start := time.Now()
	resp, err := transport.RoundTrip(httpReq)
	if err != nil {
		return 0, err
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 64*1024))
	resp.Body.Close()
	elapsed := time.Since(start)
	if resp.StatusCode >= 400 {
		return 0, fmt.Errorf("status %d", resp.StatusCode)
	}
	return elapsed, nil
}
