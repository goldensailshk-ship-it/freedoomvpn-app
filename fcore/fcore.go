// Package fcore is FreedoomVPN's own Go code. It is bound into the same
// library as XTLS/libXray (one gomobile bind / go build), because libXray
// allows a single Go runtime per process.
//
// Invoke takes {"method": "...", "payload": {...}} and returns
// {"success": bool, "data": ..., "error": "..."} like libXray.Invoke.
package fcore

import (
	"encoding/json"
	"errors"
	"fmt"
)

const (
	// MethodProbeDownload measures real throughput through one outbound.
	MethodProbeDownload = "probeDownload"
	// MethodVersion reports the fcore API version.
	MethodVersion = "version"
	// MethodBalancerInfo reads the auto-select balancer of the VPN.
	MethodBalancerInfo = "balancerInfo"
	// MethodOverrideBalancer switches the balancer without a restart.
	MethodOverrideBalancer = "overrideBalancer"
	// MethodProbePing pings nodes by a chosen mode (ping.go).
	MethodProbePing = "probePing"

	// APIVersion changes when a method or its payload changes.
	APIVersion = 3

	maxRequestBytes = 4 * 1024 * 1024
)

type request struct {
	Method  string          `json:"method"`
	Payload json.RawMessage `json:"payload"`
}

type response struct {
	Success bool   `json:"success"`
	Data    any    `json:"data,omitempty"`
	Err     string `json:"error,omitempty"`
}

// Invoke runs one fcore method.
func Invoke(requestJSON string) string {
	if len(requestJSON) > maxRequestBytes {
		return encode(nil, errors.New("request too large"))
	}
	var req request
	if err := json.Unmarshal([]byte(requestJSON), &req); err != nil {
		return encode(nil, err)
	}
	switch req.Method {
	case MethodVersion:
		return encode(map[string]int{"api": APIVersion}, nil)
	case MethodProbeDownload:
		var payload ProbeRequest
		if err := json.Unmarshal(req.Payload, &payload); err != nil {
			return encode(nil, err)
		}
		result, err := ProbeDownload(payload)
		return encode(result, err)
	case MethodProbePing:
		var payload PingRequest
		if err := json.Unmarshal(req.Payload, &payload); err != nil {
			return encode(nil, err)
		}
		result, err := ProbePing(payload)
		return encode(result, err)
	case MethodBalancerInfo, MethodOverrideBalancer:
		var payload BalancerRequest
		if err := json.Unmarshal(req.Payload, &payload); err != nil {
			return encode(nil, err)
		}
		if req.Method == MethodBalancerInfo {
			info, err := GetBalancerInfo(payload)
			return encode(info, err)
		}
		return encode(map[string]string{"target": payload.Target}, OverrideBalancer(payload))
	default:
		return encode(nil, fmt.Errorf("unknown method %q", req.Method))
	}
}

func encode(data any, err error) string {
	res := response{Success: err == nil, Data: data}
	if err != nil {
		res.Err = err.Error()
	}
	out, marshalErr := json.Marshal(res)
	if marshalErr != nil {
		out, _ = json.Marshal(response{Err: marshalErr.Error()})
	}
	return string(out)
}
