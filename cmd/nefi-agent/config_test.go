//go:build linux

package main

import (
	"flag"
	"io"
	"os"
	"testing"
)

func parseConfigForTest(t *testing.T, args ...string) agentConfig {
	t.Helper()

	oldArgs := os.Args
	oldFlags := flag.CommandLine
	t.Cleanup(func() {
		os.Args = oldArgs
		flag.CommandLine = oldFlags
	})

	fs := flag.NewFlagSet("nefi-agent", flag.ContinueOnError)
	fs.SetOutput(io.Discard)
	flag.CommandLine = fs
	os.Args = append([]string{"nefi-agent"}, args...)
	return parseConfig()
}

func TestParseConfigSendPayloadDefaultDisabled(t *testing.T) {
	cfg := parseConfigForTest(t)
	if cfg.sendPayload {
		t.Fatalf("sendPayload default = true, want false")
	}
}

func TestParseConfigSendPayloadCanBeEnabled(t *testing.T) {
	cfg := parseConfigForTest(t, "--send-payload=true")
	if !cfg.sendPayload {
		t.Fatalf("sendPayload = false, want true")
	}
}
