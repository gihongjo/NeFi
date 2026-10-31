package main

import (
	"reflect"
	"testing"
	"time"

	"github.com/gihongjo/nefi/internal/server/app"
)

func TestSplitCSVNormalizesOrigins(t *testing.T) {
	got := splitCSV(" https://ui.example/ , http://localhost:5173 ,, * ")
	want := []string{"https://ui.example", "http://localhost:5173", "*"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("splitCSV() = %#v, want %#v", got, want)
	}
}

func TestValidateServerConfigRejectsInvalidOperationalTuning(t *testing.T) {
	valid := app.Config{
		Capacity:    10000,
		ConnHintTTL: 90 * time.Second,
	}

	tests := []struct {
		name   string
		mutate func(*app.Config)
	}{
		{
			name: "capacity",
			mutate: func(cfg *app.Config) {
				cfg.Capacity = 0
			},
		},
		{
			name: "connection hint TTL",
			mutate: func(cfg *app.Config) {
				cfg.ConnHintTTL = 0
			},
		},
		{
			name: "websocket max clients",
			mutate: func(cfg *app.Config) {
				cfg.WSMaxClients = -1
			},
		},
	}

	if err := validateServerConfig(valid); err != nil {
		t.Fatalf("validateServerConfig(valid) error = %v, want nil", err)
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			cfg := valid
			tt.mutate(&cfg)
			if err := validateServerConfig(cfg); err == nil {
				t.Fatalf("validateServerConfig() error = nil, want error")
			}
		})
	}
}
