// Package grpcparse contains small shared parsers for gRPC semantic metadata.
package grpcparse

import "bytes"

const StatusUnknown int32 = -1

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
