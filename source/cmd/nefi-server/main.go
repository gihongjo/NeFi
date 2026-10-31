// nefi-server — 이벤트 수집 및 실시간 스트리밍 서버
//
// 흐름:
//
//	agent -[gRPC stream]-> CollectorService -> Store -> Hub -[WebSocket]-> browser/mobile
//	                                                 -> Aggregator -[WebSocket stats]-> browser/mobile
package main

import (
	"context"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	"github.com/gihongjo/nefi/internal/server/app"
)

func main() {
	cfg := app.Config{}
	allowedOrigins := ""
	flag.StringVar(&cfg.GRPCAddr, "grpc-addr", ":9090", "gRPC listen address (agent → server)")
	flag.StringVar(&cfg.HTTPAddr, "http-addr", ":8080", "HTTP listen address (WebSocket /ws, API /api/...)")
	flag.IntVar(&cfg.Capacity, "capacity", 10000, "in-memory ring buffer capacity")
	flag.DurationVar(&cfg.ConnHintTTL, "conn-hint-ttl", 90*time.Second, "TTL for TCP connection hint topology edges")
	flag.IntVar(&cfg.WSMaxClients, "websocket-max-clients", 0, "maximum concurrent WebSocket clients; 0 = unlimited")
	flag.StringVar(&allowedOrigins, "allowed-origins", "", "comma-separated browser origins allowed for cross-origin API/WebSocket access; empty = same-origin only")
	flag.Parse()
	if err := validateServerConfig(cfg); err != nil {
		log.Fatalf("Invalid configuration: %v", err)
	}
	if allowedOrigins == "" {
		allowedOrigins = os.Getenv("NEFI_ALLOWED_ORIGINS")
	}
	cfg.AllowedOrigins = splitCSV(allowedOrigins)

	fmt.Println("============================================================")
	fmt.Println("  Nefi Server — gRPC Collector + WebSocket Hub")
	fmt.Println("============================================================")
	fmt.Printf("[+] gRPC: %s  HTTP: %s  capacity: %d  conn_hint_ttl: %s  websocket_max_clients: %d\n",
		cfg.GRPCAddr, cfg.HTTPAddr, cfg.Capacity, cfg.ConnHintTTL, cfg.WSMaxClients)

	srv, err := app.New(cfg)
	if err != nil {
		log.Fatalf("init: %v", err)
	}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	if err := srv.Run(ctx); err != nil {
		log.Fatalf("server error: %v", err)
	}
	fmt.Println("[*] Done.")
}

func validateServerConfig(cfg app.Config) error {
	if cfg.Capacity <= 0 {
		return fmt.Errorf("--capacity must be > 0")
	}
	if cfg.ConnHintTTL <= 0 {
		return fmt.Errorf("--conn-hint-ttl must be > 0")
	}
	if cfg.WSMaxClients < 0 {
		return fmt.Errorf("--websocket-max-clients must be >= 0")
	}
	return nil
}

func splitCSV(v string) []string {
	if v == "" {
		return nil
	}
	parts := strings.Split(v, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		p = strings.TrimRight(strings.TrimSpace(p), "/")
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}
