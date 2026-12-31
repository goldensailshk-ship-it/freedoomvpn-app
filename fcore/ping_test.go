package fcore

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
)

// countingDialer counts new connections.
func countingDialer(count *int32) dialFunc {
	var d net.Dialer
	return func(ctx context.Context, network, address string) (net.Conn, error) {
		atomic.AddInt32(count, 1)
		return d.DialContext(ctx, network, address)
	}
}

func TestPingFreedoomReusesOneConnection(t *testing.T) {
	var methods []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		methods = append(methods, r.Method)
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	var dials int32
	delays := pingOne(countingDialer(&dials), PingRequest{URL: server.URL, Mode: PingFreedoom, Samples: 3})
	if len(delays) != 3 {
		t.Fatalf("delays %v", delays)
	}
	for _, d := range delays {
		if d < 0 {
			t.Fatalf("sample failed: %v", delays)
		}
	}
	// Warm-up + 3 samples over one connection.
	if dials != 1 || len(methods) != 4 {
		t.Fatalf("dials %d, requests %d", dials, len(methods))
	}
}

func TestPingGetAndHeadOpenNewConnections(t *testing.T) {
	var methods []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		methods = append(methods, r.Method)
		w.WriteHeader(http.StatusOK)
	}))
	defer server.Close()
	var dials int32
	pingOne(countingDialer(&dials), PingRequest{URL: server.URL, Mode: PingHead, Samples: 2})
	if dials != 2 || len(methods) != 2 || methods[0] != http.MethodHead {
		t.Fatalf("dials %d, methods %v", dials, methods)
	}
	dials = 0
	methods = nil
	pingOne(countingDialer(&dials), PingRequest{URL: server.URL, Mode: PingGet, Samples: 2})
	if dials != 2 || methods[0] != http.MethodGet {
		t.Fatalf("dials %d, methods %v", dials, methods)
	}
}

func TestPingFailsWhenTheNodeDoesNotAnswer(t *testing.T) {
	refuse := func(ctx context.Context, network, address string) (net.Conn, error) {
		return nil, &net.OpError{Op: "dial", Err: context.DeadlineExceeded}
	}
	delays := pingOne(refuse, PingRequest{URL: "http://example.invalid/", Mode: PingFreedoom, Samples: 2})
	if delays[0] != -1 || delays[1] != -1 {
		t.Fatalf("delays %v", delays)
	}
}

func TestPingItemsRunsEveryItemInOrder(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer server.Close()
	var dials int32
	items := []PingItem{{Tag: "a"}, {Tag: "bad"}, {Tag: "c"}, {Tag: "d"}, {Tag: "e"}, {Tag: "f"}}
	result := pingItems(
		PingRequest{URL: server.URL, Items: items, Samples: 1},
		func(item PingItem) (dialFunc, func(), error) {
			if item.Tag == "bad" {
				return nil, nil, errors.New("no core")
			}
			return countingDialer(&dials), func() {}, nil
		},
	)
	if len(result.Delays) != 6 || result.Delays[1][0] != -1 || result.Errors[1] == "" {
		t.Fatalf("result %+v", result)
	}
	if result.Delays[0][0] < 0 || result.Delays[5][0] < 0 {
		t.Fatalf("result %+v", result)
	}
}

func TestInvokeProbePingNeedsPayload(t *testing.T) {
	out := Invoke(`{"method":"probePing","payload":{}}`)
	if out == "" || !strings.Contains(out, `"success":false`) {
		t.Fatalf("out %s", out)
	}
}
