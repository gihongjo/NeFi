# nefi 운영 안전 기준

이 문서는 MVP 단계에서 nefi가 Kubernetes 클러스터에 주는 부담과 실패 상태를 판단하기 위한 기준을 정리한다.

## gRPC uprobe attach 기준

확인 위치:

```bash
kubectl port-forward -n nefi svc/nefi-server 18081:8080
curl -s http://127.0.0.1:18081/api/v1/agents | jq .
```

확인 필드:

- `agents[].telemetry.grpc_uprobe_attached`
- `agents[].telemetry.grpc_uprobe_failed`
- `agents[].telemetry.grpc_uprobe_retry_pending`
- `agents[].telemetry.bpf_grpc_ringbuf_reserve_failed`

정상 기준:

- `grpc_uprobe_attached`는 해당 노드에서 opt-in 된 Go gRPC 실행 파일 수와 일치해야 한다.
- demo 기준으로는 `nefi-demo/grpcbin`이 떠 있는 노드에서 1, 그 외 노드에서 0이 정상이다.
- `grpc_uprobe_failed`는 0이어야 한다.
- `grpc_uprobe_retry_pending`은 steady state에서 0이어야 한다. target Pod 시작 직후 일시적으로 증가할 수 있으나 다음 scanner/backoff 주기 후에도 유지되면 실패로 본다.
- `bpf_grpc_ringbuf_reserve_failed` delta는 0이어야 한다.

장애 판단:

- `grpc_uprobe_failed > 0`: opt-in 대상 바이너리를 찾았지만 symbol lookup 또는 attach가 실패한 상태다. agent 로그의 `[GRPC] attach skipped` 또는 `[GRPC] attach failed`를 확인한다.
- `grpc_uprobe_retry_pending > 0`이 지속: stripped binary, symbol mismatch, permission 문제, 사라진 `/proc/<pid>/root/...` 경로 가능성이 있다.
- `grpc_uprobe_attached`가 기대보다 크다: opt-in 범위가 넓거나 allowlist가 잘못 잡힌 것이다. system/CNI namespace에 attach되면 안 된다.
- `bpf_grpc_ringbuf_reserve_failed` delta가 증가: gRPC header 이벤트 ring buffer pressure가 생긴 것이다. attach 대상 축소 또는 ring buffer/전송 큐 조정이 필요하다.

## 주기와 backoff

현재 코드 기준값:

- gRPC uprobe scanner: 5초
- SSL/TLS uprobe scanner: 5초, 기능이 켜진 경우에만 동작
- allowed PID refresh: 기본 10초, `--allowed-pid-refresh-interval`로 조정
- agent telemetry 전송: 10초
- TCP connection hint scanner: 30초
- gRPC attach 실패 backoff: 30초 시작, 최대 10분
- gRPC attach status 로그: 1분

운영 기준:

- scanner 주기는 현재 MVP demo traffic에서는 충분히 낮은 빈도다.
- `--allowed-pid-refresh-interval`을 10초보다 크게 늘리면 새 Pod attach/allow 반영이 늦어진다.
- 5초 gRPC scanner가 CPU를 의미 있게 올리면 먼저 opt-in 대상 수를 줄이고, 그 다음 scanner 주기 설정화 작업을 검토한다.

## Cardinality와 TTL

현재 코드 기준값:

- agent gRPC remote cache TTL: 30초
- server HTTP/gRPC correlation cache TTL: 30초
- server HTTP/gRPC correlation cleanup: 10초
- TCP connection hint TTL: 90초
- topology/stats 최대 window: 300초
- default stats window: 60초
- edge별 method/path key cap: 64개
- edge latency detail sample cap: 최근 1000개
- edge latency detail method summary cap: 8개
- agent sender queue: 512개 이벤트
- server in-memory event store 기본 capacity: 10000개

운영 기준:

- edge별 path cardinality가 높은 서비스는 `method_count`가 64에 도달할 수 있다. 이 경우 상세 path 분해는 cap 이후 일부만 보이고, edge total/success/latency 집계는 계속 유지된다.
- TCP connection hint edge는 90초 안에 재관측되지 않으면 topology에서 사라진다.
- `events_dropped`, `conn_hints_dropped`, `telemetry_dropped`, `store_subscriber_drops`, `hub_client_drops` delta는 demo 기준 0이어야 한다.
- `bpf_*_ringbuf_reserve_failed` delta는 demo 기준 0이어야 한다.

## 기본 검증

```bash
make demo-test
make demo-overhead
make demo-soak
```

`make demo-overhead`는 30초 동안 agent/server counter delta를 비교한다. demo 기준 실패 조건은 다음과 같다.

- 연결된 agent 수가 기대보다 적다.
- agent drop/reserve failure delta가 0보다 크다.
- server subscriber/client drop delta가 0보다 크다.
- `grpc_uprobe_failed > 0`
- `grpc_uprobe_retry_pending > 0`

`make demo-soak`는 기본 30분 동안 같은 overhead delta 기준을 적용하고, 시작/종료 시점의 container restart count를 비교한다. 또한 soak 전후에 `make demo-test`와 같은 topology smoke 기준을 실행해 HTTP/gRPC/Redis/node/external/service edge가 유지되는지 확인한다. 짧은 검증은 다음처럼 실행한다.

```bash
NEFI_SOAK_DURATION_SECONDS=60 make demo-soak
```

환경변수:

- `NEFI_SOAK_DURATION_SECONDS`: 기본 1800초
- `NEFI_SOAK_MAX_DROP_DELTA`: 기본 0
- `NEFI_SOAK_RESTART_NAMESPACES`: 기본 `nefi,nefi-demo,kube-system,calico-system,tigera-operator`
- `NEFI_SOAK_LOCAL_PORT`: 기본 18091
- `NEFI_SOAK_OVERHEAD_OUTPUT`: 기본 `summary`. `full`이면 soak 내부 overhead check의 상세 JSON을 출력한다.
- `NEFI_SOAK_RUN_SMOKE`: 기본 1. 0이면 soak 전후 topology smoke를 생략한다.
- `NEFI_SOAK_SMOKE_WAIT_SECONDS`: 기본 120초
- `NEFI_SOAK_SMOKE_LOCAL_PORT`: 기본 18080
- `NEFI_SOAK_SMOKE_OUTPUT`: 기본 `summary`. `full`이면 soak 전후 smoke의 상세 JSON을 출력한다.
- `NEFI_OVERHEAD_OUTPUT`: `make demo-overhead` 상세 수준. 기본 `full`, `summary`로 줄일 수 있다.
- `NEFI_SMOKE_OUTPUT`: `make demo-test` 상세 수준. 기본 `full`, `summary`로 줄일 수 있다.

## 현재 남은 hardening 방향

- raw payload를 server로 보내지 않도록 HTTP/HTTP2/gRPC enrichment를 agent-side metadata 생성으로 이동한다.
- scanner 주기, conn hint TTL, sender queue, store capacity를 manifest/env/flag로 설정 가능하게 만들지 결정한다.
- 30분 이상 soak test에서 topology smoke, drop delta, CNI/demo/nefi restart, CPU/memory 안정성을 확인한다.
