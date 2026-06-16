// Package grpcparse contains small shared parsers for gRPC semantic metadata.
package grpcparse

const StatusUnknown int32 = -1

// ParseHeader parses the "name\0value\0..." payload emitted by Go gRPC
// semantic uprobes.
func ParseHeader(payload []byte) (name, value string) {
	for i, b := range payload {
		if b == 0 {
			val := payload[i+1:]
			for len(val) > 0 && val[len(val)-1] == 0 {
				val = val[:len(val)-1]
			}
			return string(payload[:i]), string(val)
		}
	}
	return string(payload), ""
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
