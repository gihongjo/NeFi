// Package amqpparse extracts metadata-only AMQP 0-9-1 method summaries.
package amqpparse

import (
	"encoding/binary"
	"strconv"
)

const (
	frameMethod              = 1
	frameHeaderLen           = 7
	frameEndLen              = 1
	classConnection          = 10
	classChannel             = 20
	classBasic               = 60
	methodConnectionClose    = 50
	methodChannelClose       = 40
	methodPublish            = 40
	methodReturn             = 50
	methodDeliver            = 60
	maxAMQPFieldLen          = 96
	resourceUnknown          = "(unknown)"
	statusObserved           = "OBSERVED"
	operationPublish         = "PUBLISH"
	operationReturn          = "RETURN"
	operationDeliver         = "DELIVER"
	operationChannelClose    = "CHANNEL_CLOSE"
	operationConnectionClose = "CONNECTION_CLOSE"
)

type Message struct {
	Operation   string
	Resource    string
	Exchange    string
	RoutingKey  string
	CloseClass  uint16
	CloseMethod uint16
	Channel     uint16
	Status      string
	StatusCode  int32
	Error       bool
	Truncated   bool
}

// Parse returns metadata for AMQP Basic.Publish and Basic.Deliver method
// frames. It never reads AMQP content body frames or message payloads.
func Parse(payload []byte) *Message {
	if len(payload) < frameHeaderLen+4 {
		return nil
	}
	if payload[0] != frameMethod {
		return nil
	}
	channel := binary.BigEndian.Uint16(payload[1:3])
	size := int(binary.BigEndian.Uint32(payload[3:7]))
	end := frameHeaderLen + size
	truncated := false
	if end+frameEndLen > len(payload) {
		end = len(payload)
		truncated = true
	}
	if end < frameHeaderLen+4 {
		return nil
	}
	if !truncated && payload[end] != 0xce {
		return nil
	}
	body := payload[frameHeaderLen:end]
	classID := binary.BigEndian.Uint16(body[0:2])
	methodID := binary.BigEndian.Uint16(body[2:4])
	args := body[4:]
	switch {
	case classID == classBasic && methodID == methodPublish:
		return parsePublish(channel, args, truncated)
	case classID == classBasic && methodID == methodReturn:
		return parseReturn(channel, args, truncated)
	case classID == classBasic && methodID == methodDeliver:
		return parseDeliver(channel, args, truncated)
	case classID == classChannel && methodID == methodChannelClose:
		return parseClose(operationChannelClose, "channel:close", channel, args, truncated)
	case classID == classConnection && methodID == methodConnectionClose:
		return parseClose(operationConnectionClose, "connection:close", channel, args, truncated)
	default:
		return nil
	}
}

func parsePublish(channel uint16, args []byte, truncated bool) *Message {
	if len(args) < 2 {
		return nil
	}
	off := 2 // reserved-1 SHORT
	exchange, next, ok, t := readShortString(args, off, truncated)
	if !ok {
		return nil
	}
	off = next
	routingKey, _, ok, t := readShortString(args, off, t)
	if !ok {
		return nil
	}
	return newMessage(operationPublish, channel, exchange, routingKey, t)
}

func parseReturn(channel uint16, args []byte, truncated bool) *Message {
	if len(args) < 2 {
		return nil
	}
	replyCode := binary.BigEndian.Uint16(args[0:2])
	_, off, ok, t := readShortString(args, 2, truncated) // reply-text
	if !ok {
		return nil
	}
	exchange, next, ok, t := readShortString(args, off, t)
	if !ok {
		return nil
	}
	off = next
	routingKey, _, ok, t := readShortString(args, off, t)
	if !ok {
		return nil
	}
	msg := newMessage(operationReturn, channel, exchange, routingKey, t)
	msg.Status = "RETURN_" + strconv.Itoa(int(replyCode))
	msg.StatusCode = int32(replyCode)
	msg.Error = true
	return msg
}

func parseClose(operation string, resource string, channel uint16, args []byte, truncated bool) *Message {
	if len(args) < 2 {
		return nil
	}
	replyCode := binary.BigEndian.Uint16(args[0:2])
	_, off, ok, t := readShortString(args, 2, truncated) // reply-text
	if !ok {
		return nil
	}
	if off+4 > len(args) {
		return nil
	}
	classID := binary.BigEndian.Uint16(args[off : off+2])
	methodID := binary.BigEndian.Uint16(args[off+2 : off+4])
	return &Message{
		Operation:   operation,
		Resource:    resource,
		CloseClass:  classID,
		CloseMethod: methodID,
		Channel:     channel,
		Status:      "ERROR_" + strconv.Itoa(int(replyCode)),
		StatusCode:  int32(replyCode),
		Error:       true,
		Truncated:   t,
	}
}

func parseDeliver(channel uint16, args []byte, truncated bool) *Message {
	_, off, ok, t := readShortString(args, 0, truncated) // consumer-tag
	if !ok {
		return nil
	}
	if off+9 > len(args) {
		return nil
	}
	off += 9 // delivery-tag LONGLONG + redelivered BIT field
	exchange, next, ok, t := readShortString(args, off, t)
	if !ok {
		return nil
	}
	off = next
	routingKey, _, ok, t := readShortString(args, off, t)
	if !ok {
		return nil
	}
	return newMessage(operationDeliver, channel, exchange, routingKey, t)
}

func newMessage(operation string, channel uint16, exchange string, routingKey string, truncated bool) *Message {
	resource := resourceUnknown
	if routingKey != "" {
		resource = "routing:" + routingKey
	} else if exchange != "" {
		resource = "exchange:" + exchange
	}
	return &Message{
		Operation:  operation,
		Resource:   resource,
		Exchange:   exchange,
		RoutingKey: routingKey,
		Channel:    channel,
		Status:     statusObserved,
		StatusCode: 0,
		Truncated:  truncated,
	}
}

func Attributes(msg *Message) map[string]string {
	if msg == nil {
		return nil
	}
	attrs := make(map[string]string, 7)
	if msg.Operation != "" {
		attrs["method"] = msg.Operation
	}
	if msg.Exchange != "" {
		attrs["exchange"] = msg.Exchange
	}
	if msg.RoutingKey != "" {
		attrs["routing_key"] = msg.RoutingKey
	}
	if msg.CloseClass > 0 {
		attrs["close_class_id"] = strconv.Itoa(int(msg.CloseClass))
	}
	if msg.CloseMethod > 0 {
		attrs["close_method_id"] = strconv.Itoa(int(msg.CloseMethod))
	}
	if msg.Channel > 0 {
		attrs["channel"] = strconv.Itoa(int(msg.Channel))
	}
	if msg.Status != "" && msg.Status != statusObserved {
		attrs["status"] = msg.Status
	}
	if msg.StatusCode != 0 {
		attrs["status_code"] = strconv.Itoa(int(msg.StatusCode))
	}
	if msg.Truncated {
		attrs["truncated"] = "true"
	}
	if len(attrs) == 0 {
		return nil
	}
	return attrs
}

func readShortString(buf []byte, off int, truncated bool) (string, int, bool, bool) {
	if off >= len(buf) {
		return "", off, false, true
	}
	n := int(buf[off])
	off++
	if off+n > len(buf) {
		n = len(buf) - off
		truncated = true
	}
	value, capped := sanitizeAMQPField(buf[off : off+n])
	return value, off + n, true, truncated || capped
}

func sanitizeAMQPField(raw []byte) (string, bool) {
	truncated := false
	if len(raw) > maxAMQPFieldLen {
		raw = raw[:maxAMQPFieldLen]
		truncated = true
	}
	out := make([]byte, 0, len(raw)+3)
	for _, c := range raw {
		switch {
		case c >= 'a' && c <= 'z':
			out = append(out, c)
		case c >= 'A' && c <= 'Z':
			out = append(out, c)
		case c >= '0' && c <= '9':
			out = append(out, c)
		case c == '.' || c == '_' || c == '-' || c == ':':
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
