package natsparse

import (
	"bufio"
	"fmt"
	"net"
	"os"
	"strings"
	"testing"
	"time"
)

func TestStreamLiveNATS(t *testing.T) {
	subscriber, reader := liveStreamConnect(t)
	publisher, _ := liveStreamConnect(t)
	subject := fmt.Sprintf("nefi.stream.test.%d", time.Now().UnixNano())
	if _, err := fmt.Fprintf(subscriber, "SUB %s sid-1\r\nPING\r\n", subject); err != nil {
		t.Fatal(err)
	}
	awaitStreamPONG(t, reader)
	body := "private-payload\r\nPUB private.fake 0\r\n\r\n"
	header := "NATS/1.0\r\nX-Test: private-header\r\n\r\n"
	first := streamPUB(subject+" _INBOX.basic", body)
	second := fmt.Sprintf("HPUB %s _INBOX.header %d %d\r\n%s%s\r\n", subject, len(header), len(header)+len(body), header, body)
	if _, err := publisher.Write(append(first, []byte(second)...)); err != nil {
		t.Fatal(err)
	}
	messages := readStreamMessages(t, reader, 2)
	for i, reply := range []string{"_INBOX.basic", "_INBOX.header"} {
		msg := messages[i]
		if msg.Message.Operation != operationMessage || msg.Message.Subject != subject || msg.Message.ReplyTo != reply || msg.Message.Status != statusObserved {
			t.Fatalf("message %d metadata = %+v", i, msg)
		}
		if strings.Contains(fmt.Sprint(msg), "private-") {
			t.Fatalf("message %d leaked headers or payload", i)
		}
	}
}

func TestStreamLiveNATSNoResponders(t *testing.T) {
	conn, reader := liveStreamConnect(t)
	inbox := fmt.Sprintf("_INBOX.nefi.stream.%d", time.Now().UnixNano())
	if _, err := fmt.Fprintf(conn, "SUB %s sid-1\r\nPING\r\n", inbox); err != nil {
		t.Fatal(err)
	}
	awaitStreamPONG(t, reader)
	if _, err := conn.Write(streamPUB("nefi.unsubscribed."+inbox+" "+inbox, "")); err != nil {
		t.Fatal(err)
	}
	msg := readStreamMessages(t, reader, 1)[0]
	if msg.HeaderStatusCode != 503 || !msg.Message.Error || msg.Message.Status != statusError || msg.Message.StatusCode != 503 || msg.Message.Subject != inbox {
		t.Fatalf("no-responders status not preserved: %+v", msg)
	}
}

func liveStreamConnect(t *testing.T) (net.Conn, *bufio.Reader) {
	t.Helper()
	addr := os.Getenv("NEFI_NATS_STREAM_TEST_ADDR")
	if addr == "" {
		t.Skip("set NEFI_NATS_STREAM_TEST_ADDR to an isolated loopback NATS server")
	}
	host, _, err := net.SplitHostPort(addr)
	if err != nil || net.ParseIP(host) == nil || !net.ParseIP(host).IsLoopback() {
		t.Fatal("integration fixture must use a loopback IP address")
	}
	conn, err := net.DialTimeout("tcp", addr, 5*time.Second)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	if err := conn.SetDeadline(time.Now().Add(10 * time.Second)); err != nil {
		t.Fatal(err)
	}
	reader := bufio.NewReader(conn)
	info, err := reader.ReadString('\n')
	if err != nil || !strings.HasPrefix(info, "INFO ") {
		t.Fatal("server did not provide the NATS INFO handshake")
	}
	if _, err := fmt.Fprint(conn, "CONNECT {\"verbose\":false,\"headers\":true,\"protocol\":1,\"no_responders\":true}\r\nPING\r\n"); err != nil {
		t.Fatal(err)
	}
	awaitStreamPONG(t, reader)
	return conn, reader
}

func readStreamMessages(t *testing.T, reader *bufio.Reader, count int) []StreamMessage {
	t.Helper()
	var parser StreamParser
	var messages []StreamMessage
	buf := make([]byte, 17)
	for len(messages) < count {
		n, err := reader.Read(buf)
		if err != nil {
			t.Fatal(err)
		}
		out, ok := parser.Feed(buf[:n], uint64(time.Now().UnixNano()), false)
		if !ok {
			t.Fatal("server stream rejected")
		}
		messages = append(messages, out...)
	}
	if len(messages) != count {
		t.Fatalf("got %d messages, want exactly %d", len(messages), count)
	}
	return messages
}

func awaitStreamPONG(t *testing.T, reader *bufio.Reader) {
	t.Helper()
	for i := 0; i < 8; i++ {
		line, err := reader.ReadString('\n')
		if err != nil {
			t.Fatal(err)
		}
		if line == "PONG\r\n" {
			return
		}
		if !strings.HasPrefix(line, "INFO ") && line != "+OK\r\n" {
			t.Fatal("unexpected NATS handshake response")
		}
	}
	t.Fatal("NATS handshake did not finish")
}
