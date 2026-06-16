// Package mongoparse extracts metadata-only MongoDB wire protocol summaries.
package mongoparse

import (
	"encoding/binary"
)

const (
	mongoHeaderLen     = 16
	opQuery            = 2004
	opMsg              = 2013
	opCompressed       = 2012
	opMsgSectionBody   = 0
	maxMongoNameLen    = 96
	statusObserved     = "OBSERVED"
	resourceUnknown    = "(unknown)"
	bsonTypeDouble     = 0x01
	bsonTypeString     = 0x02
	bsonTypeDocument   = 0x03
	bsonTypeArray      = 0x04
	bsonTypeBinary     = 0x05
	bsonTypeObjectID   = 0x07
	bsonTypeBool       = 0x08
	bsonTypeDateTime   = 0x09
	bsonTypeNull       = 0x0a
	bsonTypeInt32      = 0x10
	bsonTypeTimestamp  = 0x11
	bsonTypeInt64      = 0x12
	bsonTypeDecimal128 = 0x13
)

type Message struct {
	Operation  string
	Resource   string
	Command    string
	Database   string
	Collection string
	Status     string
	Truncated  bool
}

// Parse returns command-level MongoDB metadata. It never exposes BSON documents,
// filters, update bodies, keys, or values.
func Parse(payload []byte) *Message {
	if len(payload) < mongoHeaderLen {
		return nil
	}
	messageLen := int(int32(binary.LittleEndian.Uint32(payload[0:4])))
	if messageLen < mongoHeaderLen {
		return nil
	}
	end := messageLen
	truncated := false
	if end > len(payload) {
		end = len(payload)
		truncated = true
	}
	opcode := int32(binary.LittleEndian.Uint32(payload[12:16]))
	switch opcode {
	case opMsg:
		return parseOPMsg(payload[mongoHeaderLen:end], truncated)
	case opQuery:
		return parseOPQuery(payload[mongoHeaderLen:end], truncated)
	case opCompressed:
		return &Message{Operation: "COMPRESSED", Resource: "command:COMPRESSED", Command: "COMPRESSED", Status: statusObserved, Truncated: true}
	default:
		return nil
	}
}

func parseOPMsg(body []byte, truncated bool) *Message {
	if len(body) < 5 {
		return nil
	}
	off := 4 // flagBits
	for off < len(body) {
		kind := body[off]
		off++
		switch kind {
		case opMsgSectionBody:
			cmd, coll, ok, t := firstBSONCommand(body[off:])
			if !ok {
				return nil
			}
			return newMessage(cmd, "", coll, truncated || t)
		default:
			return nil
		}
	}
	return nil
}

func parseOPQuery(body []byte, truncated bool) *Message {
	if len(body) < 4 {
		return nil
	}
	off := 4 // flags
	fullName, next, ok, t := readCString(body, off, truncated)
	if !ok {
		return nil
	}
	db, collection := splitNamespace(fullName)
	off = next
	if off+8 > len(body) {
		return newMessage("QUERY", db, collection, true)
	}
	off += 8 // numberToSkip + numberToReturn
	if collection == "$cmd" {
		cmd, coll, ok, bsonTruncated := firstBSONCommand(body[off:])
		if ok {
			return newMessage(cmd, db, coll, truncated || t || bsonTruncated)
		}
	}
	return newMessage("QUERY", db, collection, truncated || t)
}

func firstBSONCommand(doc []byte) (command string, collection string, ok bool, truncated bool) {
	if len(doc) < 5 {
		return "", "", false, true
	}
	declared := int(int32(binary.LittleEndian.Uint32(doc[:4])))
	if declared < 5 {
		return "", "", false, false
	}
	end := declared
	if end > len(doc) {
		end = len(doc)
		truncated = true
	}
	if end <= 5 {
		return "", "", false, truncated
	}
	elemType := doc[4]
	key, valueOff, ok, t := readCString(doc[:end], 5, truncated)
	if !ok || key == "" {
		return "", "", false, t
	}
	var keyCapped bool
	command, keyCapped = sanitizeMongoName([]byte(key))
	t = t || keyCapped
	if elemType == bsonTypeString && valueOff+4 <= end {
		n := int(int32(binary.LittleEndian.Uint32(doc[valueOff : valueOff+4])))
		valueStart := valueOff + 4
		valueEnd := valueStart + n
		if n > 0 && valueEnd <= end {
			var capped bool
			collection, capped = sanitizeMongoName(doc[valueStart : valueEnd-1])
			t = t || capped
		} else {
			t = true
		}
	} else if !knownBSONType(elemType) {
		t = true
	}
	return command, collection, true, t
}

func newMessage(command string, database string, collection string, truncated bool) *Message {
	if command == "" {
		command = "COMMAND"
	}
	operation := upperASCII(command)
	resource := resourceUnknown
	if collection != "" {
		resource = "collection:" + collection
	} else if database != "" {
		resource = "database:" + database
	} else if operation != "" {
		resource = "command:" + operation
	}
	return &Message{
		Operation:  operation,
		Resource:   resource,
		Command:    operation,
		Database:   database,
		Collection: collection,
		Status:     statusObserved,
		Truncated:  truncated,
	}
}

func Attributes(msg *Message) map[string]string {
	if msg == nil {
		return nil
	}
	attrs := make(map[string]string, 4)
	if msg.Command != "" {
		attrs["command"] = msg.Command
	}
	if msg.Database != "" {
		attrs["database"] = msg.Database
	}
	if msg.Collection != "" {
		attrs["collection"] = msg.Collection
	}
	if msg.Truncated {
		attrs["truncated"] = "true"
	}
	if len(attrs) == 0 {
		return nil
	}
	return attrs
}

func readCString(buf []byte, off int, truncated bool) (string, int, bool, bool) {
	if off >= len(buf) {
		return "", off, false, true
	}
	start := off
	for off < len(buf) && buf[off] != 0 {
		off++
	}
	if off >= len(buf) {
		return "", off, false, true
	}
	value, capped := sanitizeMongoName(buf[start:off])
	return value, off + 1, true, truncated || capped
}

func splitNamespace(ns string) (string, string) {
	for i := 0; i < len(ns); i++ {
		if ns[i] == '.' {
			return ns[:i], ns[i+1:]
		}
	}
	return "", ns
}

func sanitizeMongoName(raw []byte) (string, bool) {
	truncated := false
	if len(raw) > maxMongoNameLen {
		raw = raw[:maxMongoNameLen]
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

func knownBSONType(t byte) bool {
	switch t {
	case bsonTypeDouble, bsonTypeString, bsonTypeDocument, bsonTypeArray, bsonTypeBinary,
		bsonTypeObjectID, bsonTypeBool, bsonTypeDateTime, bsonTypeNull, bsonTypeInt32,
		bsonTypeTimestamp, bsonTypeInt64, bsonTypeDecimal128:
		return true
	default:
		return false
	}
}

func upperASCII(in string) string {
	out := make([]byte, len(in))
	for i := range in {
		c := in[i]
		if c >= 'a' && c <= 'z' {
			c -= 'a' - 'A'
		}
		out[i] = c
	}
	return string(out)
}
