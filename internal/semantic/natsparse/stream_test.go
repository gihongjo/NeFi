package natsparse

import (
	"bytes"
	"fmt"
	"reflect"
	"strconv"
	"strings"
	"testing"
)

func streamPUB(subject, body string) []byte {
	return []byte(fmt.Sprintf("PUB %s %d\r\n%s\r\n", subject, len(body), body))
}

func TestStreamEverySplitPreservesBoundaryAndTimestamp(t *testing.T) {
	body := "PUB private.body 0\r\n\r\nsecret-payload"
	wire := streamPUB("visible.subject", body)
	for split := 0; split <= len(wire); split++ {
		var parser StreamParser
		first, okFirst := parser.Feed(wire[:split], 100, false)
		second, okSecond := parser.Feed(wire[split:], 200, false)
		out := append(first, second...)
		if !okFirst || !okSecond || len(out) != 1 {
			t.Fatalf("split=%d output=%+v ok=%v/%v", split, out, okFirst, okSecond)
		}
		wantTimestamp := uint64(100)
		if split == 0 {
			wantTimestamp = 200
		}
		if out[0].TimestampNs != wantTimestamp || out[0].Message.Subject != "visible.subject" {
			t.Fatalf("split=%d output=%+v", split, out)
		}
		if strings.Contains(fmt.Sprint(out), "private.body") || strings.Contains(fmt.Sprint(out), "secret-payload") {
			t.Fatalf("body interpreted as metadata at split=%d: %+v", split, out)
		}
		if parser.lineSize != 0 || !bytes.Equal(parser.line[:], make([]byte, MaxStreamControlLine)) {
			t.Fatalf("completed frame retained header bytes at split=%d", split)
		}
	}
}

func TestStreamCoalescedFramesAndControlPrivacy(t *testing.T) {
	wire := []byte("CONNECT {\"auth_token\":\"private-token\"}\r\nINFO {\"nonce\":\"private-nonce\"}\r\nPING\r\nPONG\r\n+OK\r\nSUB tenant.events workers sid-1\r\nUNSUB sid-1 10\r\n")
	wire = append(wire, streamPUB("svc.lookup _INBOX.reply", "secret-request")...)
	wire = append(wire, []byte("MSG _INBOX.reply sid-2 15\r\nsecret-response\r\n-ERR 'private-error-text'\r\n")...)
	var parser StreamParser
	out, ok := parser.Feed(wire, 50, false)
	if !ok || len(out) != 4 {
		t.Fatalf("output=%+v ok=%v", out, ok)
	}
	for i, want := range []string{operationSubscribe, operationRequest, operationMessage, "ERROR"} {
		if out[i].Message.Operation != want {
			t.Fatalf("message %d = %+v, want %s", i, out[i], want)
		}
	}
	for _, secret := range []string{"private-token", "private-nonce", "secret-request", "secret-response", "private-error-text"} {
		if strings.Contains(fmt.Sprint(out), secret) || bytes.Contains(parser.line[:], []byte(secret)) {
			t.Fatalf("stream retained or exposed %q", secret)
		}
	}
}

func TestStreamHeaderMessagesSkipAllHeadersAndBody(t *testing.T) {
	for _, command := range []string{"HPUB subject", "HPUB subject _INBOX.reply", "HMSG subject sid", "HMSG subject sid _INBOX.reply"} {
		headers := "NATS/1.0\r\nAuthorization: private-token\r\n\r\n"
		body := "PUB private-body 0\r\n\r\n"
		wire := []byte(fmt.Sprintf("%s %d %d\r\n%s%s\r\n", command, len(headers), len(headers)+len(body), headers, body))
		for split := 0; split <= len(wire); split++ {
			var parser StreamParser
			first, okFirst := parser.Feed(wire[:split], 10, false)
			second, okSecond := parser.Feed(wire[split:], 10, false)
			out := append(first, second...)
			if !okFirst || !okSecond || len(out) != 1 || out[0].Message.Subject != "subject" {
				t.Fatalf("%s split=%d output=%+v ok=%v/%v", command, split, out, okFirst, okSecond)
			}
			if strings.Contains(fmt.Sprint(out), "private-") {
				t.Fatalf("header/body exposed: %+v", out)
			}
		}
	}
}

func TestStreamCaptureLossAndMalformedInputCannotResync(t *testing.T) {
	cases := []string{
		"unknown-body-fragment\r\nPUB fake 0\r\n\r\n", "PUB s -1\r\n", "PUB s +1\r\n", "PUB s 18446744073709551616\r\n",
		"PUB s " + strconv.Itoa(MaxStreamBodyBytes+1) + "\r\n", "PUB s 0\n\r\n", "PUB s 0\rX", "PUB s 1\r\nx!!",
		"HPUB s 5 4\r\n", "HPUB s 0 0\r\n", "HMSG s id invalid 4\r\n", "HPUB s 0 18446744073709551616\r\n", "SUB s\r\n",
		"CONNECT not-json\r\n", "INFO []\r\n", "PING unexpected\r\n", "UNSUB id -1\r\n", "\r\n",
		strings.Repeat("x", MaxStreamControlLine+1),
	}
	for _, input := range cases {
		var parser StreamParser
		out, ok := parser.Feed([]byte(input), 1, false)
		if ok || len(out) != 0 {
			t.Fatalf("accepted malformed input %q: %+v", input, out)
		}
		out, ok = parser.Feed(streamPUB("fake.resync", ""), 2, false)
		if ok || len(out) != 0 || parser.lineSize != 0 || parser.pending != nil {
			t.Fatalf("resynced after malformed input %q", input)
		}
	}
	var parser StreamParser
	parser.Feed([]byte("PUB original 20\r\n"), 1, false)
	if out, ok := parser.Feed([]byte("private-body"), 2, true); ok || len(out) != 0 {
		t.Fatalf("accepted missing capture bytes: %+v", out)
	}
	if out, ok := parser.Feed(streamPUB("fake.resync", ""), 3, false); ok || len(out) != 0 {
		t.Fatal("resynced after capture loss")
	}
}

func TestStreamBoundsAndMetadataCaps(t *testing.T) {
	var parser StreamParser
	if out, ok := parser.Feed(streamPUB(strings.Repeat("s", 200), ""), 1, false); !ok || len(out) != 1 || !out[0].Message.Truncated || len(out[0].Message.Subject) > maxNATSSubjectLen+3 {
		t.Fatalf("metadata cap output=%+v ok=%v", out, ok)
	}
	parser = StreamParser{}
	if out, ok := parser.Feed(bytes.Repeat([]byte("SUB s id\r\n"), MaxStreamMessages), 1, false); !ok || len(out) != MaxStreamMessages {
		t.Fatalf("message limit output=%d ok=%v", len(out), ok)
	}
	parser = StreamParser{}
	if out, ok := parser.Feed(bytes.Repeat([]byte("SUB s id\r\n"), MaxStreamMessages+1), 1, false); ok || len(out) != 0 {
		t.Fatalf("accepted message overflow: %d", len(out))
	}
	parser = StreamParser{}
	if _, ok := parser.Feed(make([]byte, MaxStreamChunkBytes+1), 1, false); ok {
		t.Fatal("accepted oversized chunk")
	}
}

func TestStreamBodyChunksDoNotAllocateOrRetainPayload(t *testing.T) {
	var parser StreamParser
	if _, ok := parser.Feed([]byte(fmt.Sprintf("PUB s %d\r\n", MaxStreamBodyBytes)), 1, false); !ok {
		t.Fatal("body header rejected")
	}
	chunk := bytes.Repeat([]byte("secret-body"), 256)
	allocs := testing.AllocsPerRun(1000, func() {
		if out, ok := parser.Feed(chunk, 2, false); !ok || len(out) != 0 {
			t.Fatal("body chunk generated metadata")
		}
	})
	if allocs != 0 || parser.lineSize != 0 || bytes.Contains(parser.line[:], []byte("secret-body")) {
		t.Fatalf("body retention/allocation: allocs=%v line_size=%d", allocs, parser.lineSize)
	}
}

func FuzzStreamChunkBoundaries(f *testing.F) {
	f.Add(streamPUB("subject", "PUB hidden 0\r\n\r\n"), uint16(8))
	f.Add([]byte("INFO {}\r\nSUB subject id\r\n"), uint16(10))
	f.Add([]byte("unknown\r\nPUB fake 0\r\n\r\n"), uint16(2))
	f.Fuzz(func(t *testing.T, wire []byte, position uint16) {
		if len(wire) > 4096 {
			return
		}
		var whole, split StreamParser
		want, wholeOK := whole.Feed(wire, 1, false)
		at := int(position) % (len(wire) + 1)
		first, firstOK := split.Feed(wire[:at], 1, false)
		second, secondOK := split.Feed(wire[at:], 1, false)
		if wholeOK != (firstOK && secondOK) {
			t.Fatalf("boundary changed validity: whole=%v split=%v/%v", wholeOK, firstOK, secondOK)
		}
		if wholeOK && !reflect.DeepEqual(want, append(first, second...)) {
			t.Fatal("boundary changed metadata")
		}
		if !wholeOK {
			if out, ok := whole.Feed(streamPUB("fake.resync", ""), 1, false); ok || len(out) != 0 {
				t.Fatal("invalid stream resumed")
			}
		}
	})
}
