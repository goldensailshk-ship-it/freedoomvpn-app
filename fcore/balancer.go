package fcore

import (
	"context"
	"errors"
	"strings"
	"time"

	routercmd "github.com/xtls/xray-core/app/router/command"
	"google.golang.org/grpc"
	"google.golang.org/grpc/credentials/insecure"
)

// BalancerRequest addresses the Xray API of the running VPN instance. The
// App adds `"api": {"listen": <socket>, "services": ["RoutingService"]}` to
// its profiles; the socket lies in the App's private files directory, so
// only the App (VPN process and main process, same user) can reach it.
type BalancerRequest struct {
	Socket string `json:"socket"`
	Tag    string `json:"tag"`
	// Target outbound tag for overrideBalancer; empty clears the override.
	Target    string `json:"target"`
	TimeoutMs int64  `json:"timeoutMs"`
}

// BalancerInfo: the forced target (if any) and the strategy's choice.
type BalancerInfo struct {
	Override  string   `json:"override"`
	Principle []string `json:"principle"`
}

func routingClient(req BalancerRequest) (routercmd.RoutingServiceClient, func(), context.Context, error) {
	if !strings.HasPrefix(req.Socket, "/") || req.Tag == "" {
		return nil, nil, nil, errors.New("socket (absolute path) and tag are required")
	}
	timeout := time.Duration(req.TimeoutMs) * time.Millisecond
	if timeout <= 0 {
		timeout = 3 * time.Second
	}
	conn, err := grpc.NewClient(
		"unix://"+req.Socket,
		grpc.WithTransportCredentials(insecure.NewCredentials()),
	)
	if err != nil {
		return nil, nil, nil, err
	}
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	closeAll := func() {
		cancel()
		_ = conn.Close()
	}
	return routercmd.NewRoutingServiceClient(conn), closeAll, ctx, nil
}

// GetBalancerInfo reads the balancer state of the running instance.
func GetBalancerInfo(req BalancerRequest) (BalancerInfo, error) {
	client, closeAll, ctx, err := routingClient(req)
	if err != nil {
		return BalancerInfo{}, err
	}
	defer closeAll()
	res, err := client.GetBalancerInfo(ctx, &routercmd.GetBalancerInfoRequest{Tag: req.Tag})
	if err != nil {
		return BalancerInfo{}, err
	}
	info := BalancerInfo{Principle: []string{}}
	if balancer := res.GetBalancer(); balancer != nil {
		info.Override = balancer.GetOverride().GetTarget()
		info.Principle = append(info.Principle, balancer.GetPrincipleTarget().GetTag()...)
	}
	return info, nil
}

// OverrideBalancer moves new connections to Target without a restart;
// existing connections finish on the old node.
func OverrideBalancer(req BalancerRequest) error {
	client, closeAll, ctx, err := routingClient(req)
	if err != nil {
		return err
	}
	defer closeAll()
	_, err = client.OverrideBalancerTarget(ctx, &routercmd.OverrideBalancerTargetRequest{
		BalancerTag: req.Tag,
		Target:      req.Target,
	})
	return err
}
