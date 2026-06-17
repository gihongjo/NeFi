// Package grpcparse contains small shared parsers for gRPC semantic metadata.
package grpcparse

import (
	"bytes"
	"strings"
)

const StatusUnknown int32 = -1
const MaxPathLength = 256

// ParseHeader parses the "name\0value\0..." payload emitted by Go gRPC
// semantic uprobes.
func ParseHeader(payload []byte) (name, value string) {
	sep := bytes.IndexByte(payload, 0)
	if sep < 0 {
		return string(payload), ""
	}
	val := payload[sep+1:]
	if end := bytes.IndexByte(val, 0); end >= 0 {
		val = val[:end]
	}
	return string(payload[:sep]), string(val)
}

// ParseStatus converts a grpc-status string into a valid gRPC status code.
func ParseStatus(s string) int32 {
	var status int32
	if s == "" {
		return StatusUnknown
	}
	for _, c := range s {
		if c < '0' || c > '9' {
			return StatusUnknown
		}
		status = status*10 + int32(c-'0')
	}
	if status > 17 {
		return StatusUnknown
	}
	return status
}

// SanitizePath returns a path-only gRPC method label. Query strings and
// overlong values are removed before metadata leaves the agent.
func SanitizePath(path string) string {
	if path == "" || path[0] != '/' {
		return ""
	}
	if idx := strings.IndexByte(path, '?'); idx >= 0 {
		path = path[:idx]
		if path == "" {
			return ""
		}
	}
	if len(path) > MaxPathLength {
		return path[:MaxPathLength] + "..."
	}
	return path
}
