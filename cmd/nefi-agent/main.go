//go:build linux

// main.go — nefi-agent 진입점
//
// 역할:
//
//	에이전트의 시작부터 종료까지 전체 생명주기를 관리하고,
//	BPF로부터 올라오는 이벤트를 읽어 nefi-server로 전송한다.
//
// 흐름:
//  1. Loader 초기화 — nefi_trace.c (syscall tracepoint)
//  2. SSLLoader + ProcScanner — ssl_trace.c (TLS uprobe)
//  3. GRPCLoader + GRPCScanner — grpc_trace.c (Go gRPC uprobe)
//     → 세 BPF 프로그램이 하나의 ring buffer 공유
//  4. 이벤트 루프
//     - ProtoHTTP  : HTTP/1.x 트래픽
//     - ProtoHTTP2 : HTTP/2(gRPC) 소켓 프레임 — remote IP 확보 후 stream 캐시 업데이트
//     - ProtoTLS   : TLS uprobe 평문
//     - ProtoGRPCHeader(14): Go gRPC uprobe 디코딩 헤더 — stream 캐시에서 remote IP 조회
//  5. 종료 — SIGINT/SIGTERM → loader.Close()
package main

import (
	"errors"
	"flag"
	"fmt"
	"log"
	"os"
	"os/signal"
	"sync"
	"syscall"
	"time"

	"github.com/cilium/ebpf/ringbuf"

	agentebpf "github.com/gihongjo/nefi/internal/agent/ebpf"
	agentgrpc "github.com/gihongjo/nefi/internal/agent/grpc"
	agentk8s "github.com/gihongjo/nefi/internal/agent/k8s"
	"github.com/gihongjo/nefi/internal/model"
	"github.com/gihongjo/nefi/internal/server/http2parse"
)

// grpcStreamKey는 (pid, stream_id) 쌍으로 HTTP/2 스트림을 식별한다.
// ProtoHTTP2 소켓 이벤트 → remote IP를 저장하고,
// ProtoGRPCHeader uprobe 이벤트에서 조회해 remote 정보를 채운다.
type grpcStreamKey struct {
	PID      uint32
	StreamID uint32
}

type grpcStreamVal struct {
	remoteIP  uint32
	remoteNs  string
	remotePod string
	expiresAt time.Time
}

const (
	connDirUnknown       = 0
	connDirLocalToRemote = 1
	connDirRemoteToLocal = 2
	ephemeralPortStart   = 32768
)

var (
	grpcStreamMu    sync.Mutex
	grpcStreamCache = make(map[grpcStreamKey]grpcStreamVal)
)

func setGRPCStream(pid, streamID uint32, remoteIP uint32, remoteNs, remotePod string) {
	if streamID == 0 {
		return
	}
	grpcStreamMu.Lock()
	grpcStreamCache[grpcStreamKey{pid, streamID}] = grpcStreamVal{
		remoteIP:  remoteIP,
		remoteNs:  remoteNs,
		remotePod: remotePod,
		expiresAt: time.Now().Add(30 * time.Second),
	}
	grpcStreamMu.Unlock()
}

func getGRPCStream(pid, streamID uint32) (remoteIP uint32, remoteNs, remotePod string, ok bool) {
	grpcStreamMu.Lock()
	v, exists := grpcStreamCache[grpcStreamKey{pid, streamID}]
	grpcStreamMu.Unlock()
	if !exists {
		return 0, "", "", false
	}
	return v.remoteIP, v.remoteNs, v.remotePod, true
}

func main() {
	serverAddr := flag.String("server-addr", "", "nefi-server gRPC address (e.g. nefi-server:9090); empty = stdout only")
	flag.Parse()

	fmt.Println("============================================================")
	fmt.Println("  Nefi Agent — eBPF Socket Data Capture (libbpf/CO-RE)")
	fmt.Println("============================================================")

	loader, err := agentebpf.New()
	if err != nil {
		log.Fatalf("Failed to start BPF: %v", err)
	}
	defer loader.Close()

	fmt.Println("[+] BPF loaded and tracepoints attached!")
	fmt.Printf("[*] PID=%d\n", os.Getpid())

	// 에이전트 재시작 후에도 기존 long-lived 연결을 즉시 캡처하기 위해
	// 이미 열려 있는 소켓 fd를 socket_fds BPF 맵에 일괄 등록한다.
	n := loader.SeedExistingSockets()
	fmt.Printf("[+] Seeded %d existing socket FDs into BPF map\n", n)

	// SSL/TLS uprobe — graceful degradation
	sslLoader, err := agentebpf.NewSSLLoader(loader.EventsMap())
	if err != nil {
		log.Printf("[WARN] SSL/TLS tracing disabled: %v", err)
	} else {
		defer sslLoader.Close()
		scanner := agentebpf.NewProcScanner(sslLoader, 5*time.Second)
		scanner.Start()
		defer scanner.Stop()
		fmt.Println("[+] SSL/TLS uprobe active (5 s scan interval)")
	}

	// Go gRPC uprobe — graceful degradation
	grpcLoader, err := agentebpf.NewGRPCLoader(loader.EventsMap())
	if err != nil {
		log.Printf("[WARN] Go gRPC header tracing disabled: %v", err)
	} else {
		defer grpcLoader.Close()
		grpcScanner := agentebpf.NewGRPCScanner(grpcLoader, 5*time.Second)
		grpcScanner.Start()
		defer grpcScanner.Stop()
		fmt.Println("[+] Go gRPC uprobe active (5 s scan interval)")
	}

	// K8s pod resolver — graceful degradation
	resolver, err := agentk8s.NewResolver()
	if err != nil {
		log.Printf("[WARN] K8s resolver disabled: %v", err)
		resolver = nil
	} else {
		fmt.Println("[+] K8s pod resolver active")
	}

	// nefi-server gRPC sender
	var sender *agentgrpc.Sender
	nodeName := os.Getenv("NODE_NAME")
	selfPID := uint32(os.Getpid())
	if *serverAddr != "" {
		sender = agentgrpc.New(*serverAddr, nodeName)
		defer sender.Close()
		fmt.Printf("[+] gRPC sender active → %s\n", *serverAddr)
	}
	if sender != nil && resolver != nil {
		go runConnScanner(sender, resolver, selfPID)
		fmt.Println("[+] TCP connection hints active (30 s scan interval)")
	}

	fmt.Println("[*] Tracing socket I/O... Press Ctrl+C to stop.")
	fmt.Println()

	// grpcStreamCache 만료 항목 정리 — 30초마다
	go func() {
		ticker := time.NewTicker(30 * time.Second)
		defer ticker.Stop()
		for range ticker.C {
			now := time.Now()
			grpcStreamMu.Lock()
			for k, v := range grpcStreamCache {
				if now.After(v.expiresAt) {
					delete(grpcStreamCache, k)
				}
			}
			grpcStreamMu.Unlock()
		}
	}()

	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		<-sig
		fmt.Println("\n[*] Shutting down...")
		loader.Close()
	}()

	for {
		event, err := loader.Read()
		if err != nil {
			if errors.Is(err, ringbuf.ErrClosed) {
				break
			}
			log.Printf("Error reading event: %v", err)
			continue
		}

		if event.PID == selfPID {
			continue
		}

		// 처리할 프로토콜: HTTP/1.x, HTTP/2(gRPC 소켓), TLS, Go gRPC uprobe 헤더
		switch event.Protocol {
		case model.ProtoHTTP, model.ProtoHTTP2, model.ProtoTLS, model.ProtoGRPCHeader:
			// 통과
		default:
			continue
		}

		// accept4(fd, NULL, ...) 등으로 remote_ip=0인 서버 측 이벤트 복원.
		// ProtoGRPCHeader는 fd = stream_id이므로 스킵.
		if event.Protocol != model.ProtoGRPCHeader && event.RemoteIP == 0 && event.FD != 0 {
			if ip := agentebpf.FDRemoteIP(event.PID, event.FD); ip != 0 {
				event.RemoteIP = ip
			}
		}

		// local pod 해석
		podLabel := event.CommString()
		namespace, podName := "", ""
		if resolver != nil {
			if pod := resolver.Resolve(event.PID); pod != nil {
				namespace = pod.Namespace
				podName = pod.PodName
				podLabel = namespace + "/" + podName + " | " + event.CommString()
				if namespace == "nefi" {
					continue
				}
			}
		}

		// remote pod/service 해석
		remoteLabel := event.RemoteIPString()
		remoteNs, remotePodName := "", ""
		if resolver != nil && event.RemoteIP != 0 {
			if rp := resolver.ResolveIP(event.RemoteIP); rp != nil {
				remoteNs = rp.Namespace
				remotePodName = rp.PodName
				remoteLabel = remoteNs + "/" + remotePodName
			} else if svc := resolver.ResolveServiceIP(event.RemoteIP); svc != nil {
				remoteNs = svc.Namespace
				remotePodName = svc.Name
				remoteLabel = remoteNs + "/" + remotePodName
			}
		}
		if event.RemotePort != 0 && remoteLabel != "" {
			remoteLabel = fmt.Sprintf("%s:%d", remoteLabel, event.RemotePort)
		}

		// ProtoHTTP2: stream_id 목록을 추출해 (pid, stream_id) → remote 캐시 저장.
		// 이후 ProtoGRPCHeader 이벤트에서 remote IP를 조회하는 데 사용한다.
		if event.Protocol == model.ProtoHTTP2 && (remoteNs != "" || event.RemoteIP != 0) {
			for _, sid := range http2parse.ExtractStreamIDs(event.Payload()) {
				setGRPCStream(event.PID, sid, event.RemoteIP, remoteNs, remotePodName)
			}
		}

		// ProtoGRPCHeader(14): fd 필드 = stream_id. 캐시에서 remote 정보 보완.
		if event.Protocol == model.ProtoGRPCHeader {
			if rIP, rNs, rPod, ok := getGRPCStream(event.PID, event.FD); ok {
				event.RemoteIP = rIP
				remoteNs = rNs
				remotePodName = rPod
				if rNs != "" || rPod != "" {
					remoteLabel = rNs + "/" + rPod
				}
			}
		}

		// nefi-server로 전송
		if sender != nil {
			sender.Send(event, namespace, podName, remoteNs, remotePodName)
		}

		// ProtoGRPCHeader는 stdout 출력 생략 (헤더 메타 이벤트)
		if event.Protocol == model.ProtoGRPCHeader {
			continue
		}

		dir := event.DirectionString()
		proto := event.Protocol.String()
		msgType := event.MsgType.String()

		if remoteLabel != "" {
			fmt.Printf("  %s | pid=%-6d fd=%-4d size=%-6d proto=%-7s type=%-3s [%s] ↔ %s\n",
				dir, event.PID, event.FD, event.MsgSize, proto, msgType, podLabel, remoteLabel)
		} else {
			fmt.Printf("  %s | pid=%-6d fd=%-4d size=%-6d proto=%-7s type=%-3s [%s]\n",
				dir, event.PID, event.FD, event.MsgSize, proto, msgType, podLabel)
		}
		payload := event.Payload()
		if len(payload) > 0 {
			line := make([]byte, len(payload))
			for i, b := range payload {
				if b >= 32 && b < 127 {
					line[i] = b
				} else {
					line[i] = '.'
				}
			}
			fmt.Printf("           | %s\n", string(line))
		}
	}

	fmt.Println("[*] Done.")
}

func runConnScanner(sender *agentgrpc.Sender, resolver *agentk8s.Resolver, selfPID uint32) {
	scan := func() {
		for _, pid := range agentebpf.HostPIDs() {
			if pid == selfPID {
				continue
			}
			pod := resolver.Resolve(pid)
			if pod == nil || pod.Namespace == "nefi" {
				continue
			}

			for _, c := range agentebpf.ScanEstablishedSocketsForPID(pid) {
				remoteNs, remotePod := "", ""
				remoteIsService := false
				if rp := resolver.ResolveIP(c.RemoteIP); rp != nil {
					remoteNs = rp.Namespace
					remotePod = rp.PodName
				} else if svc := resolver.ResolveServiceIP(c.RemoteIP); svc != nil {
					remoteNs = svc.Namespace
					remotePod = svc.Name
					remoteIsService = true
				}
				direction := inferConnDirection(c.LocalPort, c.RemotePort, remoteIsService)
				if direction == connDirUnknown {
					continue
				}

				sender.SendConnHint(
					c.PID,
					c.FD,
					pod.Namespace,
					pod.PodName,
					c.RemoteIP,
					c.RemotePort,
					remoteNs,
					remotePod,
					direction,
				)
			}
		}
	}

	scan()
	ticker := time.NewTicker(30 * time.Second)
	defer ticker.Stop()
	for range ticker.C {
		scan()
	}
}

func inferConnDirection(localPort, remotePort uint16, remoteIsService bool) uint32 {
	if remoteIsService {
		return connDirLocalToRemote
	}
	localEphemeral := localPort >= ephemeralPortStart
	remoteEphemeral := remotePort >= ephemeralPortStart
	switch {
	case localEphemeral && !remoteEphemeral:
		return connDirLocalToRemote
	case remoteEphemeral && !localEphemeral:
		return connDirRemoteToLocal
	default:
		return connDirUnknown
	}
}
