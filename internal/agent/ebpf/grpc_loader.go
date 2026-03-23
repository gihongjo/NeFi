//go:build linux

// grpc_loader.go — Go gRPC HTTP/2 헤더 uprobe 관리 (Linux 전용)
//
// 역할:
//   ssl_loader.go와 동일한 패턴으로, Go gRPC 내부 함수에 uprobe를 걸어
//   HPACK 디코딩 없이 이미 디코딩된 HTTP/2 헤더를 캡처한다.
//
//   후킹 대상 (Pixie 방식):
//     - (*loopyWriter).writeHeader      → 헤더 전송 시 (요청/:path, 응답/grpc-status)
//     - (*http2Client).operateHeaders   → 클라이언트 응답 헤더 수신 시
//     - (*http2Server).operateHeaders   → 서버 요청 헤더 수신 시
//
// 아키텍처:
//
//   GRPCLoader
//     - grpc_trace.c BPF 프로그램을 로드하고 공유 ring buffer와 연결한다.
//     - AttachGRPC(path, ...offsets): 3개 uprobe를 Go 바이너리에 부착한다.
//     - Close(): uprobe 링크와 BPF 오브젝트를 해제한다.
//
//   GRPCScanner
//     - 5초마다 /proc 디렉토리를 순회해 Go gRPC 바이너리를 탐지한다.
//     - seenGRPC 맵으로 중복 처리를 방지한다.
//
//   findGRPCOffsets(path)
//     - Go 바이너리의 ELF 심볼 테이블에서 세 gRPC 함수의 가상 주소를 찾는다.
//     - 가상 주소를 파일 오프셋으로 변환한다.
//     - stripped 바이너리는 에러를 반환하고 조용히 skip된다.

package ebpf

import (
	"debug/elf"
	"fmt"
	"log"
	"os"
	"sync"
	"time"

	ciliumebpf "github.com/cilium/ebpf"
	"github.com/cilium/ebpf/link"
)

//go:generate go run github.com/cilium/ebpf/cmd/bpf2go -target arm64 -cc clang -cflags "-O2 -g -Wall" grpcTrace ../../../bpf/grpc_trace.c
//go:generate go run github.com/cilium/ebpf/cmd/bpf2go -target amd64 -cc clang -cflags "-O2 -g -Wall" grpcTrace ../../../bpf/grpc_trace.c

// gRPC 심볼 이름 (google.golang.org/grpc 패키지)
const (
	symLoopyWriterWriteHeader     = "google.golang.org/grpc/internal/transport.(*loopyWriter).writeHeader"
	symHttp2ClientOperateHeaders  = "google.golang.org/grpc/internal/transport.(*http2Client).operateHeaders"
	symHttp2ServerOperateHeaders  = "google.golang.org/grpc/internal/transport.(*http2Server).operateHeaders"
)

// GRPCLoader는 grpc_trace.c BPF 프로그램을 로드하고 uprobe 링크를 관리한다.
type GRPCLoader struct {
	objs     grpcTraceObjects
	links    []link.Link
	mu       sync.Mutex
	seenGRPC map[string]bool // 이미 처리한 바이너리 경로
}

// NewGRPCLoader는 grpc_trace.c BPF 프로그램을 로드하고, sharedEvents ring buffer를 공유한다.
func NewGRPCLoader(sharedEvents *ciliumebpf.Map) (*GRPCLoader, error) {
	opts := &ciliumebpf.CollectionOptions{
		MapReplacements: map[string]*ciliumebpf.Map{
			"events": sharedEvents,
		},
	}

	l := &GRPCLoader{
		seenGRPC: make(map[string]bool),
	}

	if err := loadGrpcTraceObjects(&l.objs, opts); err != nil {
		return nil, fmt.Errorf("loading gRPC BPF objects: %w", err)
	}

	return l, nil
}

// AttachGRPC는 세 gRPC 함수에 uprobe를 부착한다.
// 오프셋은 findGRPCOffsets()로 얻은 파일 오프셋이다.
func (g *GRPCLoader) AttachGRPC(exePath string, writeHeaderOff, clientOperateOff, serverOperateOff uint64) error {
	g.mu.Lock()
	defer g.mu.Unlock()

	ex, err := link.OpenExecutable(exePath)
	if err != nil {
		return fmt.Errorf("open %s: %w", exePath, err)
	}

	var newLinks []link.Link
	rollback := func() {
		for _, l := range newLinks {
			l.Close()
		}
	}

	wh, err := ex.Uprobe("", g.objs.ProbeLoopyWriterWriteHeader,
		&link.UprobeOptions{Address: writeHeaderOff})
	if err != nil {
		return fmt.Errorf("uprobe loopyWriter.writeHeader (off=0x%x): %w", writeHeaderOff, err)
	}
	newLinks = append(newLinks, wh)

	co, err := ex.Uprobe("", g.objs.ProbeHttp2ClientOperateHeaders,
		&link.UprobeOptions{Address: clientOperateOff})
	if err != nil {
		rollback()
		return fmt.Errorf("uprobe http2Client.operateHeaders (off=0x%x): %w", clientOperateOff, err)
	}
	newLinks = append(newLinks, co)

	so, err := ex.Uprobe("", g.objs.ProbeHttp2ServerOperateHeaders,
		&link.UprobeOptions{Address: serverOperateOff})
	if err != nil {
		rollback()
		return fmt.Errorf("uprobe http2Server.operateHeaders (off=0x%x): %w", serverOperateOff, err)
	}
	newLinks = append(newLinks, so)

	g.links = append(g.links, newLinks...)
	log.Printf("[GRPC] attached gRPC uprobe: %s (writeHeader=0x%x clientOp=0x%x serverOp=0x%x)",
		exePath, writeHeaderOff, clientOperateOff, serverOperateOff)
	return nil
}

// isSeen reports whether exePath has already been processed.
func (g *GRPCLoader) isSeen(exePath string) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	return g.seenGRPC[exePath]
}

// markSeen marks exePath as processed.
func (g *GRPCLoader) markSeen(exePath string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.seenGRPC[exePath] = true
}

// Close releases all uprobe links and BPF objects.
func (g *GRPCLoader) Close() {
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, lnk := range g.links {
		lnk.Close()
	}
	g.objs.Close()
}

// ─── GRPCScanner ─────────────────────────────────────────────────

// GRPCScanner는 주기적으로 /proc를 순회해 Go gRPC 바이너리에 uprobe를 부착한다.
type GRPCScanner struct {
	loader   *GRPCLoader
	interval time.Duration
	stopCh   chan struct{}
}

// NewGRPCScanner는 interval 주기로 스캔하는 GRPCScanner를 반환한다.
func NewGRPCScanner(l *GRPCLoader, interval time.Duration) *GRPCScanner {
	return &GRPCScanner{
		loader:   l,
		interval: interval,
		stopCh:   make(chan struct{}),
	}
}

// Start launches the background scan goroutine (non-blocking).
func (s *GRPCScanner) Start() {
	go s.run()
}

// Stop signals the background goroutine to exit.
func (s *GRPCScanner) Stop() {
	close(s.stopCh)
}

func (s *GRPCScanner) run() {
	s.scan()
	ticker := time.NewTicker(s.interval)
	defer ticker.Stop()
	for {
		select {
		case <-ticker.C:
			s.scan()
		case <-s.stopCh:
			return
		}
	}
}

func (s *GRPCScanner) scan() {
	entries, err := os.ReadDir("/proc")
	if err != nil {
		return
	}
	selfPID := fmt.Sprintf("%d", os.Getpid())
	for _, e := range entries {
		if !isNumericDir(e.Name()) {
			continue
		}
		if e.Name() == selfPID {
			continue
		}
		s.scanExeForGRPC(e.Name())
	}
}

// scanExeForGRPC reads /proc/<pid>/exe and attempts ELF symbol lookup for
// Go gRPC transport functions.
func (s *GRPCScanner) scanExeForGRPC(pid string) {
	exePath, err := os.Readlink("/proc/" + pid + "/exe")
	if err != nil {
		return
	}

	if s.loader.isSeen(exePath) {
		return
	}

	// Mark as seen immediately so failed binaries are not retried.
	s.loader.markSeen(exePath)

	writeHeaderOff, clientOperateOff, serverOperateOff, err := findGRPCOffsets(exePath)
	if err != nil {
		// Not a Go binary with gRPC, or stripped — skip silently.
		return
	}

	if err := s.loader.AttachGRPC(exePath, writeHeaderOff, clientOperateOff, serverOperateOff); err != nil {
		log.Printf("[GRPC] AttachGRPC %s: %v", exePath, err)
	}
}

// ─── ELF symbol helpers ──────────────────────────────────────────

// findGRPCOffsets opens a Go ELF binary and returns file offsets for the
// three gRPC transport functions used by grpc_trace.c.
func findGRPCOffsets(path string) (writeHeaderOff, clientOperateOff, serverOperateOff uint64, err error) {
	f, err := elf.Open(path)
	if err != nil {
		return 0, 0, 0, err
	}
	defer f.Close()

	syms, err := f.Symbols()
	if err != nil {
		return 0, 0, 0, fmt.Errorf("no symbol table in %s: %w", path, err)
	}

	var writeHeaderVA, clientOperateVA, serverOperateVA uint64
	for _, sym := range syms {
		switch sym.Name {
		case symLoopyWriterWriteHeader:
			writeHeaderVA = sym.Value
		case symHttp2ClientOperateHeaders:
			clientOperateVA = sym.Value
		case symHttp2ServerOperateHeaders:
			serverOperateVA = sym.Value
		}
		if writeHeaderVA != 0 && clientOperateVA != 0 && serverOperateVA != 0 {
			break
		}
	}

	if writeHeaderVA == 0 || clientOperateVA == 0 || serverOperateVA == 0 {
		return 0, 0, 0, fmt.Errorf("gRPC transport symbols not found in %s", path)
	}

	writeHeaderOff, err = vaToFileOffset(f, writeHeaderVA)
	if err != nil {
		return 0, 0, 0, fmt.Errorf("writeHeader VA 0x%x → file offset: %w", writeHeaderVA, err)
	}
	clientOperateOff, err = vaToFileOffset(f, clientOperateVA)
	if err != nil {
		return 0, 0, 0, fmt.Errorf("clientOperate VA 0x%x → file offset: %w", clientOperateVA, err)
	}
	serverOperateOff, err = vaToFileOffset(f, serverOperateVA)
	if err != nil {
		return 0, 0, 0, fmt.Errorf("serverOperate VA 0x%x → file offset: %w", serverOperateVA, err)
	}

	return writeHeaderOff, clientOperateOff, serverOperateOff, nil
}
