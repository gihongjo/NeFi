# nefi 개선 로드맵

이 문서는 MVP 이후 nefi의 개선사항을 찾고 우선순위를 정하기 위한 기준 문서다. MVP 달성 작업 목록은 `MVP_ROADMAP.ko.md`에서 관리하고, 이 문서는 지속 개선 후보를 여덟 개의 독립 평가 축으로 본다.

새 개선 후보를 발굴하는 절차와 증거 수집 기준은 [improvement-discovery.ko.md](improvement-discovery.ko.md)에서 관리한다.

초기 기준이었던 코드 품질, 기능 정확성, 오버헤드에 더해 UI 해석성, 운영 안정성, 재현성, 보안, 프라이버시는 별도 축으로 분리한다. 이 다섯 항목은 단순한 하위 체크리스트가 아니라 nefi의 목표 달성 여부를 독립적으로 흔들 수 있는 리스크이기 때문이다.

공식 독립 평가 축:

| 축 | 독립 리스크 |
| --- | --- |
| 코드 품질 | 구현 복잡도, 중복, 테스트 난이도가 누적되어 변경 비용이 커지는 리스크 |
| 기능 정확성 | Kubernetes application namespace 네트워크 시각화 요구사항과 실제 결과가 어긋나는 리스크 |
| UI 해석성 | 사용자가 실제 관측 edge와 추론/metadata edge를 잘못 해석하는 리스크 |
| 오버헤드 | 관측 자체가 workload, node, API/UI 경로에 부담을 주는 리스크 |
| 운영 안정성 | 배포, 장애 격리, 롤백이 제한된 범위에서 통제되지 않는 리스크 |
| 재현성 | fresh checkout, codegen, build, test, manifest render가 환경마다 다르게 동작하는 리스크 |
| 보안 | 권한 범위와 API/UI 접근 경로가 과도하게 열리는 리스크 |
| 프라이버시 | payload, path, metadata, 로그가 필요 이상으로 노출되는 리스크 |

## 평가 축

각 축은 서로의 하위 항목이 아니다. 한 개선 항목은 여러 축에 걸칠 수 있지만, 우선순위와 완료 기준을 정할 때는 각 축의 리스크를 별도로 평가한다. 예를 들어 UI 해석성 문제는 기능 정확성의 보조 항목이 아니라, 실제 관측 결과를 사용자가 잘못 판단하게 만들 수 있는 독립 리스크로 본다.

### 코드 품질

목표는 구현을 더 작고 테스트 가능한 단위로 나누는 것이다.

판단 기준:

- 책임 분리: agent, server, UI, 배포 스크립트의 경계가 명확한가.
- 유지보수성: 한 기능 변경이 여러 패키지에 불필요하게 번지지 않는가.
- 테스트 가능성: 실제 클러스터 없이도 핵심 로직을 단위/통합 테스트할 수 있는가.
- 중복과 dead code: 과거 실험 코드, 중복 parser, 쓰이지 않는 설정이 남아 있지 않은가.

### 기능 정확성

목표는 “Kubernetes 내 모든 application namespace에 대한 네트워크 시각화” 요구사항을 더 정확히 만족하는 것이다.

판단 기준:

- 관측 범위: system/CNI namespace 제외를 유지하면서 application namespace edge를 빠뜨리지 않는가.
- endpoint 분류: workload, service, node, external, loopback이 올바르게 구분되는가.
- edge 방향: 호출자 -> 호출 대상 방향이 HTTP, gRPC, TCP hint에서 일관되는가.
- semantic metric: HTTP/gRPC method, path, status, latency가 가능한 범위에서 정확한가.

### UI 해석성

목표는 topology 화면이 실제 관측 결과와 추론 결과를 사용자가 오해 없이 해석할 수 있게 하는 것이다.

판단 기준:

- edge 의미 구분: semantic metric edge, TCP-only edge, service backend edge가 시각적으로 구분되는가.
- metric 유무 표현: success, error, latency가 없는 edge를 실제 metric이 있는 edge처럼 보이게 만들지 않는가.
- endpoint 설명: workload, service, node, external, loopback의 의미와 kind가 tooltip/detail에서 필요한 만큼 드러나는가.
- 필터 예측성: namespace, protocol, edge source filter가 사용자의 기대와 다르게 edge를 숨기거나 남기지 않는가.
- 정보 밀도: 대규모 topology에서도 label, badge, detail panel이 겹치거나 과도하게 길어지지 않는가.

### 오버헤드

목표는 관측 범위를 넓히면서도 클러스터 안정성과 workload 성능을 침해하지 않는 것이다.

판단 기준:

- CPU: scanner, parser, aggregator, UI polling이 불필요하게 자주 돌지 않는가.
- memory: store, cache, method/path cardinality, topology response가 제한 없이 커지지 않는가.
- BPF pressure: ring buffer reserve failure와 event drop이 증가하지 않는가.
- attach 부담: uprobe attach가 system/CNI 프로세스나 비대상 workload로 확산되지 않는가.
- 전송 부담: agent sender queue, server store subscriber, WebSocket hub에서 backpressure가 제어되는가.

### 운영 안정성

목표는 운영자가 제한된 범위에서 배포, 검증, 장애 격리, 롤백을 수행할 수 있게 하는 것이다.

판단 기준:

- 배포 검증: manifest 정책, dry-run, canary, node-limited rollout을 자동화할 수 있는가.
- 장애 격리: 특정 node, namespace, workload, uprobe attach 실패가 전체 topology 수집 실패로 번지지 않는가.
- 롤백 기준: drop, restart, CPU/memory, attach failure, API timeout 기준 초과 시 되돌릴 조건이 명확한가.
- 운영 진단성: `/api/v1/agents`, 로그, 배포 검증 스크립트, soak 결과로 실패 위치를 좁힐 수 있는가.

### 재현성

목표는 개발자와 CI가 같은 입력에서 같은 빌드, 테스트, manifest 결과를 얻는 것이다.

판단 기준:

- fresh checkout: 새 checkout에서 generated 파일, codegen, build 순서가 문서와 일치하는가.
- cross-arch build: Linux amd64/arm64 agent build와 compile-only test가 재현되는가.
- manifest render: base/canary/prod overlay와 release manifest가 deterministic하게 생성되는가.
- 검증 스크립트: 로컬, CI, release preflight가 같은 실패 조건을 사용하고 있는가.
- 환경 의존성: Go cache, Playwright browser, Docker image, kubectl context 같은 외부 상태 의존성이 명확히 드러나는가.

### 보안

목표는 nefi가 요구사항 달성에 필요한 최소 권한과 제한된 접근 경로로 동작하게 하는 것이다.

판단 기준:

- 접근 제어: API/UI/WebSocket 접근 경로가 운영 환경에서 적절히 제한되는가.
- 권한 최소화: agent/server RBAC, privileged, hostPID, hostNetwork 사용 범위가 목적에 비해 과도하지 않은가.
- 배포 기본값: gRPC uprobe, TLS uprobe, payload forwarding 같은 민감 기능이 기본 off 또는 명시 opt-in인가.
- 격리 정책: system/CNI namespace와 비대상 workload가 관측/attach 대상에서 제외되는가.

### 프라이버시

목표는 네트워크 관측 과정에서 민감 데이터와 불필요한 metadata 노출을 최소화하는 것이다.

판단 기준:

- payload 최소화: raw payload가 agent 밖으로 나가거나 저장/노출되지 않는가.
- metadata 최소화: topology와 metric에 필요한 namespace, workload, method/path, status, latency만 남기는가.
- 표시 최소화: UI/API/WebSocket이 사용자 판단에 불필요한 path, endpoint, debug field를 노출하지 않는가.
- 진단 정보 노출: 로그, telemetry, troubleshooting 출력에 민감한 payload나 불필요한 endpoint 정보가 섞이지 않는가.

## 우선순위와 상태

우선순위:

- `P0`: 요구사항 달성, 운영 안정성, 재현성, 보안, 프라이버시에 직접적인 blocker가 되는 항목.
- `P1`: MVP 품질과 신뢰도를 크게 높이는 항목.
- `P2`: 장기 유지보수성, 확장성, 사용성 개선 항목.

상태:

- `후보`: 아직 구현 계획이 확정되지 않은 개선 후보.
- `계획됨`: 설계 방향과 완료 기준이 확정된 항목.
- `진행중`: 구현 또는 검증이 진행 중인 항목.
- `완료`: 완료 기준과 검증을 통과한 항목.
- `보류`: 현재 목표나 리스크 대비 우선순위가 낮아 미룬 항목.

## 개선 항목

모든 개선 항목의 `관련 축`은 위의 공식 독립 평가 축 중 하나 이상을 사용한다. 새 리스크가 기존 축으로 설명되지 않으면 기존 축의 하위 항목에 억지로 넣지 않고, 독립 축 추가 여부를 먼저 검토한다.

### IR-001: raw payload forwarding 제거

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P0 |
| 관련 축 | 코드 품질, 기능 정확성, UI 해석성, 오버헤드, 운영 안정성, 재현성, 보안, 프라이버시 |
| 문제 | 기존 Kubernetes manifest는 HTTP/HTTP2/gRPC semantic parsing을 server collector에서 수행하기 위해 `--send-payload=true`를 명시했다. collector는 store 저장 전 payload를 제거하지만, agent -> server 구간에는 raw payload가 흐르는 구조였다. |
| 목표 동작 | agent가 HTTP/gRPC metadata를 생성해 server에는 method/path/status/latency 계산에 필요한 구조화 필드만 보낸다. raw payload 전송 경로는 존재하지 않는다. |
| 작업 방향 | HTTP/1.x parser, HTTP/2/gRPC correlation, Go gRPC header 처리를 agent 책임으로 통합했다. sender의 payload 옵션과 collector의 HTTP/HPACK/gRPC payload fallback 및 관련 cache를 제거하고, legacy proto field는 wire compatibility만 위해 유지한다. |
| 완료 기준 | payload 전송 CLI 없이 demo HTTP/gRPC semantic edge와 latency detail이 유지된다. sender는 legacy `Payload`를 설정하지 않고 collector는 구버전 sender의 값을 즉시 폐기하며, REST/WebSocket event에 payload가 노출되지 않는다. |
| 검증 방법 | `support/scripts/ci/test-go.sh`, `go test ./source/internal/server/collector`, `make demo-test`, `make demo-overhead`, `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak`, `/api/v1/events`와 `/ws` payload 미노출 확인. 2026-07-16 `d4e9b55` one-node canary에서 base smoke, 30초 overhead, 60초 short soak, payload 미노출, drop/reserve failure 0, rollback 후 smoke를 확인했다. |

### IR-002: ownerReference 기반 workload 식별

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 코드 품질, 기능 정확성, 운영 안정성, 재현성, 프라이버시 |
| 문제 | 현재 workload 이름은 Pod 이름 heuristic으로 Deployment/StatefulSet 이름을 추정한다. 일반 Pod 이름이 hash 패턴과 비슷하거나 Job/CronJob/ReplicaSet owner가 섞이면 오분류 가능성이 있다. |
| 목표 동작 | Kubernetes ownerReference를 사용해 Deployment, StatefulSet, DaemonSet, Job 등 workload identity를 더 정확히 계산한다. heuristic은 fallback으로만 사용한다. |
| 작업 방향 | agent 또는 server K8s metadata lister가 Pod owner chain을 수집하고 topology endpoint ID 생성에 반영한다. 현재 구현은 server PodLister가 ReplicaSet owner chain과 Pod의 직접 ownerReference를 수집하고, service backend, event-only topology node, semantic edge, TCP hint edge에 owner 기반 workload ID를 적용한다. API 응답의 기존 필드는 유지하되 필요한 경우 optional workload kind 필드를 검토한다. |
| 완료 기준 | Deployment/StatefulSet/DaemonSet/Job/standalone Pod demo case에서 workload 이름과 kind가 기대값과 일치한다. node endpoint는 workload heuristic의 영향을 받지 않는다. |
| 검증 방법 | ownerReference 단위 테스트, `/api/v1/topology` owner identity golden matrix, `make demo-owner-test`, demo namespace filter smoke test. |

### IR-003: topology edge 정확성 matrix와 golden test 확장

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 기능 정확성, UI 해석성, 코드 품질 |
| 문제 | 현재 demo test가 핵심 edge를 확인하지만, edge source, 방향, endpoint type, semantic metric 조합을 표 형태로 관리하는 기준 문서와 golden matrix는 부족하다. |
| 목표 동작 | 지원 edge 조합을 matrix로 정의하고, `/api/v1/topology`와 UI graph 변환이 matrix를 만족하는지 자동 검증한다. |
| 작업 방향 | HTTP, gRPC, TCP-only, service backend, node, external, loopback edge별 기대 source/type/protocol/metric 여부를 문서화한다. smoke test는 matrix 기반 assertion으로 확장한다. |
| 완료 기준 | 새 edge 유형을 추가할 때 기대 source/type/protocol/metric 여부를 matrix에 추가하지 않으면 테스트 갭이 드러난다. |
| 검증 방법 | `make demo-test`, UI topology transform test, namespace filter별 topology API golden test. |

### IR-004: gRPC uprobe attach 실패 대응 전략 정리

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 기능 정확성, 오버헤드, 운영 안정성, 재현성 |
| 문제 | Go gRPC uprobe는 build info와 ELF symbol table에 의존한다. stripped binary, symbol mismatch, 짧게 뜨는 Pod에서는 failed/retry_pending이 남을 수 있다. |
| 목표 동작 | attach 실패가 topology 전체 실패로 오해되지 않고, workload별 원인과 fallback 상태가 명확히 드러난다. 실패 재시도는 bounded backoff 안에서 관리된다. |
| 작업 방향 | attach tracker의 reason taxonomy와 bounded backoff를 `/api/v1/agents` telemetry로 노출했다. `grpc_uprobe_failure_reasons`는 reason별 실패 수를, `grpc_uprobe_targets`는 `namespace/workload` 단위 `attached`, `failed`, `retry_pending` 상태와 reason/attempt/next_retry를 제공한다. `/proc` path는 API에 노출하지 않고 agent 로그에만 남긴다. 사라진 proc-root path의 failed record는 다음 scan에서 정리된다. |
| 완료 기준 | opt-in gRPC workload의 attached/failed/retry_pending 상태와 원인을 `/api/v1/agents`에서 판단할 수 있다. 실패 상태에서도 TCP edge fallback은 유지되며, stale short-lived process 실패 record는 계속 누적되지 않는다. |
| 검증 방법 | `GOCACHE=/private/tmp/nefi-go-build-cache go test ./source/internal/agent/ebpf ./source/internal/server/agentstate ./source/internal/server/api`, `ARCHES=arm64 support/scripts/ci/test-linux-compile.sh`, `npm --prefix source/ui run build`, `git diff --check`. |

### IR-005: 주요 주기와 capacity 설정화 결정

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P2 |
| 관련 축 | 코드 품질, 오버헤드, 운영 안정성, 재현성 |
| 문제 | gRPC scanner 5초, TCP hint scanner 30초, conn hint TTL 90초, sender queue 512, store capacity 10000 같은 값은 운영 기준으로 문서화되어 있지만 일부는 배포 설정으로 조정하기 어렵다. |
| 목표 동작 | 운영자가 workload 규모에 맞춰 조정해야 하는 값과 코드 상수로 고정해야 하는 값을 구분한다. 필요한 값만 flag/ConfigMap으로 노출한다. |
| 작업 방향 | 운영 튜닝이 필요한 최소값만 노출했다. agent는 `grpc_uprobe_scan_interval`, `conn_scan_interval`, `sender_queue_size`를 ConfigMap/env/flag로 받는다. server는 `store_capacity`, `conn_hint_ttl`을 ConfigMap/env/flag로 받는다. agent gRPC remote cache TTL, server correlation TTL, SSL/TLS scanner interval, BPF/parser 내부 cap은 고정값으로 문서화했다. |
| 완료 기준 | 설정 가능 값과 고정값이 `support/docs/configuration.ko.md`, `support/docs/operational-safety.ko.md`, `support/docs/architecture-runtime.ko.md`, manifest, deploy verifier에서 일치한다. 잘못된 양수 설정은 binary startup validation 또는 deploy verifier에서 거부된다. |
| 검증 방법 | `GOCACHE=/private/tmp/nefi-go-build-cache go test ./source/internal/agent/grpc ./source/cmd/nefi-server`, `support/scripts/ci/test-linux-compile.sh`, `support/scripts/ci/test-deploy-verifier.sh`, `support/scripts/ci/verify-deploy.sh`, `git diff --check`. |

### IR-006: 대규모 namespace/cardinality 정확성 검증

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 기능 정확성, UI 해석성, 오버헤드, 프라이버시 |
| 문제 | path/method cardinality가 큰 서비스에서 edge별 method key cap, latency sample cap, topology response 크기가 정확성과 오버헤드에 영향을 줄 수 있다. |
| 목표 동작 | cap에 도달해도 total/success/error/latency aggregate는 유지되고, UI는 상세 path 일부가 생략됐음을 오해 없이 표현한다. |
| 작업 방향 | edge method key cap 초과 여부를 aggregator window 병합 후에도 보존하고, `/api/v1/topology`에 `method_key_limit`, `method_keys_truncated`를 노출했다. `/api/v1/topology/edge/latency`는 sample cap, method summary cap, scan cap metadata를 반환하며, sample cap에 도달해도 matched event와 method summary count 계산을 조기 종료하지 않는다. UI tooltip/detail panel은 method/path와 latency sample 생략 상태를 표시한다. |
| 완료 기준 | cap 초과 상황에서도 topology edge의 total/success/error aggregate가 유지된다. latency detail은 반환된 sample과 전체 latency sample 수를 구분한다. 상세 UI는 cap으로 인한 생략 가능성을 표현하고, high-cardinality path는 method summary limit까지만 노출된다. |
| 검증 방법 | `GOCACHE=$(pwd)/.cache/go-build go test ./source/internal/server/aggregator ./source/internal/server/api`, `npm --prefix source/ui run test:topology`, `npm --prefix source/ui run build`, `git diff --check`. |

### IR-007: 운영 기준 resource budget과 soak 기준 확장

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 오버헤드, 기능 정확성, 운영 안정성, 재현성 |
| 문제 | 현재 soak와 overhead 기준은 demo traffic 중심이다. 실제 운영 규모에서는 namespace 수, Pod 수, event rate, UI client 수에 따른 기준이 더 필요하다. |
| 목표 동작 | demo 기준과 운영 기준을 분리하고, 운영 규모별 agent/server CPU, memory, drop delta, restart delta, attach failure 허용 기준을 정의한다. |
| 작업 방향 | `support/docs/operational-safety.ko.md`에 `demo`, `small`, `medium`, `large` profile별 규모, traffic/UI 가정, 최소 soak duration, agent/server CPU-memory budget, 실패 기준을 정의했다. `make demo-overhead`와 `make demo-soak`는 선택적 resource threshold env를 받아 `kubectl top` snapshot을 JSON summary와 실패 조건에 포함한다. server store subscriber와 WebSocket hub backpressure drop counter는 metrics가 없는 test/embedding 경로에서도 panic 없이 동작하도록 단위 테스트로 고정한다. |
| 완료 기준 | 운영 배포 전 어떤 규모의 soak를 수행해야 하는지 판단할 수 있고, 기준 초과 시 prod 확장 중단, target 축소, config 축소, rollback 순서를 선택할 수 있다. demo profile은 30분 soak에서 drop/reserve/restart/resource budget 기준을 통과했다. |
| 검증 방법 | `GOCACHE=/private/tmp/nefi-go-build-cache go test ./source/internal/server/hub ./source/internal/server/store/memory`, `support/scripts/ci/test-k8s-check-scripts.sh`, `git diff --check`, resource threshold 포함 `make demo-overhead`, resource threshold 포함 60초 soak, resource threshold 포함 30분 soak. |

### IR-008: UI edge 의미 오해 가능성 점검

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P2 |
| 관련 축 | UI 해석성, 기능 정확성, 프라이버시 |
| 문제 | semantic metric edge, TCP-only edge, service backend edge가 같은 graph에 함께 표시된다. 사용자가 inferred backend edge를 실제 traffic metric으로 오해할 가능성이 있다. |
| 목표 동작 | topology 화면에서 edge 종류와 metric 유무가 즉시 구분되고, detail panel에서도 관측 출처가 명확하다. |
| 작업 방향 | UI transform에 `metric_state`를 추가해 `semantic_metric`, `tcp_only`, `metadata_only`를 명시적으로 구분한다. service backend graph label은 `BACKEND`로 표시하고, panel에서는 request/success/latency/method count를 렌더하지 않는다. TCP-only edge는 TCP hint count와 last seen만 표시한다. summary/filter label은 merged semantic+TCP edge와 혼동되지 않게 `TCP-only` 기준으로 표시한다. |
| 완료 기준 | 세 edge 종류가 screenshot review와 UI test에서 명확히 구분된다. service backend edge에는 success/latency metric이 있는 것처럼 보이지 않고, detail panel은 필요한 metadata만 노출한다. |
| 검증 방법 | `make ci-ui-topology`, `npm --prefix source/ui run test:topology`, production build, `make ui-topology-screenshot`, `make ui-topology-screenshot-existing-browser` 또는 `make ui-topology-screenshot-docker`, namespace/filter 조합 수동 확인, detail panel 노출 필드 확인. 자동 test/build와 `edgePanelDisplay`/`edgeTooltipDisplay` 기반 detail/tooltip field 검증을 통과했다. merged semantic+TCP edge, TCP-only edge, service backend edge의 label/color/metric-state도 자동 검증한다. `kind`가 누락되고 `observed_by=service_backend`만 있는 응답도 metadata-only edge로 분류하는 fallback을 테스트한다. `make ci-ui-topology`는 screenshot 실행 환경이 없어도 UI edge semantics, screenshot runner assertion, production build를 CI에서 고정한다. screenshot review 스크립트는 production build에서 canvas nonblank 여부와 세 edge 종류의 detail panel 필드 표시/비표시까지 검증한다. `make ui-topology-screenshot`는 workspace-local Chromium을 설치해 실행하며, macOS sandbox가 Chromium launch를 막으면 screenshot 검증에 한해 `--single-process`로 자동 재시도한다. 현 세션에서 `make ui-topology-screenshot`가 통과했고 `/private/tmp/nefi-topology-ir008.png`를 직접 검토해 service backend edge가 `metadata only`로 보이고 request/success/latency/method metric이 표시되지 않는 것을 확인했다. 기존 Chromium 계열 브라우저가 설치된 환경에서는 `NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH` 또는 `NEFI_TOPOLOGY_SCREENSHOT_CHANNEL`과 `make ui-topology-screenshot-existing-browser`를 사용할 수 있다. browser automation이 막힌 환경에서는 `make ui-topology-screenshot-serve`로 같은 mock topology와 production build를 제공해 일반 브라우저에서 재현 검토할 수 있다. |

### IR-009: API/UI 접근 제어와 민감정보 노출 정책

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 보안, 프라이버시, 운영 안정성, 코드 품질 |
| 문제 | 현재 MVP는 port-forward 또는 내부 접근을 전제로 하며, API/UI 인증과 민감정보 노출 정책이 별도 개선 항목으로 분리되어 있지 않다. 운영 환경에서는 topology metadata, path, namespace, workload 이름도 민감 정보가 될 수 있다. |
| 목표 동작 | 운영 배포에서 API/UI/WebSocket 접근 경로, 허용 사용자, 노출 필드, 로그/telemetry 출력 범위가 명확히 정의된다. |
| 작업 방향 | threat model과 배포 전제(port-forward, internal ingress, authenticated ingress)를 분리하고, nefi 자체 인증 도입 여부와 외부 인증 프록시 연동 기준을 결정한다. RBAC과 민감 필드 노출도 함께 검토한다. `/api/v1/agents` diagnostic 문자열은 host `/proc/<pid>/...` 경로를 redaction한 뒤 반환한다. |
| 완료 기준 | 운영자가 nefi UI/API를 어디까지 노출해도 되는지 판단할 수 있다. API/UI/WebSocket/log/telemetry에서 raw payload와 불필요한 민감 필드가 노출되지 않는다는 검증 기준이 문서화된다. |
| 검증 방법 | `make ci-security-privacy`, `GOCACHE=/private/tmp/nefi-go-build-cache go test ./source/internal/server/api`, `/api/v1/events`, `/api/v1/topology`, `/api/v1/agents`, `/ws` 응답 필드 review, Kubernetes RBAC review, ingress/port-forward 배포 경로 review, troubleshooting 로그 샘플 점검. |

### IR-010: short-lived process 관측 gap 대응

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 기능 정확성, 오버헤드, 운영 안정성, 재현성 |
| 문제 | main BPF PID allowlist는 주기적으로 host PID를 스캔해 갱신한다. shell loop가 짧은 child process를 반복 생성하는 Job/cron/batch workload에서는 child PID가 allowlist 갱신 사이에 생성/종료되어 client-side event와 TCP hint source가 빠질 수 있다. server-side response 관측으로 target edge는 보일 수 있지만 caller workload가 누락될 수 있다. |
| 목표 동작 | system/CNI namespace 차단과 process deny 정책을 유지하면서도 short-lived application process의 client-side edge 누락을 줄인다. |
| 작업 방향 | PID refresh 주기 단축 대신 main BPF에 cgroup allowlist와 `sched_process_fork/exit` 기반 child PID 상속을 추가했다. cgroup v1/hybrid 환경에서는 userspace stat inode와 `bpf_get_current_cgroup_id()`가 맞지 않을 수 있어 fork 상속을 함께 사용한다. 또한 curl 계열 short-lived client가 쓰는 `sendmsg`/`writev` outbound syscall을 캡처 범위에 추가했다. |
| 완료 기준 | short-lived child process fixture에서 `owner-shortjob` caller workload edge가 안정적으로 생성된다. agent drop/reserve failure delta가 0이고, system/CNI namespace와 process deny 정책은 기본 배포에서 유지된다. |
| 검증 방법 | `make demo-owner-test`, `make demo-test`, `make demo-overhead`, Docker Linux agent test, `support/scripts/ci/test-linux-compile.sh`, generated eBPF rerun stability, deploy verifier. |

### IR-011: 로컬/CI 검증 디스크 압박 완화

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 재현성, 오버헤드, 운영 안정성, 코드 품질 |
| 문제 | Go 전체 테스트, Linux cross compile, Docker image build, Playwright screenshot 검증을 병렬로 실행하면 host tmp, Go build cache, Docker build cache, Playwright browser cache가 빠르게 커져 개발 PC나 CI runner 디스크를 가득 채울 수 있다. |
| 목표 동작 | 낮은 디스크 여유 환경에서도 검증을 순차 실행하고, 빌드 산출물과 캐시가 어디에 쌓이는지 운영자가 판단할 수 있다. 무거운 검증은 필요할 때만 browser/image cache를 다시 만들고, 기본 CI 스크립트는 package build 병렬도를 조절할 수 있다. |
| 작업 방향 | `support/scripts/ci/test-go.sh`, `support/scripts/ci/test-security-privacy.sh`, `support/scripts/ci/test-linux-compile.sh`, `support/scripts/ci/test-linux-agent.sh`에 `GO_TEST_PARALLELISM` 설정을 추가해 package build 병렬도를 낮출 수 있게 했다. Docker build cache, unused volume, dangling image, Playwright local browser cache를 정리하는 절차를 troubleshooting/release 문서에 남긴다. UI screenshot 검증은 필요할 때만 Playwright browser를 재설치하고, 평소에는 `make ci-ui-topology`로 semantic/build 회귀를 검증한다. |
| 완료 기준 | 낮은 디스크 환경에서 `GO_TEST_PARALLELISM=1`로 보안 및 프라이버시 Go 회귀 테스트와 Linux agent Docker package test가 통과한다. Docker build cache와 Playwright browser cache를 안전하게 정리한 뒤 디스크 여유를 회복할 수 있다. `make ci-ui-topology`는 browser runtime 없이 통과한다. |
| 검증 방법 | `GO_TEST_PARALLELISM=1 make ci-security-privacy`, `GO_TEST_PARALLELISM=1 make ci-linux-agent`, `make ci-ui-topology`, `bash -n support/scripts/ci/test-go.sh support/scripts/ci/test-security-privacy.sh support/scripts/ci/test-linux-compile.sh support/scripts/ci/test-linux-agent.sh`, `docker system df`, `df -h`, `git diff --check`. 현 세션에서 Docker build cache 9.216GB, unused volume 231.9MB, dangling image 3.809GB, Playwright browser cache 539MB를 정리해 host 여유 공간을 약 3.7GiB에서 20GiB 이상으로 회복했고, 이후 Linux agent Docker package test도 병렬도 1로 통과했다. |

### IR-012: gRPC collector write 경로 접근 제한

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 보안, 운영 안정성, 오버헤드, 기능 정확성 |
| 문제 | 이전 기본 Service는 HTTP/API/UI/WebSocket `8080`과 agent event/telemetry write 경로인 gRPC collector `9090`을 같은 `nefi-server` Service에 함께 노출했다. 현재 코드 경로는 collector stream의 agent identity를 자체 인증하지 않으므로 같은 클러스터 내부의 비대상 Pod가 접근 가능하면 fake event, fake telemetry, store pressure로 topology와 오버헤드 판단을 오염시킬 수 있다. |
| 목표 동작 | 운영 배포에서 HTTP/API/UI/WebSocket 읽기 경로와 collector `9090` write 경로가 Service 수준에서 분리된다. collector `9090`은 외부 ingress, `NodePort`, `LoadBalancer`로 노출되지 않고, NetworkPolicy 또는 동등한 통제를 쓰는 환경에서는 `nefi-agent` Pod만 접근할 수 있다. 장기적으로 NetworkPolicy만으로 부족한 환경에서는 agent identity 검증이나 mTLS 도입 여부를 판단할 수 있다. |
| 작업 방향 | 1차로 `nefi-server` Service는 `8080`만, 새 `nefi-collector` Service는 `9090`만 노출하도록 manifest를 분리했다. agent `--server-addr`는 `nefi-collector.nefi.svc.cluster.local:9090`로 변경했다. deploy verifier는 base/canary/prod render에서 Service split, collector address, `NodePort`/`LoadBalancer` 금지를 검증한다. CNI별 hostNetwork 동작 차이를 고려해 NetworkPolicy는 기본 적용 대신 canary 검증용 예제로 추가했다. `support/docs/collector-write-path-security.ko.md`는 현재 MVP 결정, fake event/telemetry/store pressure 위협, NetworkPolicy/TokenReview/mTLS/shared secret 선택지를 분리해 정리한다. |
| 완료 기준 | base, canary, prod render에서 `nefi-server`는 `ClusterIP`로 유지되고 HTTP/API/UI `8080`만 노출한다. `nefi-collector`는 `ClusterIP`로 유지되고 collector `9090`만 노출한다. NetworkPolicy를 쓰는 환경에서는 `nefi-agent`에서 collector `9090`으로 가는 traffic만 허용하는 예제 또는 검증 기준이 있다. collector를 더 넓은 네트워크 경계에 노출해야 하는 경우 TokenReview 또는 mTLS 중 어떤 agent identity 검증을 도입해야 하는지 판단할 설계 기준이 있다. |
| 검증 방법 | `support/scripts/ci/test-deploy-verifier.sh`, `support/scripts/ci/verify-deploy.sh`, `make ci-security-privacy`, `kubectl kustomize deploy`, `kubectl kustomize support/deploy/overlays/canary`, `kubectl kustomize support/deploy/overlays/prod` render review, NetworkPolicy e2e smoke 또는 future TokenReview/mTLS negative test, `make demo-overhead`. |

### IR-013: WebSocket 장기 연결 상한 설정

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 보안, 오버헤드, 운영 안정성, 재현성 |
| 문제 | `/ws`는 origin 검증을 수행하지만 동시 WebSocket client 수 상한이 없어 외부 노출이나 다중 운영자 접속 환경에서 장기 연결 수를 운영자가 제한하기 어렵다. 느린 client는 `hub_client_drops`로 드러나지만, 새 연결 자체를 제한하는 제어점이 없었다. |
| 목표 동작 | 기본 배포는 기존과 동일하게 무제한으로 유지하되, 운영자는 `websocket_max_clients` / `--websocket-max-clients`로 동시 `/ws` client 상한을 설정할 수 있다. 상한에 도달한 새 연결은 WebSocket upgrade 전에 503으로 거절된다. |
| 작업 방향 | hub에 optional client limit을 추가하고 server ConfigMap/flag/manifest/deploy verifier를 같은 설정으로 맞춘다. 보안 문서와 운영 문서에는 외부 노출 또는 다중 사용자 환경에서 canary 검증 후 양수 상한을 적용한다는 기준을 남긴다. |
| 완료 기준 | 기본값 `0`은 기존 무제한 동작을 유지한다. 음수 설정은 server startup validation과 deploy verifier에서 거부된다. 상한에 도달한 `/ws` 연결은 503을 반환한다. |
| 검증 방법 | `go test ./source/internal/server/hub ./source/cmd/nefi-server`, `support/scripts/ci/test-deploy-verifier.sh`, `make ci-security-privacy`, `git diff --check`. |

### IR-014: overhead summary 원인 분리 verdict

| 항목 | 내용 |
| --- | --- |
| 상태 | 완료 |
| 우선순위 | P1 |
| 관련 축 | 오버헤드, 운영 안정성, 재현성, UI 해석성 |
| 문제 | `make demo-overhead`와 protocol gate evidence는 drop/reserve/resource/server/gRPC attach 실패를 나열했지만, 운영자가 실패 원인을 BPF ring buffer, agent sender, server backpressure, resource budget, gRPC uprobe attach 중 어디로 볼지 직접 해석해야 했다. 오래된 overhead summary도 최신 승격 evidence처럼 보일 수 있었다. |
| 목표 동작 | overhead summary가 pass/fail verdict와 `primary_cause`, `causes`, `reason`, `action`을 함께 내보낸다. protocol gate는 `verdict.status=pass`와 원인/조치 필드가 없는 evidence를 거부한다. |
| 작업 방향 | `support/scripts/k8s-overhead-check.sh`에서 failure 문자열을 원인 범주로 분류하고 summary에 verdict를 포함한다. `support/scripts/protocol-gate-check.py`와 CI fixture는 overhead summary에 `verdict.status=pass`, `primary_cause`, `reason`, `action`이 있는지 확인한다. 운영/사용자/troubleshooting 문서는 stale evidence와 fail verdict 해석 기준을 같은 표현으로 설명한다. |
| 완료 기준 | 정상 overhead summary는 `verdict.status=pass`와 `primary_cause=none`을 포함한다. 실패 summary는 원인 범주와 조치 hint를 포함한다. protocol promotion gate는 verdict가 없거나 fail인 overhead evidence를 거부한다. |
| 검증 방법 | `make ci-protocol-gate-check`, `make ci-k8s-check-scripts`, `make ci-protocol-docs`, `bash -n support/scripts/k8s-overhead-check.sh support/scripts/ci/test-k8s-check-scripts.sh`, `git diff --check`. |

## 다음 작업 선택 기준

다음 작업은 아래 순서로 고른다.

1. P0 항목이 있으면 P0부터 처리한다.
2. 보안 또는 프라이버시 위험을 줄이면서 기능 정확성 또는 오버헤드를 함께 개선하는 항목을 우선한다.
3. P1 중 기능 정확성과 오버헤드를 동시에 개선하는 항목을 우선한다.
4. UI 해석성 문제라도 사용자가 실제 traffic edge와 추론 edge를 혼동하게 만드는 항목은 기능 정확성 문제와 같은 수준으로 본다.
5. 같은 우선순위라면 자동화 테스트로 회귀를 막을 수 있는 항목을 먼저 처리한다.
6. 운영 안전성에 영향을 주는 변경은 canary에서 `make demo-overhead`와 soak 검증을 먼저 수행한다.
7. 공개 API, proto, manifest, 접근 제어 정책을 바꾸는 경우에는 별도 설계 문서를 먼저 작성한다.

현재 권장 순서:

1. 초기 개선 항목 14개는 완료 상태다.
2. 다음 작업은 [protocol-expansion-roadmap.ko.md](protocol-expansion-roadmap.ko.md)의 protocol별 운영 승격 검증 또는 새로 발견한 P0/P1 항목을 우선한다.
