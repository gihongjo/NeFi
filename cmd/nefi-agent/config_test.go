//go:build linux

package main

import (
	"flag"
	"io"
	"os"
	"strings"
	"testing"
	"time"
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
	t.Setenv(unsafeSendPayloadEnv, "1")

	cfg := parseConfigForTest(t, "--send-payload=true")
	if !cfg.sendPayload {
		t.Fatalf("sendPayload = false, want true")
	}
}

func TestParseConfigOperationalTuningFlags(t *testing.T) {
	cfg := parseConfigForTest(t,
		"--allowed-pid-refresh-interval=12s",
		"--grpc-uprobe-scan-interval=7s",
		"--conn-scan-interval=45s",
		"--sender-queue-size=1024",
	)
	if cfg.allowedPIDRefreshInterval != 12*time.Second {
		t.Fatalf("allowedPIDRefreshInterval = %v, want 12s", cfg.allowedPIDRefreshInterval)
	}
	if cfg.grpcUprobeScanInterval != 7*time.Second {
		t.Fatalf("grpcUprobeScanInterval = %v, want 7s", cfg.grpcUprobeScanInterval)
	}
	if cfg.connScanInterval != 45*time.Second {
		t.Fatalf("connScanInterval = %v, want 45s", cfg.connScanInterval)
	}
	if cfg.senderQueueSize != 1024 {
		t.Fatalf("senderQueueSize = %d, want 1024", cfg.senderQueueSize)
	}
}

func TestParseConfigTLSUprobeTargets(t *testing.T) {
	cfg := parseConfigForTest(t, "--tls-uprobe-targets=nefi-demo/openssl-client,payments/api")
	want := []string{"nefi-demo/openssl-client", "payments/api"}
	if len(cfg.tlsUprobeTargets) != len(want) {
		t.Fatalf("tlsUprobeTargets = %v, want %v", cfg.tlsUprobeTargets, want)
	}
	for i := range want {
		if cfg.tlsUprobeTargets[i] != want[i] {
			t.Fatalf("tlsUprobeTargets[%d] = %q, want %q", i, cfg.tlsUprobeTargets[i], want[i])
		}
	}
}

func TestValidateAgentConfigRejectsSendPayloadWithoutUnsafeEnv(t *testing.T) {
	t.Setenv(unsafeSendPayloadEnv, "")

	cfg := validAgentConfigForTest()
	cfg.sendPayload = true
	err := validateAgentConfig(cfg)
	if err == nil {
		t.Fatal("validateAgentConfig() error = nil, want error")
	}
	if !strings.Contains(err.Error(), unsafeSendPayloadEnv) {
		t.Fatalf("validateAgentConfig() error = %q, want %s requirement", err, unsafeSendPayloadEnv)
	}
}

func TestValidateAgentConfigAllowsSendPayloadWithUnsafeEnv(t *testing.T) {
	t.Setenv(unsafeSendPayloadEnv, "true")

	cfg := validAgentConfigForTest()
	cfg.sendPayload = true
	if err := validateAgentConfig(cfg); err != nil {
		t.Fatalf("validateAgentConfig() error = %v, want nil", err)
	}
}

func TestValidateAgentConfigRejectsLogPayloadWithoutUnsafeEnv(t *testing.T) {
	t.Setenv(unsafeLogPayloadEnv, "")

	cfg := validAgentConfigForTest()
	cfg.logPayload = true
	err := validateAgentConfig(cfg)
	if err == nil {
		t.Fatal("validateAgentConfig() error = nil, want error")
	}
	if !strings.Contains(err.Error(), unsafeLogPayloadEnv) {
		t.Fatalf("validateAgentConfig() error = %q, want %s requirement", err, unsafeLogPayloadEnv)
	}
}

func TestValidateAgentConfigAllowsLogPayloadWithUnsafeEnv(t *testing.T) {
	t.Setenv(unsafeLogPayloadEnv, "on")

	cfg := validAgentConfigForTest()
	cfg.logPayload = true
	if err := validateAgentConfig(cfg); err != nil {
		t.Fatalf("validateAgentConfig() error = %v, want nil", err)
	}
}

func validAgentConfigForTest() agentConfig {
	return agentConfig{
		allowedPIDRefreshInterval: defaultAllowedPIDRefreshInterval,
		grpcUprobeScanInterval:    defaultGRPCUprobeScanInterval,
		connScanInterval:          defaultConnScanInterval,
		senderQueueSize:           defaultSenderQueueSize,
	}
}

func TestValidateAgentConfigRejectsInvalidOperationalTuning(t *testing.T) {
	valid := validAgentConfigForTest()

	tests := []struct {
		name   string
		mutate func(*agentConfig)
	}{
		{
			name: "allowed PID refresh interval",
			mutate: func(cfg *agentConfig) {
				cfg.allowedPIDRefreshInterval = 0
			},
		},
		{
			name: "gRPC uprobe scan interval",
			mutate: func(cfg *agentConfig) {
				cfg.grpcUprobeScanInterval = 0
			},
		},
		{
			name: "connection scan interval",
			mutate: func(cfg *agentConfig) {
				cfg.connScanInterval = 0
			},
		},
		{
			name: "sender queue size",
			mutate: func(cfg *agentConfig) {
				cfg.senderQueueSize = 0
			},
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			cfg := valid
			tt.mutate(&cfg)
			if err := validateAgentConfig(cfg); err == nil {
				t.Fatalf("validateAgentConfig() error = nil, want error")
			}
		})
	}
}
