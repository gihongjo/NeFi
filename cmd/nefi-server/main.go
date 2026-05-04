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

	"github.com/gihongjo/nefi/internal/server/app"
)

func main() {
	cfg := app.Config{}
	allowedOrigins := ""
	flag.StringVar(&cfg.GRPCAddr, "grpc-addr", ":9090", "gRPC listen address (agent → server)")
	flag.StringVar(&cfg.HTTPAddr, "http-addr", ":8080", "HTTP listen address (WebSocket /ws, API /api/...)")
	flag.IntVar(&cfg.Capacity, "capacity", 10000, "in-memory ring buffer capacity")
	flag.StringVar(&allowedOrigins, "allowed-origins", "", "comma-separated browser origins allowed for cross-origin API/WebSocket access; empty = same-origin only")
	flag.Parse()
	if allowedOrigins == "" {
		allowedOrigins = os.Getenv("NEFI_ALLOWED_ORIGINS")
	}
	cfg.AllowedOrigins = splitCSV(allowedOrigins)

	fmt.Println("============================================================")
	fmt.Println("  Nefi Server — gRPC Collector + WebSocket Hub")
	fmt.Println("============================================================")
	fmt.Printf("[+] gRPC: %s  HTTP: %s  capacity: %d\n", cfg.GRPCAddr, cfg.HTTPAddr, cfg.Capacity)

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
