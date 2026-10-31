# nefi 개선 후보 발굴 절차

이 문서는 MVP 이후 새 개선 항목을 찾기 위한 작업 문서다. 이미 선택된 항목의 우선순위와 완료 상태는 [improvement-roadmap.ko.md](improvement-roadmap.ko.md)에서 관리하고, 이 문서는 그 로드맵에 새 `IR-XXX` 항목을 올리기 전 어떤 증거를 모아야 하는지 정의한다.

중점 발굴 영역은 두 가지다.

- API/UI/WebSocket/gRPC collector 운영 노출에 대한 threat model 구체화
- agent/server self-metrics 기반 오버헤드 dashboard 또는 summary 개선

## 역할 경계

이 문서는 다음 문서와 역할을 나눈다.

| 문서 | 역할 |
| --- | --- |
| `improvement-roadmap.ko.md` | 확정된 개선 항목의 상태, 우선순위, 완료 기준 관리 |
| `security-privacy.ko.md` | 현재 운영 노출 정책과 민감정보 노출 기준 |
| `operational-safety.ko.md` | 현재 오버헤드 budget, soak, rollback 기준 |
| `architecture-runtime.ko.md` | 현재 런타임 구조와 데이터 흐름 |
| `topology-edge-matrix.ko.md` | topology edge 의미와 기대 조합 |

새 개선 후보는 이 문서로 먼저 발견하고, 증거와 완료 기준이 충분하면 `improvement-roadmap.ko.md`에 등록한다.

## 발굴 입력

개선 후보를 찾을 때는 다음 입력을 함께 본다.

- `/api/v1/topology`, `/api/v1/events`, `/api/v1/agents`, `/ws` 응답 샘플
- `nefi-server` Service의 `8080` HTTP/API/UI/WebSocket port와 `nefi-collector` Service의 `9090` gRPC collector port 노출 범위
- `make demo-test`, `make demo-overhead`, `make demo-soak` 결과
- agent/server 로그와 restart count
- `kubectl top pods -n nefi`, node 수, application namespace 수, Pod 수
- Kustomize render 결과와 ingress, Service, NetworkPolicy, RBAC 설정
- UI topology 화면, Agent status badge, detail panel, tooltip
- release evidence와 troubleshooting 로그 샘플

개선 후보는 단일 증상보다 “어떤 리스크를 줄이는가”가 명확해야 한다. 예를 들어 drop counter가 증가했다는 사실만으로는 후보가 아니며, agent queue 문제인지 BPF ring buffer pressure인지 server hub backpressure인지 구분하지 못하는 점이 개선 후보가 된다.

## 후보 기록 형식

로드맵에 올리기 전 후보는 아래 형식으로 기록한다.

| 항목 | 내용 |
| --- | --- |
| 후보 ID | 임시 ID. 예: `DISC-API-001`, `DISC-OVERHEAD-001` |
| 발견 계기 | 어떤 테스트, 로그, 화면, 배포 검토에서 발견했는가 |
| 관련 축 | 코드 품질, 기능 정확성, UI 해석성, 오버헤드, 운영 안정성, 재현성, 보안, 프라이버시 |
| 리스크 | 방치하면 사용자의 목표나 운영 안정성을 어떻게 해치는가 |
| 현재 증거 | API 응답, 로그, 스크립트 출력, screenshot, manifest 위치 |
| 목표 동작 | 어떤 판단이나 동작이 가능해야 하는가 |
| 다음 실험 | 후보를 확정하거나 기각하기 위한 가장 작은 검증 |
| 완료 신호 | 구현 후 무엇이 만족되면 끝났다고 볼 수 있는가 |
| 예상 우선순위 | `P0`, `P1`, `P2` |

`IR-XXX` 등록 전에는 최소한 리스크, 현재 증거, 완료 신호, 검증 방법이 있어야 한다.

## 운영 노출 threat model 발굴

API/UI/WebSocket을 port-forward 밖으로 노출할 때는 topology metadata 자체가 민감 정보가 될 수 있다. 또한 `nefi-collector:9090` gRPC collector는 agent가 trace event와 telemetry를 push하는 write 경로이므로, 읽기 API와 별도로 무결성 및 오버헤드 리스크를 가진다. 따라서 인증 기능 유무만 보지 말고, 노출 자산, 접근자, 신뢰 경계, 오용 시나리오를 분리해서 본다.

### 보호 자산

| 자산 | 노출 경로 | 주된 리스크 |
| --- | --- | --- |
| namespace, workload, service 이름 | topology, events, UI label | 조직 내부 구조와 서비스 관계 노출 |
| node 이름과 node endpoint | topology, agent status | 인프라 구성 노출 |
| remote IP, port, external endpoint | topology, events | 외부 의존성, 사내망 주소 노출 |
| HTTP/gRPC method, path, status | topology detail, events, WebSocket | tenant ID, 계정 ID, 기능 이름 노출 |
| latency, success/error aggregate | topology, dashboard | 장애 상태와 트래픽 패턴 노출 |
| agent telemetry | `/api/v1/agents`, Agent status | 노드별 수집 상태와 attach 실패 원인 노출 |
| gRPC uprobe target status | `/api/v1/agents` | workload runtime 정보와 실패 taxonomy 노출 |
| trace event ingestion | gRPC collector `:9090` | fake event 주입, topology 오염, store pressure |
| 로그와 troubleshooting 출력 | 운영 공유물 | payload, token, proc path, 내부 경로 노출 |

### 접근 경로

| 경로 | 확인 질문 |
| --- | --- |
| `kubectl port-forward` | port-forward 권한이 있는 사용자가 운영자 범위로 제한되는가 |
| ClusterIP 내부 접근 | 같은 클러스터의 임의 Pod가 server API에 접근할 수 있는가 |
| 내부 ingress | TLS, 인증, 인가, 감사 로그가 적용되는가 |
| 공개 ingress | 직접 공개가 금지되어 있고 인증 프록시 뒤에서만 검토되는가 |
| WebSocket | origin 제한과 장기 연결 사용자가 통제되는가 |
| gRPC collector `:9090` | `nefi-agent` Pod만 접근해야 하는 write 경로로 제한되는가 |
| UI 정적 자산 | UI origin과 API origin이 분리될 때 `--allowed-origins`가 좁혀지는가 |

### 행위자

- 클러스터 관리자: 전체 topology를 볼 수 있어도 audit과 접근 경로가 필요하다.
- application 팀 viewer: 자기 namespace만 봐야 하는 요구가 생길 수 있다.
- read-only 운영자: troubleshooting에는 필요하지만 payload와 내부 경로는 보면 안 된다.
- 클러스터 내부의 침해된 Pod: ClusterIP API를 직접 호출할 수 있는지 확인해야 한다.
- 클러스터 내부의 침해된 Pod: collector `:9090`으로 fake event나 telemetry를 보낼 수 있는지 확인해야 한다.
- 인증 없는 외부 사용자: ingress misconfiguration 시 topology metadata를 볼 수 있다.
- CI/release actor: manifest render와 release evidence에 민감 출력이 섞일 수 있다.

### 신뢰 경계

| 경계 | 검토 포인트 |
| --- | --- |
| browser -> server API/UI | 인증, origin, cache, WebSocket 연결 수, field minimization |
| ingress/proxy -> server | TLS termination, identity header 신뢰, audit log, rate limit |
| server -> Kubernetes API | read-only RBAC 범위, namespace와 ownerReference 조회 범위 |
| agent -> server collector | agent identity, fake event 방지, raw payload 전송 여부, telemetry 범위, backpressure |
| agent -> host proc/eBPF | privileged, hostPID, hostNetwork, system/CNI 제외 정책 |
| 운영 로그 -> 이슈/문서 | token, cookie, payload, proc path redaction |

### 오용 시나리오

다음 시나리오 중 하나라도 현실적인 경로가 있으면 개선 후보로 기록한다.

- 인증 없는 사용자가 topology로 서비스 의존성과 namespace 이름을 수집한다.
- 내부 Pod가 ClusterIP server API를 호출해 다른 팀 workload 이름과 path를 수집한다.
- 내부 Pod가 gRPC collector로 fake event를 보내 topology와 오버헤드 summary를 오염시킨다.
- WebSocket이 origin 제한 없이 열려 장기 스트림으로 event metadata를 가져간다.
- troubleshooting 로그에 authorization header, cookie, token-like path, `/proc/<pid>/...` 경로가 포함된다.
- gRPC attach 실패 telemetry가 host 내부 경로나 executable path를 노출한다.
- UI screenshot이나 release evidence가 운영 namespace와 path를 외부로 공유한다.
- ingress 앞단 인증은 있지만 server가 신뢰할 수 없는 identity header를 그대로 믿는다.
- path cardinality가 높아 고객 ID나 계정 ID가 topology detail에 대량 표시된다.

### 발굴 질문

- API/UI/WebSocket에 접근 가능한 주체를 Kubernetes RBAC, ingress auth, NetworkPolicy 관점에서 설명할 수 있는가.
- `nefi-collector:9090` collector에 접근 가능한 Pod를 `nefi-agent`로 제한할 수 있는가.
- collector가 agent identity를 검증해야 하는 운영 요구가 있는가.
- `/api/v1/events`, `/api/v1/topology`, `/api/v1/agents`, `/ws`에서 운영자가 필요로 하지 않는 필드가 있는가.
- path, method, status, latency 중 tenant나 개인정보로 해석될 수 있는 값이 있는가.
- same-origin이 아닌 UI 배포에서 `--allowed-origins`가 정확히 제한되는가.
- WebSocket은 REST API와 같은 접근 제어와 origin 검증을 받는가.
- 제거된 raw payload 전송 경로가 되살아나거나 `--log-payload`, TLS uprobe가 기본 manifest나 prod overlay에 섞일 수 있는가.
- API 응답과 로그에서 `/proc/<pid>/...`, host path, executable path가 redaction되는가.
- namespace scoped view나 field redaction profile이 필요한 사용자군이 있는가.

### 검증 실험

```bash
kubectl kustomize deploy > /tmp/nefi-deploy-base.yaml
kubectl kustomize support/deploy/overlays/canary > /tmp/nefi-deploy-canary.yaml
kubectl kustomize support/deploy/overlays/prod > /tmp/nefi-deploy-prod.yaml
rg -n -- "--send-payload|--log-payload|enable-.*uprobe|allowed-origins" /tmp/nefi-deploy-*.yaml deploy
rg -n -- "port: 9090|type: (NodePort|LoadBalancer)" /tmp/nefi-deploy-*.yaml
kubectl -n nefi get svc nefi-server nefi-collector -o yaml
kubectl get networkpolicy -A | rg -n "nefi|NAME" || true
make ci-security-privacy
curl -fsS http://127.0.0.1:18081/api/v1/events
curl -fsS http://127.0.0.1:18081/api/v1/topology
curl -fsS http://127.0.0.1:18081/api/v1/agents
```

응답 샘플은 다음 기준으로 검토한다.

- raw payload, authorization header, cookie, token 문자열이 없는가
- host `/proc/<pid>/...` 경로가 `[redacted-proc-path]`로 치환되는가
- UI 판단에 필요하지 않은 debug field가 노출되지 않는가
- path와 endpoint cardinality가 운영 공유 범위를 넘지 않는가
- `nefi-server` Service가 HTTP/API/UI `8080`만 노출하고, `nefi-collector` Service가 collector `9090`만 노출하는가
- `nefi-collector`의 `9090` collector가 ingress, NodePort, LoadBalancer로 외부 노출되지 않는가
- NetworkPolicy가 있는 환경에서는 collector `9090` source가 `nefi-agent`로 제한되는가

### 후보 예시

| 후보 | 예상 축 | 예상 우선순위 | 확인할 증거 |
| --- | --- | --- | --- |
| authenticated ingress 예제와 검증 스크립트 | 보안, 운영 안정성, 재현성 | P1 | ingress 배포 요구가 생기고 인증 프록시 설정이 반복됨 |
| namespace scoped API/UI view | 보안, 프라이버시, UI 해석성 | P1 | 팀별 viewer 요구가 생김 |
| field redaction profile | 프라이버시, 보안, 기능 정확성 | P1 | path나 endpoint가 tenant 정보를 포함함 |
| WebSocket origin과 client 수 제한 강화 | 보안, 오버헤드, 운영 안정성 | P1 | 장기 연결과 hub drop 원인 분리가 어려움 |
| collector `9090` NetworkPolicy | 보안, 운영 안정성, 오버헤드 | P1 | 내부 Pod가 collector write 경로에 접근 가능함 |
| agent identity 또는 mTLS 검토 | 보안, 기능 정확성, 운영 안정성 | P1 | NetworkPolicy만으로 agent stream 신뢰를 설명하기 어려움 |
| API audit log | 보안, 운영 안정성 | P2 | 누가 topology를 조회했는지 운영 감사가 필요함 |
| topology response rate limit | 보안, 오버헤드 | P2 | UI/API polling client가 늘어남 |

## self-metrics 기반 오버헤드 summary 발굴

현재 nefi는 `make demo-overhead`와 `/api/v1/agents`로 drop, reserve failure, gRPC attach 상태를 볼 수 있다. 다음 개선은 “오버헤드가 있는가”보다 “어디에서 발생했는가”를 운영자가 빠르게 판단하게 만드는 것이다.

### 현재 관측 신호

| 위치 | 신호 | 해석 |
| --- | --- | --- |
| agent telemetry | `events_read`, `events_filtered`, `events_enqueued`, `events_dropped`, `events_sent` | agent 수집과 sender queue pressure |
| agent telemetry | `conn_hints_enqueued`, `conn_hints_dropped`, `telemetry_dropped` | TCP hint와 telemetry 전송 pressure |
| BPF counters | `bpf_main_ringbuf_reserve_failed`, `bpf_grpc_ringbuf_reserve_failed`, `bpf_ssl_ringbuf_reserve_failed` | kernel ring buffer pressure |
| gRPC attach | `grpc_uprobe_attached`, `grpc_uprobe_failed`, `grpc_uprobe_retry_pending`, failure reasons, targets | opt-in 대상 attach 안정성 |
| server store | `store_subscriber_drops` | store consumer backpressure |
| WebSocket hub | `hub_client_drops` | UI client 또는 WebSocket broadcast backpressure |
| Kubernetes metrics | `kubectl top pods -n nefi` | agent/server CPU와 memory |
| smoke 결과 | topology edge 유지 여부 | 오버헤드 완화가 기능 정확성을 해치지 않았는지 확인 |

### 부족한 판단

아래 질문에 답하기 어렵다면 dashboard 또는 summary 개선 후보로 기록한다.

- drop이 BPF ring buffer, agent sender queue, server store, WebSocket hub 중 어디에서 시작됐는가.
- node별 event rate와 drop delta가 한 화면에서 비교되는가.
- gRPC attach 실패가 overhead 문제인지 stripped binary 문제인지 구분되는가.
- topology API response size, node count, edge count가 증가 추세인지 보이는가.
- UI client 수와 polling/WebSocket pressure를 server가 설명할 수 있는가.
- scanner duration이나 attach scan duration이 늘어났는지 알 수 있는가.
- resource budget 위반이 demo, small, medium, large 중 어느 profile 기준인지 즉시 보이는가.
- counter가 monotonic인지, delta 계산 기준 시간이 무엇인지 사용자가 알 수 있는가.

### dashboard 또는 summary 목표

최소 목표는 “확장해도 되는가”를 한 번에 판단하는 것이다.

| 영역 | 필요한 요약 |
| --- | --- |
| 전체 verdict | `pass`, `warning`, `fail`, 판단한 profile, 기준 시각 |
| agent hotspot | node별 event rate, drop delta, reserve failure delta, CPU, memory |
| server pressure | store drop, hub drop, topology API latency, response size |
| gRPC attach health | attached, failed, retry pending, 상위 failure reason |
| UI/API pressure | REST polling client 추정, WebSocket client 수, hub drop delta |
| cardinality | node 수, edge 수, method key truncation, latency sample cap 도달 여부 |
| action hint | target 축소, scanner interval 조정, sender queue 조정, UI client 축소, rollback 중 어떤 선택이 가까운가 |

초기 구현 후보는 UI 화면보다 API 또는 스크립트 summary가 더 작다. 예를 들어 `/api/v1/overhead/summary`나 `make demo-overhead`의 `summary` 출력을 먼저 강화하고, 이후 UI Agent status 또는 별도 Overhead panel로 옮길 수 있다.

현재 1차 구현은 `make demo-overhead` summary의 원인 분리 verdict로 진행했다.
summary는 `verdict.status`, `primary_cause`, `causes`, `reason`, `action`을 포함해
protocol gate가 stale overhead evidence를 거부하고, 운영자가 drop/reserve/resource/server/gRPC
attach 실패의 1차 대응 방향을 고를 수 있게 한다.

### 추가로 필요한 신호 후보

| 신호 | 이유 | 주의점 |
| --- | --- | --- |
| node별 counter delta와 rate | hotspot node 판단 | server가 마지막 snapshot을 저장하거나 script가 계산해야 함 |
| sender queue length 또는 high-watermark | agent 전송 병목 판단 | 잦은 측정 자체가 overhead가 되지 않아야 함 |
| topology API latency와 response bytes | UI/API 부담 판단 | HTTP middleware 수준에서 저비용으로 측정 |
| WebSocket client count와 broadcast lag | hub pressure 판단 | client 식별 정보는 저장하지 않음 |
| scanner duration | gRPC/TCP scanner 부담 판단 | histogram보다 max 또는 last duration부터 시작 |
| store capacity utilization | event store pressure 판단 | capacity 변경과 함께 해석해야 함 |
| last telemetry age | agent stuck 상태 판단 | clock skew와 reconnect 처리 필요 |
| profile budget comparison | 운영자가 rollback 기준을 빠르게 판단 | threshold 문서와 스크립트 값 일치 필요 |

### 발굴 실험

```bash
curl -fsS http://127.0.0.1:18081/api/v1/agents > /tmp/nefi-agents-before.json
sleep 30
curl -fsS http://127.0.0.1:18081/api/v1/agents > /tmp/nefi-agents-after.json
NEFI_OVERHEAD_OUTPUT=summary make demo-overhead
kubectl top pods -n nefi
```

검토 기준:

- 같은 node에서 drop delta와 CPU/memory 증가가 함께 보이는가
- BPF reserve failure 없이 sender drop만 증가하는가
- server store/hub drop이 agent drop 없이 증가하는가
- gRPC attach 실패와 ring buffer reserve failure가 같은 target 확대 이후 발생하는가
- summary만 보고 canary 유지, target 축소, 설정 축소, rollback 중 하나를 선택할 수 있는가

### 후보 예시

| 후보 | 예상 축 | 예상 우선순위 | 확인할 증거 |
| --- | --- | --- | --- |
| `/api/v1/overhead/summary` 추가 | 오버헤드, 운영 안정성, UI 해석성 | P1 | `make demo-overhead`와 UI가 같은 판단을 공유해야 함 |
| `make demo-overhead` summary에 원인 분리 verdict 추가 | 오버헤드, 재현성, 운영 안정성 | 완료 | IR-014로 1차 구현 완료. 다음 단계는 UI/API summary와 같은 verdict 공유 여부 |
| UI Overhead panel | UI 해석성, 오버헤드 | P2 | 운영자가 browser에서 즉시 판단해야 함 |
| topology API latency와 response size self-metric | 오버헤드, 운영 안정성 | P1 | namespace와 edge 수 증가 시 API 부담이 불명확함 |
| WebSocket client count와 hub lag metric | 오버헤드, 보안, 운영 안정성 | P2 | 다중 UI 접속에서 hub drop 원인 분리가 필요함 |
| scanner duration metric | 오버헤드, 기능 정확성 | P2 | opt-in gRPC target이 늘 때 scanner 부담을 확인해야 함 |

## 우선순위 결정

후보 우선순위는 다음 기준으로 정한다.

- `P0`: 인증 없는 운영 노출, collector write 경로의 외부 노출, raw payload 또는 token 노출, system/CNI attach 위험, 운영 cluster 안정성을 즉시 해치는 문제
- `P1`: 운영자가 확장 또는 rollback 판단을 못 하게 만드는 문제, 민감정보 회귀를 막는 테스트 부재, 오버헤드 원인 분리 불가
- `P2`: 사용성, 가시성, 편의성 개선이지만 현재 운영 차단 요인은 아닌 문제

같은 우선순위라면 보안 또는 프라이버시 리스크를 줄이면서 오버헤드 원인 분리도 개선하는 항목을 먼저 처리한다.

## 반복 절차

새 개선 후보 발굴은 아래 순서로 반복한다.

1. 현재 배포 경로와 API/UI 노출 경로를 확인한다.
2. `/api/v1/agents`, topology, events, WebSocket 응답 샘플을 수집한다.
3. threat model 질문 또는 overhead summary 질문 중 답하지 못하는 항목을 찾는다.
4. 답하지 못한 이유가 데이터 부족인지 UI 표현 부족인지 정책 부재인지 분리한다.
5. 가장 작은 실험을 실행해 리스크가 실제인지 확인한다.
6. 후보 형식으로 증거와 완료 신호를 기록한다.
7. `P0` 또는 `P1`이면 `improvement-roadmap.ko.md`에 새 `IR-XXX`로 등록한다.
8. 문서, 코드, 테스트, 운영 검증 중 어떤 변경이 필요한지 나눈다.

## 가벼운 검증 명령

문서만 변경할 때는 다음 정도로 충분하다.

```bash
make ci-roadmap
make ci-security-privacy
rg -n "improvement-discovery" README*.md docs
git diff --check
```

코드나 manifest 변경이 포함되면 변경 범위에 맞춰 다음을 추가한다.

```bash
GO_TEST_PARALLELISM=1 support/scripts/ci/test-go.sh
GO_TEST_PARALLELISM=1 support/scripts/ci/test-linux-compile.sh
make ci-ui-topology
```

Playwright browser cache를 지운 낮은 디스크 환경에서는 screenshot 검증을 기본으로 실행하지 않는다. UI 의미 회귀는 먼저 `make ci-ui-topology`로 고정하고, 실제 screenshot이 필요할 때만 browser runtime을 다시 준비한다.
