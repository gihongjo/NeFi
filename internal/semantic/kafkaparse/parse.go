// Package kafkaparse extracts metadata-only Kafka protocol summaries.
package kafkaparse

import (
	"encoding/binary"
	"fmt"
	"strconv"
)

const (
	kafkaFrameHeaderLen = 4
	kafkaRequestMinLen  = 8
	kafkaResponseMinLen = 4
	maxKafkaTopicLen    = 96
)

const (
	APIProduce  int16 = 0
	APIFetch    int16 = 1
	APIMetadata int16 = 3
)

type Request struct {
	APIKey        int16
	APIVersion    int16
	CorrelationID int32
	Operation     string
	Resource      string
	Topic         string
	Truncated     bool
}

type Response struct {
	CorrelationID int32
	Status        string
	StatusCode    int32
	Error         bool
	Truncated     bool
}

// ParseRequest returns metadata for a Kafka request frame. It does not expose
// record keys, values, headers, or payload bytes.
func ParseRequest(payload []byte) *Request {
	frame, truncated, ok := frameBody(payload)
	if !ok || len(frame) < kafkaRequestMinLen {
		return nil
	}
	apiKey := int16(binary.BigEndian.Uint16(frame[0:2]))
	apiVersion := int16(binary.BigEndian.Uint16(frame[2:4]))
	correlationID := int32(binary.BigEndian.Uint32(frame[4:8]))
	if apiKey < 0 || apiKey > 62 || apiVersion < 0 || apiVersion > 32 || correlationID < 0 {
		return nil
	}

	operation := APIName(apiKey)
	off := kafkaRequestMinLen
	var okHeader bool
	_, off, okHeader, truncated = readNullableString(frame, off, truncated)
	if !okHeader {
		return nil
	}

	topic, topicTruncated := firstRequestTopic(apiKey, apiVersion, frame, off)
	truncated = truncated || topicTruncated
	return &Request{
		APIKey:        apiKey,
		APIVersion:    apiVersion,
		CorrelationID: correlationID,
		Operation:     operation,
		Resource:      kafkaResource(operation, topic),
		Topic:         topic,
		Truncated:     truncated,
	}
}

// ParseResponseCorrelationID extracts the Kafka response correlation id without
// interpreting protocol-specific response bodies.
func ParseResponseCorrelationID(payload []byte) (int32, bool) {
	frame, _, ok := frameBody(payload)
	if !ok || len(frame) < kafkaResponseMinLen {
		return 0, false
	}
	correlationID := int32(binary.BigEndian.Uint32(frame[0:4]))
	if correlationID < 0 {
		return 0, false
	}
	return correlationID, true
}

// ParseResponse returns metadata for a Kafka response frame. The request API key
// is needed because Kafka response bodies are API-specific.
func ParseResponse(payload []byte, apiKey int16) *Response {
	frame, truncated, ok := frameBody(payload)
	if !ok || len(frame) < kafkaResponseMinLen {
		return nil
	}
	correlationID := int32(binary.BigEndian.Uint32(frame[0:4]))
	if correlationID < 0 {
		return nil
	}
	statusCode, found, errorTruncated := responseErrorCode(apiKey, frame[4:])
	truncated = truncated || errorTruncated
	status := "OK"
	isError := false
	if found && statusCode != 0 {
		status = "ERROR_" + strconv.Itoa(int(statusCode))
		isError = true
	}
	return &Response{
		CorrelationID: correlationID,
		Status:        status,
		StatusCode:    int32(statusCode),
		Error:         isError,
		Truncated:     truncated,
	}
}

func frameBody(payload []byte) ([]byte, bool, bool) {
	if len(payload) < kafkaFrameHeaderLen {
		return nil, false, false
	}
	declared := int(int32(binary.BigEndian.Uint32(payload[:4])))
	if declared <= 0 {
		return nil, false, false
	}
	end := kafkaFrameHeaderLen + declared
	truncated := false
	if end > len(payload) {
		end = len(payload)
		truncated = true
	}
	if end <= kafkaFrameHeaderLen {
		return nil, truncated, false
	}
	return payload[kafkaFrameHeaderLen:end], truncated, true
}

func firstRequestTopic(apiKey int16, apiVersion int16, frame []byte, off int) (string, bool) {
	switch apiKey {
	case APIProduce:
		return firstProduceTopic(apiVersion, frame, off)
	case APIFetch:
		return firstFetchTopic(apiVersion, frame, off)
	case APIMetadata:
		return firstTopicFromArray(frame, off)
	default:
		return "", false
	}
}

func firstProduceTopic(apiVersion int16, frame []byte, off int) (string, bool) {
	truncated := false
	if apiVersion >= 3 {
		_, next, ok, t := readNullableString(frame, off, false)
		truncated = truncated || t
		if !ok {
			return "", truncated
		}
		off = next
	}
	if off+6 > len(frame) {
		return "", true
	}
	off += 6 // required_acks INT16 + timeout_ms INT32
	topic, t := firstTopicFromArray(frame, off)
	return topic, truncated || t
}

func firstFetchTopic(apiVersion int16, frame []byte, off int) (string, bool) {
	if off+12 > len(frame) {
		return "", true
	}
	off += 12 // replica_id INT32 + max_wait_ms INT32 + min_bytes INT32
	if apiVersion >= 3 {
		if off+4 > len(frame) {
			return "", true
		}
		off += 4 // max_bytes INT32
	}
	if apiVersion >= 4 {
		if off+1 > len(frame) {
			return "", true
		}
		off++ // isolation_level INT8
	}
	topic, truncated := firstTopicFromArray(frame, off)
	return topic, truncated
}

func firstTopicFromArray(frame []byte, off int) (string, bool) {
	count, next, ok := readInt32(frame, off)
	if !ok {
		return "", true
	}
	if count <= 0 {
		return "", false
	}
	topic, _, ok, truncated := readString(frame, next, false)
	if !ok {
		return "", truncated
	}
	return topic, truncated
}

func responseErrorCode(apiKey int16, body []byte) (int16, bool, bool) {
	switch apiKey {
	case APIProduce:
		return firstTopicPartitionError(body)
	default:
		return 0, false, false
	}
}

func firstTopicPartitionError(body []byte) (int16, bool, bool) {
	topicCount, off, ok := readInt32(body, 0)
	if !ok {
		return 0, false, true
	}
	if topicCount <= 0 {
		return 0, false, false
	}
	_, off, ok, truncated := readString(body, off, false)
	if !ok {
		return 0, false, truncated
	}
	partitionCount, off, ok := readInt32(body, off)
	if !ok {
		return 0, false, true
	}
	if partitionCount <= 0 {
		return 0, false, false
	}
	if off+6 > len(body) {
		return 0, false, true
	}
	off += 4 // partition INT32
	return int16(binary.BigEndian.Uint16(body[off : off+2])), true, false
}

func readInt32(buf []byte, off int) (int32, int, bool) {
	if off+4 > len(buf) {
		return 0, off, false
	}
	return int32(binary.BigEndian.Uint32(buf[off : off+4])), off + 4, true
}

func readNullableString(buf []byte, off int, truncated bool) (string, int, bool, bool) {
	if off+2 > len(buf) {
		return "", off, false, true
	}
	n := int(int16(binary.BigEndian.Uint16(buf[off : off+2])))
	off += 2
	if n < 0 {
		return "", off, true, truncated
	}
	if off+n > len(buf) {
		n = len(buf) - off
		truncated = true
	}
	value, capped := sanitizeKafkaTopic(buf[off : off+n])
	return value, off + n, true, truncated || capped
}

func readString(buf []byte, off int, truncated bool) (string, int, bool, bool) {
	if off+2 > len(buf) {
		return "", off, false, true
	}
	n := int(int16(binary.BigEndian.Uint16(buf[off : off+2])))
	off += 2
	if n < 0 {
		return "", off, false, truncated
	}
	if off+n > len(buf) {
		n = len(buf) - off
		truncated = true
	}
	value, capped := sanitizeKafkaTopic(buf[off : off+n])
	return value, off + n, true, truncated || capped
}

func kafkaResource(operation string, topic string) string {
	if topic != "" {
		return "topic:" + topic
	}
	if operation == "" {
		return "api:unknown"
	}
	return "api:" + operation
}

func sanitizeKafkaTopic(raw []byte) (string, bool) {
	truncated := false
	if len(raw) > maxKafkaTopicLen {
		raw = raw[:maxKafkaTopicLen]
		truncated = true
	}
	out := make([]byte, 0, len(raw)+4)
	for _, c := range raw {
		switch {
		case c >= 'a' && c <= 'z':
			out = append(out, c)
		case c >= 'A' && c <= 'Z':
			out = append(out, c)
		case c >= '0' && c <= '9':
			out = append(out, c)
		case c == '.' || c == '_' || c == '-':
			out = append(out, c)
		default:
			out = append(out, '_')
		}
	}
	if truncated {
		out = append(out, "..."...)
	}
	return string(out), truncated
}

func APIName(apiKey int16) string {
	switch apiKey {
	case 0:
		return "PRODUCE"
	case 1:
		return "FETCH"
	case 2:
		return "LIST_OFFSETS"
	case 3:
		return "METADATA"
	case 8:
		return "OFFSET_COMMIT"
	case 9:
		return "OFFSET_FETCH"
	case 10:
		return "FIND_COORDINATOR"
	case 11:
		return "JOIN_GROUP"
	case 12:
		return "HEARTBEAT"
	case 13:
		return "LEAVE_GROUP"
	case 14:
		return "SYNC_GROUP"
	case 18:
		return "API_VERSIONS"
	case 36:
		return "SASL_AUTHENTICATE"
	default:
		return fmt.Sprintf("API_%d", apiKey)
	}
}
