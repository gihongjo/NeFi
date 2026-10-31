# nefi 구조와 작동 원리

이 문서는 현재 MVP 구현 기준으로 nefi의 코드 구조, Kubernetes 배포 형태, 이벤트 수집부터 UI 표시까지의 런타임 흐름을 정리한다.

## 목표와 범위

nefi의 목표는 Kubernetes 클러스터 안의 모든 application namespace에 대해 서비스 간 네트워크 관계를 시각화하는 것이다. 이를 위해 애플리케이션 코드 수정, 사이드카 주입, Pod 재시작 없이 노드 단위 agent가 eBPF로 네트워크 이벤트를 관측하고, server가 이를 topology와 metric으로 집계한다.

현재 기본 정책은 다음과 같다.

- 기본 관측 범위는 `all-app-namespaces`다.
- `kube-system`, `kube-public`, `kube-node-lease`, `nefi`, `calico-system`, `tigera-operator`는 기본 제외한다.
- `calico*`, `kubelet`, `containerd*`, `kube-proxy`, `coredns` 같은 핵심 프로세스는 기본 deny한다.
- HTTP/gRPC semantic metric은 수집하지만, gRPC uprobe는 opt-in workload에만 붙인다.
- OpenSSL/Go TLS uprobe는 Kubernetes manifest에서 기본 비활성화 상태다. 켜더라도 `nefi.io/tls-uprobe=enabled` 또는 명시 target이 있는 workload만 TLS 전용 BPF PID/cgroup map을 통과한다. OpenSSL HTTP/1.x, HTTP/2 gRPC, Redis, PostgreSQL, MySQL은 `SSL_set_fd`, 같은 스레드의 socket-specific custom BIO syscall, 또는 fork 상속/PID 미등록 cgroup 허용 process의 단일 connected socket으로 fd를 복원한 경우에만 metadata-only canary 경로로 처리하며, 현재 MVP의 기본 topology metric 경로에는 포함되지 않는다. Go TLS 평문은 fd를 안전하게 연결할 수 없어 semantic 전송하지 않는다. custom BIO의 live evidence는 IPv4 client까지다.
- HTTP/HTTP2/gRPC semantic metadata는 agent가 구조화 필드로 생성한다. raw payload는 agent/server 경계를 통과하지 않으며 server collector에는 payload parser가 없다.

## 전체 구조

```
Application process
  |
  | syscall tracepoint / optional uprobe
  v
eBPF programs
  - source/bpf/nefi_trace.c
  - source/bpf/grpc_trace.c
  - source/bpf/ssl_trace.c
  |
  | shared ring buffer + event_stats
  v
nefi-agent DaemonSet
  - BPF loader
  - K8s PID/IP resolver
  - trace policy and PID allowlist
  - gRPC sender
  - TCP connection hint scanner
  - agent telemetry
  |
  | CollectorService.SendEvents client stream
  v
nefi-server Deployment
  - collector
  - in-memory event store
  - TCP hint connstore
  - sliding-window aggregator
  - WebSocket hub
  - REST API
  |
  | HTTP / WebSocket
  v
Web UI
  - Dashboard
  - Topology
  - Latency
  - Settings
```

## 저장소 구성

| 경로 | 역할 |
| --- | --- |
| `source/cmd/nefi-agent` | agent 진입점. 설정 파싱, BPF 로더 초기화, K8s resolver, 정책 적용, 이벤트 루프, telemetry와 connection hint 전송을 담당한다. |
| `source/cmd/nefi-server` | server 진입점. gRPC collector와 HTTP/API/UI 서버를 실행한다. |
| `source/bpf/nefi_trace.c` | syscall tracepoint 기반 socket I/O 캡처. `connect`, `accept`, `read`, `write`, `sendto`, `sendmsg`, `recvfrom`, `recvmsg`, `writev`, `readv`, `close`와 short-lived child 보강용 `sched_process_fork/exit`을 추적한다. |
| `source/bpf/grpc_trace.c` | Go gRPC HTTP/2 header uprobe. Go gRPC 내부 함수에서 이미 디코딩된 `:path`, `grpc-status` 헤더를 캡처한다. |
| `source/bpf/ssl_trace.c` | OpenSSL/Go TLS plaintext uprobe. OpenSSL은 `SSL_set_fd`/`SSL_free`, `SSL_set0_rbio`/`SSL_set0_wbio`, socket-specific custom BIO syscall과 fork/exit lifecycle로 `SSL* -> fd`를 추적한다. fork 상속 또는 PID 미등록 cgroup 허용 process만 단일 connected socket fallback을 쓸 수 있고 두 번째 fd에서는 fail-closed하며, 현재 manifest 기본값에서는 꺼져 있다. custom BIO live evidence는 IPv4 client까지다. |
| `source/internal/model` | BPF C 구조체와 Go 구조체가 공유하는 이벤트 레이아웃과 endpoint kind 상수를 정의한다. |
| `source/internal/semantic/*parse` | HTTP/gRPC/DNS/Redis/SQL/Kafka/AMQP/NATS/MongoDB/Cassandra CQL payload에서 metadata-only semantic summary를 추출하는 parser들이다. |
| `source/internal/agent/ebpf` | bpf2go 생성물, BPF object 로딩, tracepoint/uprobe attach, ring buffer read, attach 상태 추적을 담당한다. |
| `source/internal/agent/k8s` | host PID와 remote IP를 Kubernetes Pod, Service, Node로 해석한다. |
| `source/internal/agent/policy` | namespace/process 기반 trace 허용 정책을 평가한다. |
| `source/internal/agent/grpc` | agent에서 server로 `TraceEvent`를 client-streaming gRPC로 전송한다. agent-side semantic metadata만 구조화 필드로 전달하고 captured payload는 전송하지 않는다. |
| `source/internal/server/app` | server 컴포넌트 조립과 생명주기 관리. |
| `source/internal/server/collector` | agent stream 수신, 구조화 metadata sanitation, gRPC peer 보정, legacy payload 폐기, store 기록을 담당한다. |
| `source/internal/server/store` | server의 단일 event source 인터페이스. |
| `source/internal/server/store/memory` | 인메모리 ring buffer store 구현. |
| `source/internal/server/connstore` | TCP-only connection hint edge를 TTL 기반으로 유지한다. |
| `source/internal/server/aggregator` | semantic response event를 1초 bucket과 최대 5분 window로 집계한다. |
| `source/internal/server/k8s` | Pod/Service와 ReplicaSet ownerReference를 읽어 service backend와 workload identity metadata를 제공한다. |
| `source/internal/workload` | Kubernetes client에 직접 의존하지 않는 workload identity와 resolver 인터페이스를 정의한다. |
| `source/internal/server/api` | `/api/v1/*` REST API와 topology 응답 모델을 제공한다. |
| `source/internal/server/hub` | `/ws` WebSocket. 최근 event history와 1초 단위 stats를 브라우저로 push한다. |
| `source/ui/src` | Svelte UI 원본. Dashboard, Topology, Latency, Settings 화면을 구성한다. |
| `web` | server binary에 embed되는 UI 빌드 결과와 fallback HTML. |
| `source/proto/nefi/v1` | agent-server 간 gRPC contract. |
| `support/deploy/base` | Kustomize base manifest. |
| `support/deploy/overlays/canary` | 1대 노드 canary 배포 overlay. |
| `support/deploy/overlays/prod` | 전체 schedulable worker node 배포 overlay. |
| `support/scripts/ci`, `support/scripts/release` | 배포 검증, smoke/overhead/soak, release gate 자동화. |

## Kubernetes 배포 모델

### nefi-agent

`nefi-agent`는 DaemonSet으로 실행된다. 노드의 프로세스와 socket을 관측해야 하므로 다음 권한과 설정이 필요하다.

- `hostPID: true`
- `hostNetwork: true`
- `privileged: true`
- `/sys/kernel/debug`, `/sys/fs/bpf`, `/lib/modules`, `/usr/src` hostPath mount
- Pod, Service, Node list 권한

agent ConfigMap의 주요 값:

```yaml
trace_scope: all-app-namespaces
exclude_namespaces: kube-system,kube-public,kube-node-lease,nefi,calico-system,tigera-operator
deny_processes: calico*,kubelet,containerd,containerd-shim*,dockerd,etcd,kube-proxy,coredns,kube-apiserver,kube-controller-manager,kube-scheduler
allowed_pid_refresh_interval: 10s
grpc_uprobe_scan_interval: 5s
conn_scan_interval: 30s
sender_queue_size: "512"
go_memory_limit_percent: "70"
enable_grpc_uprobe: "true"
grpc_uprobe_targets: ""
```

`grpc_uprobe_targets`가 빈 값이면 `nefi.io/grpc-uprobe=true` 또는 `nefi.io/grpc-uprobe=enabled` annotation/label이 있는 workload만 gRPC uprobe 대상이 된다.

### nefi-server

`nefi-server`는 Deployment 1 replica로 실행된다.

- gRPC collector: `:9090`
- HTTP/API/UI/WebSocket: `:8080`
- Pod, Service, ReplicaSet list/watch 권한

server ConfigMap의 주요 값:

```yaml
store_capacity: "10000"
conn_hint_ttl: 90s
```

server Pod는 두 개의 ClusterIP Service로 분리해 노출한다. `nefi-server`는 HTTP/API/UI/WebSocket `8080`만 제공하고, `nefi-collector`는 agent write 경로인 gRPC collector `9090`만 제공한다. agent는 `nefi-collector.nefi.svc.cluster.local:9090`로 gRPC stream을 연결한다.

server의 Kubernetes metadata lister가 활성화되면 같은 ownerReference resolver가 topology API, semantic edge aggregator, TCP hint connstore에 함께 주입된다. 이 경로가 활성화된 경우 Deployment Pod는 ReplicaSet owner chain을 따라 Deployment 이름으로 집계되고, Job/StatefulSet/DaemonSet/standalone Pod는 Pod ownerReference 또는 Pod 이름을 기준으로 집계된다.

### overlay

MVP 운영 경로는 Kustomize overlay다.

- canary overlay: `nefi-agent=enabled` nodeSelector를 유지해 agent를 1대 노드에만 배포한다.
- prod overlay: canary nodeSelector를 제거해 전체 schedulable worker node로 확장한다.

배포 전후 검증 기준은 `support/docs/deployment.ko.md`, `support/docs/operational-safety.ko.md`, `support/docs/release-readiness.ko.md`를 따른다.

## 이벤트 수집 흐름

### 1. BPF 프로그램 로딩

agent 시작 시 `source/internal/agent/ebpf.New()`가 `source/bpf/nefi_trace.c`에서 생성된 BPF object를 로드하고 syscall tracepoint에 attach한다.

주요 BPF map:

- `events`: 4 MB ring buffer. 모든 tracepoint/uprobe 이벤트가 이곳으로 들어온다.
- `event_stats`: BPF 제출 수와 ringbuf reserve 실패 수를 저장하는 per-CPU array.
- `allowed_pids`: agent가 주기적으로 갱신하는 host PID allowlist.
- `allowed_cgroups`: short-lived process gap을 줄이기 위한 cgroup allowlist. cgroup v1/hybrid 환경에서는 fork 상속 보강이 주 역할을 한다.
- `socket_fds`: socket으로 확인된 `(pid, fd)` 목록.
- `conn_info`: `(pid, fd)`별 address family, 16-byte remote address, legacy IPv4, port. BPF/Go 공유 값은 24 bytes다.
- `conn_state`: HTTP/2 등 stateful protocol 감지를 위한 연결 상태.
- `protocol_enable_mask`: main tracepoint BPF에서 submit할 protocol bitmask. 기본 protocol은 켜고, SQL/Kafka/AMQP/NATS/MongoDB/Cassandra CQL은 canary flag가 켜진 경우에만 포함한다.

`source/bpf/nefi_trace.c`, `source/bpf/grpc_trace.c`, `source/bpf/ssl_trace.c`는 모두 같은 `data_event_t` 레이아웃을 사용한다. Go 쪽 `source/internal/model.DataEvent`와 C 쪽 `data_event_t`는 4160 bytes packed layout이 정확히 일치해야 한다. 기존 IPv4 `remote_ip` offset은 유지하고, 뒤에 `remote_family`와 16-byte `remote_addr`를 추가해 additive API migration과 BPF ring buffer ABI를 함께 유지한다.

### 2. PID allowlist와 trace policy

agent는 Kubernetes resolver를 먼저 초기화한 뒤, host PID를 Kubernetes Pod로 해석한다.

PID 해석 흐름:

1. `/proc/<pid>/cgroup`에서 Pod UID를 파싱한다.
2. in-cluster Kubernetes API로 현재 노드의 Pod 목록을 가져온다.
3. Pod UID -> namespace/pod name으로 매핑한다.
4. cluster-wide Pod `PodIPs`, Service `ClusterIPs`, Node IPv4/IPv6 address map도 주기적으로 갱신한다.

policy 평가 흐름:

1. PID가 Pod로 해석되지 않으면 기본적으로 제외한다.
2. system/CNI namespace면 제외한다.
3. `exclude_namespaces`에 있으면 제외한다.
4. `trace_scope=namespaces`일 때는 `trace_namespaces`에 있는 namespace만 허용한다.
5. deny process pattern에 맞으면 제외한다.

허용된 PID와 cgroup 목록은 기본 10초마다 BPF `allowed_pids`, `allowed_cgroups` map으로 재조정된다. BPF 프로그램은 이벤트를 만들기 전에 이 allowlist를 확인하므로, user-space 이벤트 루프까지 올라오는 불필요한 이벤트를 줄인다. `sched_process_fork`는 이미 허용된 application process의 child PID를 즉시 `allowed_pids`에 상속하고, `sched_process_exit`는 종료 PID를 제거해 shell loop나 curl 같은 짧은 child process 누락을 줄인다.

### 3. syscall tracepoint 이벤트

주요 흐름:

1. `connect`/`accept` 계열 tracepoint에서 IPv4/IPv6 socket fd와 remote endpoint를 기록한다. `accept(..., NULL, ...)`처럼 sockaddr가 없는 경우에는 `/proc/<pid>/net/tcp{,6}` scanner가 보강한다.
2. `write`/`read`/`sendto`/`sendmsg`/`recvfrom`/`recvmsg`/`writev`/`readv` 계열 tracepoint에서 socket payload를 최대 4096 bytes 캡처한다.
3. protocol heuristic으로 HTTP/1.x, HTTP/2/gRPC, DNS, Redis, SQL, Kafka, AMQP, NATS, MongoDB, Cassandra CQL 등 Pixie-compatible protocol number를 부여한다.
4. `close`에서 socket 관련 map 상태를 정리한다.
5. ring buffer에 `data_event_t`를 제출한다.

agent 이벤트 루프는 protocol registry를 기준으로 server 전송 대상을 결정한다. HTTP/1.x, HTTP/2/gRPC, DNS, Redis, Go gRPC header는 기본 경로에 포함된다. PostgreSQL/MySQL, Kafka, AMQP, NATS, MongoDB, Cassandra CQL은 각각의 `enable_*_semantic` flag가 켜진 agent에서만 user-space filter와 BPF `protocol_enable_mask`에 포함된다. TLS는 main syscall BPF 기본 mask에 포함하지 않으며, OpenSSL/Go TLS uprobe를 명시적으로 켠 canary 경로에서만 별도로 평가한다. TLS scanner와 별도 `allowed_pids`, `allowed_cgroups` BPF map은 `nefi.io/tls-uprobe` metadata 또는 `--tls-uprobe-targets` allowlist를 함께 적용한다. `sched_process_fork`는 허용 parent의 짧은 child PID를 즉시 상속하고 별도 marker로 구분하며, `sched_process_exit`에서 정리한다. scanner는 fork-heavy server의 `/proc/<pid>/root` alias가 같은 libssl object를 가리킬 때 device/inode 기준으로 uprobe set을 한 번만 붙인다. OpenSSL HTTP/1.x, HTTP/2 gRPC, Redis, PostgreSQL은 `SSL_set_fd`, 같은 스레드의 socket-specific custom BIO syscall, 또는 fork 상속/PID 미등록 cgroup 허용 process에서 정확히 하나만 관측된 connected socket으로 fd가 복원된 이벤트만 connection-safe correlation 대상으로 삼는다. 두 번째 socket이 보이면 해당 process fallback은 모호 상태로 고정하고, scanner가 직접 등록한 장기 실행 PID에는 이 추론을 적용하지 않는다. fallback은 8192-entry LRU로 제한한다. HTTP/2 gRPC request/response cache는 fd와 stream id를 포함하고 frame/HPACK parser는 connection direction별로 분리한다. parser는 분할 preface/frame과 HEADERS/CONTINUATION을 재조립하되 frame payload와 header block 각각 16KiB, 최대 1024개 connection-direction, TTL 30초로 제한하고 truncated capture나 한도 초과 입력에서 상태를 폐기한다. TLS HTTP/2 state는 connection preface를 확인한 fd에서만 양방향으로 공유하고, PostgreSQL Startup/Auth처럼 아직 protocol이 확정되지 않은 frame은 HPACK state를 만들지 않는다. Redis TLS request는 plaintext Redis와 같은 bounded connection cache에만 남고 반대 방향 response가 완료되어야 전송되며, RESP로 판정한 frame은 HPACK cache를 생성하지 않는다. PostgreSQL TLS도 plaintext SQL parser와 bounded pending cache를 재사용하고, TLS BPF의 direction placeholder와 무관하게 strict frontend/backend frame parser와 반대 방향 response를 근거로 완료한다. TLS SQL correlation key에는 semantic protocol을 포함해 이후 MySQL TLS와 상태가 충돌하지 않게 한다. client response endpoint는 dual-stack `connect` 기반 TLS 전용 bounded cache를, server response endpoint는 main BPF와 공유한 accept `conn_info`를 사용한다. fd가 없거나 지원하지 않는 TLS 평문은 agent에서 버린다. 다만 opt-in protocol frame 중 semantic metadata가 만들어지지 않은 control/state-only frame은 agent 내부 correlation cache 갱신에만 사용하고 server/store/API/WebSocket으로 보내지 않는다. OpenSSL custom BIO의 live canary evidence는 아직 IPv4 client에 한정한다.

HTTP/1.x, HTTP/2/gRPC, Go gRPC header와 DNS/Redis 이후 non-HTTP protocol은 agent에서 semantic metadata로 승격한 뒤 구조화 필드로 전송한다. raw payload 전송 경로는 존재하지 않는다. TLS uprobe 이벤트는 현재 기본 topology metric 경로가 아니며, OpenSSL canary도 HTTP method/path/status/latency, gRPC path/status/stream/latency, Redis command/redacted key shape/status/latency 또는 PostgreSQL/MySQL operation/query fingerprint/capped table/status/latency metadata만 전송한다. 나머지 TLS 위 DB/queue와 Go TLS는 connection-safe fd 연결과 protocol별 검증 뒤 별도 단계에서 다룬다.

MySQL TLS도 plaintext MySQL parser와 protocol별로 분리한 bounded SQL cache를 재사용한다.
attach 전에 성립한 장기 TLS 연결은 `SSL_set_fd`를 놓치고 안전한 fd 근거도 얻지 못하면
semantic을 수집하지 못할 수 있다. MySQL canary runner는 attach 확인 뒤 target/control의
demo client 두 개만 재연결한다. 운영 application을 자동 재시작하지 않으며, 해당 연결의
semantic이 없더라도 독립적인 TCP hint 관측은 유지한다. sender는 BPF event의 canonical
주소에서 `remote_addr`와 legacy `remote_ip`를 함께 생성하므로 IPv4-mapped IPv6도 IPv4
compatibility 값이 일치하고 native IPv6는 legacy 0을 유지한다.

### 4. gRPC semantic uprobe

Go gRPC method/status/latency를 얻기 위해 `source/bpf/grpc_trace.c`가 Go gRPC 내부 함수에 uprobe를 붙인다.

대상 함수:

- `google.golang.org/grpc/internal/transport.(*loopyWriter).writeHeader`
- `google.golang.org/grpc/internal/transport.(*http2Client).operateHeaders`
- `google.golang.org/grpc/internal/transport.(*http2Server).operateHeaders`

attach 절차:

1. `GRPCScanner`가 기본 5초마다 `/proc`을 스캔한다. 이 주기는 `grpc_uprobe_scan_interval` / `--grpc-uprobe-scan-interval`로 조정한다.
2. PID filter로 허용된 opt-in workload만 남긴다.
3. Go build info에서 `google.golang.org/grpc` 의존성을 확인한다.
4. ELF symbol table에서 함수 주소를 찾고 파일 오프셋으로 변환한다.
5. 세 uprobe를 attach한다.

이 uprobe는 HPACK을 직접 디코딩하지 않는다. Go runtime 안에서 이미 디코딩된 header field를 읽어 `name\0value\0` payload로 보낸다.

gRPC header 이벤트의 특징:

- `protocol = 14`
- `fd = HTTP/2 stream_id`
- `direction = 0`이면 header send
- `direction = 1`이면 header receive
- `msg = "name\0value\0"`

remote endpoint는 uprobe context에서 직접 알 수 없다. agent는 HTTP/2 socket 이벤트와 TCP connection hint에서 `(pid, stream_id)` 또는 `(pid, single remote)` cache를 만들고, gRPC header 이벤트에 remote 정보를 보강한다. 같은 agent-side semantic enricher가 `:path`와 `grpc-status`를 같은 stream id로 매칭해 latency를 계산한다.

### 5. TCP connection hint

semantic request/response 이벤트가 아직 없어도 topology edge를 보여주기 위해 agent는 기본 30초마다 established socket을 스캔한다. 이 주기는 `conn_scan_interval` / `--conn-scan-interval`로 조정한다.

흐름:

1. 허용 PID의 socket fd를 조회한다.
2. remote IP를 Pod, Service, Node 또는 외부 IP로 해석한다.
3. local/remote port와 Service 여부로 방향을 추론한다.
4. payload 없는 `is_conn_hint=true` 이벤트를 server로 보낸다.
5. server `connstore`가 기본 90초 TTL로 edge를 유지한다. 이 TTL은 `conn_hint_ttl` / `--conn-hint-ttl`로 조정한다.

connection hint는 `tcp_hint` edge로 표시되며, method/status/latency 같은 semantic metric은 없다.

### 6. agent telemetry

agent는 10초마다 telemetry message를 보낸다.

주요 필드:

- user-space event read/filter/enqueue/drop/send count
- connection hint enqueue/drop/send count
- telemetry enqueue/drop/send count
- resolver 마지막 성공/실패 상태
- BPF event submitted/reserve failed count
- gRPC uprobe attached/failed/retry_pending count, failure reason summary, target status summary

server는 telemetry-only message를 store에 넣지 않고 agent 상태 registry에 기록한다. UI의 agent status와 `make demo-overhead`, `make demo-soak` 검증이 이 값을 사용한다.

## agent에서 server로 전송되는 데이터

agent는 `source/proto/nefi/v1/collector.proto`의 `NefiCollector.SendEvents` client-streaming RPC를 사용한다.

전송 단위는 `TraceEvent`다.

주요 필드:

- 기본 이벤트: timestamp, pid, fd, size, direction, protocol, msg type, comm
- local endpoint: namespace, pod_name, node_name
- remote endpoint: canonical IPv4/IPv6 `remote_addr`, compatibility용 IPv4 `remote_ip`, remote_port, remote_ns, remote_pod, remote_kind
- payload: legacy wire compatibility 필드. agent sender는 설정하지 않고 collector는 수신 즉시 폐기
- HTTP metadata: agent-side semantic enricher가 구조화 필드로 채움
- gRPC metadata: agent-side semantic enricher가 구조화 필드로 채움
- connection hint: `is_conn_hint`, `conn_direction`
- telemetry: `agent_telemetry`

agent sender는 기본 내부 queue 512개를 사용한다. `sender_queue_size` / `--sender-queue-size`로 조정할 수 있다. queue가 가득 차면 capture loop를 막지 않고 이벤트를 drop한다. server 연결이 끊기면 최대 30초 exponential backoff로 재연결한다. Go runtime soft memory limit은 container memory limit의 기본 70%로 설정해 BPF/native memory 여유를 남기며, 5분 주기의 `[memory]` 로그로 heap과 GC 추세를 확인한다.

## server 처리 흐름

### 1. app 조립

`source/internal/server/app.New()`는 server 컴포넌트를 조립한다.

생성 순서:

1. server metrics counter
2. memory store
3. TCP hint connstore
4. agent registry
5. aggregator
6. WebSocket hub
7. optional Kubernetes pod/service lister
8. gRPC collector
9. Gin HTTP router와 API/UI route

server 종료 시에는 gRPC, HTTP, hub, aggregator, store 순서로 정리한다.

### 2. collector

collector는 agent stream에서 메시지를 읽고 종류별로 처리한다.

- telemetry message: agent registry에만 기록한다.
- connection hint: connstore에 기록하고 store에는 넣지 않는다.
- trace event: legacy `Payload` wire field를 즉시 비우고 path와 protocol metadata를 sanitation한 뒤 memory store에 넣는다.
- gRPC response: client-side 구조화 request metadata에서 확인한 remote workload를 bounded TTL peer cache로 보강한다. 같은 server workload/stream key가 여러 client에 대응하면 모호한 값으로 보고 보강하지 않는다.

HTTP, HTTP/2, gRPC payload parsing과 request/response correlation은 모두 agent에서 끝난다. collector에는 HTTP parser, HPACK decoder, payload fallback cache가 없다. 따라서 구버전 또는 제3자 sender가 legacy `Payload` 필드를 채워도 metadata로 승격되지 않으며 REST `/events`와 WebSocket history에도 노출되지 않는다. stdout payload dump인 `--log-payload=true`는 agent 로컬 기능이고 별도 `NEFI_UNSAFE_ALLOW_LOG_PAYLOAD=1` guard가 있어야 agent가 시작된다.

### 3. memory store

memory store는 최근 이벤트를 ring buffer로 보관하고, subscriber에게 non-blocking으로 전파한다.

- 기본 capacity: 10000 events, `store_capacity` / `--capacity`로 조정
- subscriber channel size: 256
- store가 가득 차면 오래된 이벤트를 덮어쓴다.
- subscriber가 느리면 backpressure 없이 drop하고 `store_subscriber_drops`를 증가시킨다.

현재 MVP에서는 영구 저장소가 없다. server 재시작 시 history와 집계 상태는 초기화된다.

### 4. aggregator

aggregator는 store를 구독하고 semantic response event를 집계한다. HTTP/gRPC는 legacy 전용 필드도 지원하고, DNS/Redis/SQL/Kafka/AMQP/NATS/MongoDB/Cassandra CQL은 generic semantic metadata를 사용한다.

- bucket 단위: 1초
- 최대 window: 300초
- 기본 WebSocket stats window: 60초
- endpoint stat: namespace, workload, pod, protocol, operation/resource, total, success, error, avg latency
- edge stat: src, dst, total, success, error, protocol counts, protocol/operation/resource key set
- edge별 protocol/operation/resource key cap: 64개 (`model.SemanticOperationResourceKeyLimit`)
- K8s metadata resolver가 있으면 endpoint stat의 `workload_name`과 edge endpoint ID는 ownerReference 기반 workload identity를 우선 사용하고, resolver가 없으면 기존 Pod 이름 heuristic fallback을 사용한다.

요청 이벤트는 아직 status와 latency가 확정되지 않았기 때문에 집계에서 제외한다. response 이벤트가 들어올 때 성공률과 latency가 계산된다.

### 5. connstore

connstore는 TCP connection hint edge를 유지한다.

- TTL: 기본 90초, `conn_hint_ttl` / `--conn-hint-ttl`로 조정
- semantic metric 없음
- topology에서 `kind=tcp_hint`, `observed_by=conn_hint`, `protocols=["tcp"]`로 표시된다.

semantic edge와 같은 src/dst의 hint가 동시에 있으면 topology 응답에서 `observed_by=both`, `observation_sources=["metrics","conn_hint"]`로 병합된다.

### 6. WebSocket hub

`GET /ws`는 WebSocket 연결을 제공한다.

동작:

- 연결 직후 최근 100개 event history를 먼저 전송한다.
- 이후 store event를 실시간 전송한다.
- aggregator 60초 window stats를 1초마다 전송한다.
- `websocket_max_clients` / `--websocket-max-clients`가 0보다 크면 동시 client 수가 상한에 도달한 새 연결은 upgrade 전에 503으로 거절한다. 기본값 0은 기존처럼 무제한이다.
- 느린 client는 hub queue에서 drop되며 `hub_client_drops`가 증가한다.

Dashboard는 `window=60`일 때 WebSocket stats를 사용하고, 다른 window에서는 REST polling을 사용한다.

## REST API

주요 API:

| endpoint | 역할 |
| --- | --- |
| `GET /healthz` | server liveness probe |
| `GET /api/v1/stats?window=60` | endpoint 단위 semantic protocol sliding-window metric |
| `GET /api/v1/events?limit=100&namespace=default` | 최근 event history |
| `GET /api/v1/topology?limit=5000&namespace=default&window=300` | topology node/edge 응답 |
| `GET /api/v1/topology/edge/latency?src=...&dst=...&window=300` | 특정 edge latency P50/P95/P99, method summary, timeseries |
| `GET /api/v1/namespaces` | metrics, hint, service backend, K8s metadata에서 발견한 namespace 목록 |
| `GET /api/v1/agents` | agent 연결 상태와 telemetry |

## topology 모델

지원 edge 조합과 검증 기준은 [topology-edge-matrix.ko.md](topology-edge-matrix.ko.md)에 고정한다.

### node type

현재 topology node type:

- `workload`: Kubernetes ownerReference 기반 workload endpoint. resolver가 없으면 Pod 이름 heuristic fallback을 사용한다.
- `service`: Kubernetes Service ClusterIP endpoint
- `node`: Kubernetes node endpoint. ID 형식은 `node/<node-name>`
- `loopback`: loopback IP endpoint
- `external_ip`: Kubernetes 객체로 해석되지 않은 외부 IP
- `external`: 기타 외부 endpoint

`workload` node는 Kubernetes ownerReference resolver가 kind를 확인한 경우 `workload_kind`를 함께 노출한다. 값은 `Deployment`, `StatefulSet`, `DaemonSet`, `Job`, `Pod` 같은 Kubernetes owner kind이며, resolver가 없거나 fallback만 사용한 경우 생략될 수 있다.

hostNetwork Pod의 PodIP는 node IP와 같을 수 있다. resolver는 remote IP lookup에서 hostNetwork PodIP를 제외해 node traffic이 임의의 infra Pod edge로 오인되지 않도록 한다.

### edge kind

topology edge는 세 출처를 합쳐 만든다.

| kind | 출처 | 의미 |
| --- | --- | --- |
| `traffic_metric` | aggregator | semantic response event에서 나온 metric edge |
| `tcp_hint` | connstore | established socket scan으로 확인한 TCP-only edge |
| `service_backend` | server K8s lister | 관측된 Service와 backend workload 사이의 보조 edge |

edge 응답의 중요한 필드:

- `observed_by`: `metrics`, `conn_hint`, `both`, `service_backend`
- `observation_sources`: edge를 만든 source 목록
- `protocols`: `http`, `grpc`, `dns`, `redis`, `postgresql`, `mysql`, `kafka`, `amqp`, `nats`, `mongodb`, `cassandra`, `tcp`
- `has_semantic_metrics`: method/status/latency metric이 있는지 여부
- `semantic_count`: semantic response count
- `tcp_hint_count`: TCP hint 존재 여부
- `method_count`: edge에서 관측된 protocol/operation/resource key 수. 필드명은 기존 API 호환성을 위해 유지한다.
- `success_rate`, `avg_latency_ms`: semantic metric이 있을 때 의미가 있다.

### 방향 계산

semantic response event에서 edge 방향은 “호출한 쪽 -> 호출받은 쪽”으로 정규화한다.

- response를 로컬 프로세스가 `recv`한 경우: local이 client, remote가 server이므로 `local -> remote`
- response를 로컬 프로세스가 `send`한 경우: remote가 client, local이 server이므로 `remote -> local`

TCP hint는 agent가 `conn_direction`을 보낸다.

- remote가 Service면 `local -> remote`
- local port가 ephemeral이고 remote port가 non-ephemeral이면 `local -> remote`
- remote port가 ephemeral이고 local port가 non-ephemeral이면 `remote -> local`
- 둘 다 애매하면 hint를 버린다.

## UI 작동 방식

UI는 `source/ui/src`의 Svelte 앱이고, 빌드 결과가 `source/web/dist`에 들어가 server binary에 embed된다.

화면별 데이터 경로:

- Dashboard: `/ws` stats 또는 `/api/v1/stats`
- Topology: 10초마다 `/api/v1/topology`
- Latency: `/api/v1/topology`와 `/api/v1/topology/edge/latency`
- Sidebar namespace filter: 30초마다 `/api/v1/namespaces`
- Agent status badge: `/api/v1/agents`

Topology UI는 cytoscape.js와 dagre layout을 사용한다. edge source에 따라 semantic metric, TCP hint, service backend edge를 구분해 표시한다.
Dashboard, Topology, Latency는 같은 UI protocol registry label을 사용한다. Dashboard의 protocol filter는 `/ws` 또는 `/api/v1/stats`의 endpoint metric 행을 좁히고, Topology/Latency의 protocol filter는 topology edge와 edge latency detail query를 좁힌다. 따라서 TCP-only connection hint는 Topology/Latency에서는 edge로 보일 수 있지만 Dashboard endpoint metric table에서는 빈 결과가 될 수 있다. TCP만 선택한 경우에는 semantic latency detail query를 보내지 않고 connection hint 전용 설명 상태를 표시한다.

## 오버헤드 제어 지점

nefi는 다음 방식으로 Kubernetes 클러스터 오버헤드를 줄인다.

- BPF 레벨에서 `allowed_pids` map을 확인해 불필요한 PID 이벤트 생성을 줄인다.
- system/CNI namespace와 핵심 프로세스를 기본 제외한다.
- gRPC uprobe는 opt-in workload에만 attach한다.
- OpenSSL/Go TLS uprobe는 기본 배포에서 꺼져 있다.
- agent sender queue가 가득 차면 capture loop를 막지 않고 drop한다.
- Go runtime은 Downward API로 받은 container memory limit의 기본 70%를 soft limit으로 사용한다. 나머지 30%는 BPF map, native allocation, executable/file mapping과 순간 peak를 위한 headroom이다.
- store/hub subscriber도 non-blocking 전송을 사용한다.
- aggregator는 트래픽 원본 수가 아니라 1초 bucket과 endpoint/edge cardinality에 비례해 메모리를 사용한다.
- TCP hint scanner는 기본 30초 주기로 동작하고 기본 TTL 90초로 edge를 정리한다. 두 값은 운영 ConfigMap에서 canary 기준으로 조정한다.

운영에서 봐야 하는 주요 counter:

- agent: `events_dropped`, `conn_hints_dropped`, `telemetry_dropped`
- BPF: `bpf_main_ringbuf_reserve_failed`, `bpf_grpc_ringbuf_reserve_failed`, `bpf_ssl_ringbuf_reserve_failed`
- gRPC attach: `grpc_uprobe_attached`, `grpc_uprobe_failed`, `grpc_uprobe_retry_pending`, `grpc_uprobe_failure_reasons`, `grpc_uprobe_targets`
- server: `store_subscriber_drops`, `hub_client_drops`

## 현재 구현 한계와 개선 방향

현재 MVP 기준으로 남아 있는 설계상 한계는 다음과 같다.

- HTTP/HTTP2/gRPC semantic metadata는 agent-side에서 생성되며, server collector의 fallback payload parser와 HPACK/connection cache는 제거됐다.
- store가 인메모리이므로 server 재시작 시 history와 집계 상태가 사라진다.
- Go gRPC uprobe는 Go build info와 ELF symbol table에 의존한다. stripped binary 또는 함수 symbol mismatch에서는 attach가 실패하거나 retry pending이 남을 수 있다. agent는 실패를 `stripped_binary`, `symbol_not_found`, `permission_denied`, `file_missing`, `invalid_elf`, `unsupported_runtime`, `attach_failed` 같은 reason으로 분류하고 `/api/v1/agents`에 `namespace/workload` 단위 target status를 노출한다. host `/proc` path는 API에 노출하지 않고 agent 로그에만 남긴다. 방어적으로 server API도 telemetry diagnostic 문자열과 target/reason의 `/proc/<pid>/...` 경로를 `[redacted-proc-path]`로 치환한다.
- HTTP/2 socket parser는 best-effort다. Go gRPC uprobe가 opt-in workload에서 더 정확한 method/status/latency 경로다.
- main syscall BPF와 TCP scanner의 dual-stack endpoint 경로는 IPv4 base smoke와 native IPv6 loopback HTTP smoke를 통과했다. 실제 dual-stack Kubernetes의 Pod/Service/external IPv6 routing은 별도 cluster gate가 남아 있다.
- OpenSSL/Go TLS uprobe는 기본 manifest에서 꺼져 있다. OpenSSL HTTP/1.x와 HTTP/2 gRPC의 `SSL_set_fd` server path, curl/OpenSSL 3.3 custom BIO IPv4 client path, 분할 frame과 HEADERS/CONTINUATION 재조립은 단일 노드 live canary, overhead 비교, 60초 soak를 통과했다. Redis 및 PostgreSQL TLS도 target/control semantic과 latency, control 0건, 원문 미노출, overhead/short soak를 통과했다. MySQL TLS는 2026-10-19 `9253049`에서 attach 후 demo client 재연결 조건으로 같은 gate를 통과했다. 이는 OpenSSL 전체 parity, attach 전 장기 연결의 무중단 관측, 운영 overhead 상한을 의미하지 않는다. 16KiB를 넘는 HTTP/2 frame/header block, 4096-byte BPF capture에서 잘린 TLS chunk, plain `read/write` BIO, 한 process의 여러 socket, 비동기·다중 스레드 BIO, OpenSSL custom BIO IPv6 client, Go TLS와 나머지 TLS 위 DB/queue protocol은 추가 canary와 protocol별 parser 검증 전까지 지원 범위로 보지 않는다.
- API/UI 인증은 아직 없다. 현재는 port-forward 또는 내부 접근을 전제로 하며, 운영 노출 기준은 [security-privacy.ko.md](security-privacy.ko.md)를 따른다.
- server는 단일 replica 인메모리 구조다. 다중 replica나 장기 보관은 post-MVP 저장소 설계가 필요하다.

## 검증 명령

기본 manifest 검증:

```bash
make deploy-verify
```

canary 배포와 검증:

```bash
make deploy-diff-canary
make deploy-canary
make demo-test
make demo-overhead
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
```

prod 확장:

```bash
make deploy-diff-prod
make deploy-prod
make demo-test
make demo-overhead
```

상태 확인 API:

```bash
kubectl port-forward -n nefi svc/nefi-server 18081:8080
curl -s http://127.0.0.1:18081/api/v1/agents | jq .
curl -s http://127.0.0.1:18081/api/v1/topology | jq .
```

운영 중 drop, reserve failure, gRPC attach failure, system/CNI restart 증가가 보이면 prod 확장을 멈추고 `support/docs/troubleshooting.ko.md`와 `support/docs/operational-safety.ko.md` 기준으로 원인을 분리한다.
