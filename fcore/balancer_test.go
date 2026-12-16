package fcore

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/xtls/xray-core/core"
)

// A real Xray instance with the App's API section: read and override the
// balancer over the private socket.
func TestBalancerOverUnixSocket(t *testing.T) {
	dir, err := os.MkdirTemp("/tmp", "fv")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(dir)
	socket := filepath.Join(dir, "api.sock")
	config := `{
		"api": {"tag": "fv-api", "listen": "` + socket + `", "services": ["RoutingService"]},
		"outbounds": [
			{"tag": "fv-n0-0", "protocol": "freedom"},
			{"tag": "fv-n1-0", "protocol": "freedom"}
		],
		"routing": {
			"rules": [{"type": "field", "network": "tcp,udp", "balancerTag": "fv-auto"}],
			"balancers": [{"tag": "fv-auto", "selector": ["fv-n0-0", "fv-n1-0"]}]
		}
	}`
	loaded, err := core.LoadConfig("json", strings.NewReader(config))
	if err != nil {
		t.Fatal(err)
	}
	server, err := core.New(loaded)
	if err != nil {
		t.Fatal(err)
	}
	if err := server.Start(); err != nil {
		t.Fatal(err)
	}
	defer server.Close()

	req := BalancerRequest{Socket: socket, Tag: "fv-auto", Target: "fv-n1-0"}
	if err := OverrideBalancer(req); err != nil {
		t.Fatal(err)
	}
	info, err := GetBalancerInfo(req)
	if err != nil {
		t.Fatal(err)
	}
	if info.Override != "fv-n1-0" {
		t.Fatalf("override not applied: %+v", info)
	}

	var res response
	raw := Invoke(`{"method":"overrideBalancer","payload":{"socket":"` + socket + `","tag":"fv-auto","target":""}}`)
	if err := json.Unmarshal([]byte(raw), &res); err != nil || !res.Success {
		t.Fatalf("clear override: %s", raw)
	}
	info, err = GetBalancerInfo(req)
	if err != nil || info.Override != "" {
		t.Fatalf("override not cleared: %+v %v", info, err)
	}
}

func TestBalancerRejectsBadRequests(t *testing.T) {
	if _, err := GetBalancerInfo(BalancerRequest{Socket: "relative.sock", Tag: "x"}); err == nil {
		t.Fatal("relative socket accepted")
	}
	if err := OverrideBalancer(BalancerRequest{Socket: "/tmp/none.sock"}); err == nil {
		t.Fatal("missing tag accepted")
	}
	if err := OverrideBalancer(BalancerRequest{Socket: "/tmp/fv-missing.sock", Tag: "fv-auto", TimeoutMs: 300}); err == nil {
		t.Fatal("missing socket accepted")
	}
}
