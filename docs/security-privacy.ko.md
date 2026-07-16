# 보안/프라이버시 운영 기준

이 문서는 nefi MVP 이후 운영 배포에서 API/UI/WebSocket 접근 경로, gRPC collector write 경로, 민감정보 노출 범위를 판단하기 위한 기준이다. 현재 nefi 자체 인증 기능은 없다. 따라서 운영 노출은 Kubernetes 접근 제어, port-forward, 내부 네트워크 정책, 인증 프록시 같은 외부 통제에 의존한다.

## 기본 원칙

- nefi UI/API/WebSocket은 topology metadata를 노출한다. raw payload가 없더라도 namespace, workload 이름, path, status, latency는 민감 정보가 될 수 있다.
- 기본 배포는 HTTP/API/UI/WebSocket용 `nefi-server` Service와 gRPC collector용 `nefi-collector` Service를 분리한다. 두 Service 모두 `ClusterIP`이며 외부 공개 endpoint로 직접 노출하지 않는다.
- 운영 기본 접근 방식은 권한 있는 운영자의 `kubectl port-forward` 또는 내부망 전용 접근이다.
- cross-origin UI/API 배포는 `--allowed-origins`로 허용 origin을 좁힌 경우에만 사용한다.
- 외부 노출이나 다중 운영자 접속이 예상되면 `--websocket-max-clients`로 `/ws` 장기 연결 상한을 설정하고 canary에서 먼저 검증한다.
- 인터넷 공개 ingress는 nefi 자체 기능만으로는 허용하지 않는다. TLS, 인증, 인가, 감사 로그가 있는 외부 인증 프록시 뒤에서만 검토한다.
- gRPC collector `9090`은 agent가 event와 telemetry를 쓰는 경로다. 운영에서는 `nefi-agent` Pod만 접근하도록 NetworkPolicy 또는 동등한 네트워크 통제를 검토한다.
- agent는 `privileged`, `hostPID`, `hostNetwork`가 필요하므로 system/CNI namespace 제외와 gRPC uprobe opt-in 정책을 완화하지 않는다.

## 접근 경로 정책

| 접근 경로 | 상태 | 조건 |
| --- | --- | --- |
| `kubectl port-forward -n nefi svc/nefi-server ...` | 권장 기본값 | Kubernetes RBAC으로 port-forward 권한을 가진 운영자에게만 허용한다. |
| Cluster 내부 `ClusterIP` 접근 | 허용 | 내부 운영망 또는 제한된 namespace에서만 접근한다. NetworkPolicy를 도입하는 경우 nefi UI/API 접근 source를 제한한다. |
| 내부 ingress | 조건부 허용 | TLS와 외부 인증/인가가 있어야 한다. `--allowed-origins`는 실제 UI origin만 허용한다. |
| 공개 ingress | 기본 금지 | 인증 프록시, TLS, 감사 로그, 접근자 그룹 제한, 민감 필드 노출 review 없이는 사용하지 않는다. |
| `LoadBalancer`/`NodePort` 직접 노출 | 금지 | 인증 없는 HTTP/API/WebSocket endpoint가 클러스터 외부로 노출된다. |
| gRPC collector `9090` | 내부 agent 전용 | `nefi-collector` Service로만 제공하고 외부 ingress, `NodePort`, `LoadBalancer`로 노출하지 않는다. NetworkPolicy를 도입하는 경우 source를 `nefi-agent`로 제한한다. |

## 노출 데이터 범위

REST API와 WebSocket에서 허용되는 정보:

- namespace, pod/workload, node 이름
- remote endpoint 이름, canonical IPv4/IPv6 address, port, endpoint kind
- HTTP method/path-only/status/content-type. Query string은 agent 단계에서 제거하고 path는 길이 제한한다.
- gRPC path-only/status/stream id. Query string은 agent 단계에서 제거하고 path는 길이 제한한다.
- DNS qtype, capped/redacted query name, rcode
- Redis command, redacted key shape, OK/ERR status
- SQL operation, non-reversible query fingerprint, capped table metadata, SQLSTATE/error code
- Kafka api key, capped topic 또는 topic id, producer/consumer direction, error code
- AMQP exchange/routing key, NATS subject/queue, producer/consumer direction, protocol command/status
- MongoDB command/database/collection, Cassandra operation/query fingerprint/keyspace/table/status
- latency, success/error aggregate
- agent/server drop, BPF reserve failure, gRPC attach 상태

gRPC collector `9090`은 조회 API가 아니라 쓰기 경로다. 인증 없는 임의 client가 접근하면 fake event/telemetry로 topology를 오염시키거나 store/server pressure를 만들 수 있으므로 노출 범위를 API/UI보다 더 좁게 본다. collector write path의 agent identity 선택지는 [collector-write-path-security.ko.md](collector-write-path-security.ko.md)를 기준으로 판단한다.

노출하지 않아야 하는 정보:

- raw payload bytes
- HTTP body, HTTP query string, gRPC message body, authorization header, cookie, token
- DNS full packet, unbounded raw query name list
- Redis full key, value, MONITOR payload
- SQL 원문, bind value, row/document payload
- Kafka record payload, key/value, headers 원문
- AMQP/NATS message body, AMQP headers, unbounded routing metadata
- MongoDB document/filter/update body, Cassandra CQL 원문/bind value
- TLS plaintext payload
- `/proc` 경로, host filesystem 내부 경로
- 불필요한 process environment, command argument, secret mount 정보

현재 보장:

- 기본 manifest는 `--send-payload=true`를 사용하지 않는다.
- agent 바이너리는 `--send-payload=true`가 지정돼도 `NEFI_UNSAFE_ALLOW_SEND_PAYLOAD=1`이 없으면 시작을 거부한다.
- agent 바이너리는 `--log-payload=true`가 지정돼도 `NEFI_UNSAFE_ALLOW_LOG_PAYLOAD=1`이 없으면 시작을 거부한다.
- agent sender는 `SendPayload=false`일 때 `TraceEvent.Payload`를 전송하지 않는다.
- TLS uprobe가 캡처한 복호화 평문은 `SendPayload=true` unsafe debug 경로에서도 전송하지 않는다. OpenSSL HTTP/1.x와 HTTP/2 gRPC canary는 구조화된 method/path/status/latency 또는 gRPC path/status/stream/latency만 전송하며 query string은 agent에서 제거한다.
- TLS uprobe는 기능 flag 외에도 `nefi.io/tls-uprobe=enabled` metadata 또는 `--tls-uprobe-targets=namespace/workload`가 필요하다. scanner와 독립 BPF PID/cgroup allowlist가 같은 opt-in 범위를 적용하며, 빈 target은 fail-closed다. 허용 parent에서 fork된 child는 allowlist를 즉시 상속한다. 단일 connected socket fallback은 이 child 또는 PID 미등록 cgroup 허용 process에만 적용하고, scanner가 직접 등록한 장기 실행 PID에는 적용하지 않으며, 서로 다른 두 번째 socket이 보이면 fd 추론을 중단한다.
- agent sender, collector 저장 경로, REST API, WebSocket event serialization은 protocol registry의 semantic attribute allowlist를 적용해 `payload`, `body`, `query`, `document`, `headers` 같은 원문성 key를 노출하지 않는다.
- protocol registry의 redaction policy는 HTTP/gRPC path-only와 non-HTTP metadata-only 노출 기준을 구분하며, 새 protocol은 redaction policy 없이 semantic protocol로 추가하지 않는다.
- agent sender, collector 저장 경로, topology aggregation, REST API, WebSocket event serialization은 `semantic_operation`, `semantic_resource`, `semantic_status` 값을 trim하고 최대 256바이트 + `...` suffix로 제한한다.
- topology edge의 protocol/operation/resource key set은 edge별 64개 (`model.SemanticOperationResourceKeyLimit`)로 제한하고, cap에 도달하면 aggregate는 유지하되 상세 key 일부가 생략됐음을 표시한다.
- HTTP/gRPC path는 agent 단계에서 query string을 제거하고 최대 256바이트 + `...` suffix로 제한한다.
- collector는 agent-side metadata를 우선 신뢰하며, compatibility/debug payload가 들어와도 metadata가 있으면 payload parser를 건너뛰고 store 저장 전 `Payload`를 제거한다.
- `/api/v1/events`와 `/ws` serialization에는 payload 필드가 없다.

남은 주의점:

- HTTP/gRPC path query string은 제거되지만, path segment 자체가 고객 ID, 계정 ID, token-like 값을 포함할 수 있다.
- DNS query name도 tenant, internal service, account fragment를 포함할 수 있으므로 cap/redaction 정책을 유지한다.
- Redis command는 허용하지만 key/resource는 shape만 표시하고 value는 전송하지 않는다.
- SQL semantic은 기본 off이며, 켜더라도 query 원문이 아닌 hash fingerprint와 capped table metadata만 전송한다.
- Kafka semantic은 기본 off이며, 켜더라도 topic 또는 topic id와 producer/consumer direction은 길이 제한/문자 제한 후 표시하고 record payload/key/value는 전송하지 않는다.
- AMQP/NATS semantic은 기본 off이며, 켜더라도 routing key/subject/queue와 producer/consumer direction은 길이 제한/문자 제한 후 표시하고 message body는 전송하지 않는다.
- MongoDB/Cassandra semantic은 기본 off이며, MongoDB는 command/database/collection만, Cassandra는 CQL hash fingerprint/keyspace/table/status만 전송한다.
- Topology/Latency UI detail은 server allowlist를 통과한 attributes도 protocol별 표시 allowlist로 한 번 더 제한한다.
- Dashboard protocol filter는 endpoint metric 행만 좁히며 protocol-specific attributes나 raw payload를 새로 표시하지 않는다.
- topology metadata는 organization 내부 구조를 드러낸다.
- 로그에 payload를 출력하는 `--log-payload=true`는 운영에서 사용하지 않고, canary/debug에서도 `NEFI_UNSAFE_ALLOW_LOG_PAYLOAD=1` 없이는 시작할 수 없다.
- parser 회귀 확인을 위한 `--send-payload=true`는 canary/debug에서만 짧게 사용하고, 반드시 `NEFI_UNSAFE_ALLOW_SEND_PAYLOAD=1`을 명시한 뒤 결과 공유 전에 payload 포함 여부를 확인한다.

## RBAC와 권한 검토

agent:

- ServiceAccount: `nefi-agent`
- ClusterRole: Pod, Service, Node `list`
- runtime 권한: `privileged`, `hostPID`, `hostNetwork`, hostPath `/sys/kernel/debug`, `/sys/fs/bpf`, `/lib/modules`, `/usr/src`

server:

- ServiceAccount: `nefi-server`
- ClusterRole: Pod, Service, ReplicaSet `get`, `list`, `watch`
- Service: `nefi-server` `ClusterIP` port `8080` HTTP/API/UI, `nefi-collector` `ClusterIP` port `9090` gRPC collector

운영 검토 기준:

- agent 권한은 노드 eBPF 관측 때문에 강하다. 배포 namespace와 image provenance를 고정한다.
- server 권한은 topology backend edge, namespace/source 판단, Deployment owner chain 계산에 필요한 read-only 범위로 유지한다. Job/StatefulSet/DaemonSet은 Pod ownerReference에서 직접 계산한다.
- gRPC collector `9090`은 `nefi-collector` Service에만 열고 운영 접근 주체는 `nefi-agent`로 제한한다. 현재 코드 경로에 agent 인증이 없으므로 NetworkPolicy, namespace 격리, image provenance를 우선 통제한다.
- gRPC uprobe target에 system/CNI namespace를 넣지 않는다.
- `exclude_namespaces`에서 system/CNI namespace를 제거하지 않는다.

## 로그와 진단 출력

허용:

- agent/server counter
- drop/reserve-failure delta
- attach success/failure/retry count
- namespace/workload 단위 topology 상태
- resolver 오류 문자열

금지:

- payload dump
- authorization/cookie/token header
- full request/response body
- secret, config, environment value

운영 troubleshooting 문서나 이슈에 로그를 첨부할 때는 다음을 확인한다.

```bash
rg -n "Authorization|Cookie|token|secret|payload|BEGIN|PRIVATE KEY" <log-file>
```

## 검증 체크리스트

코드/테스트:

```bash
GOCACHE=/tmp/nefi-gocache go test ./internal/agent/grpc ./internal/server/collector ./internal/server/api ./internal/server/hub ./internal/semantic/...
scripts/ci/test-linux-agent.sh
scripts/ci/test-deploy-verifier.sh
git diff --check
```

manifest:

```bash
kubectl kustomize deploy > /tmp/nefi-deploy-base.yaml
kubectl kustomize deploy/overlays/canary > /tmp/nefi-deploy-canary.yaml
kubectl kustomize deploy/overlays/prod > /tmp/nefi-deploy-prod.yaml
rg -n -- "--send-payload" /tmp/nefi-deploy-*.yaml deploy
```

기대 결과:

- `--send-payload`가 기본 manifest와 render 결과에 없다.
- `--log-payload=false`가 유지된다.
- `--enable-openssl-uprobe=false`, `--dangerously-enable-gotls-uprobe=false`가 유지된다.
- `nefi-server` Service는 `ClusterIP`이며 HTTP/API/UI `8080`만 노출한다.
- `nefi-collector` Service는 `ClusterIP`이며 collector `9090`만 노출한다.
- `nefi-collector`는 `NodePort`나 `LoadBalancer`로 노출하지 않는다.
- `grpc_uprobe_targets`에 system/CNI namespace가 없다.

클러스터 검증:

```bash
make deploy-verify
make demo-test
make demo-overhead
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
```

`make demo-test`는 HTTP/gRPC/DNS/Redis/node/external/service edge뿐 아니라 `/api/v1/events`와 `/ws` 메시지에 raw payload 필드, unsafe semantic attribute key, 대표 민감 fragment가 노출되지 않는지도 함께 확인한다.

API/WebSocket 확인:

- `/api/v1/events` 응답에 `payload` 필드가 없다.
- `/api/v1/events` 응답의 `semantic_attributes`에는 registry allowlist 밖의 `payload`, `body`, `query`, `document`, `headers`, `filter` 같은 key가 없다.
- `/ws` event message에 `payload` 필드가 없다.
- `/ws` event message의 `semantic_attributes`도 같은 allowlist 기준을 통과한다.
- 응답 본문에 payload byte, authorization/cookie/token 문자열이 없다.
- `/api/v1/agents`는 counter와 상태만 노출하고 payload를 포함하지 않는다.
- `/api/v1/agents`의 telemetry diagnostic 문자열과 gRPC uprobe target/reason에
  host `/proc/<pid>/...` 경로가 들어와도 `[redacted-proc-path]`로 치환한다.
- `/api/v1/topology`는 graph metadata와 aggregate만 노출한다.
- collector `9090`은 API 응답을 제공하지 않지만 임의 write를 받을 수 있는 경로다. 운영 노출 전 접근 source와 fake event 주입 가능성을 별도로 검토한다.

## 운영 노출 결정 기준

운영자는 다음 질문에 모두 답할 수 있어야 UI/API를 노출할 수 있다.

- 누가 nefi UI/API에 접근할 수 있는가.
- 누가 `nefi-collector:9090` collector에 연결할 수 있는가.
- 접근 로그는 어디에 남는가.
- 외부 노출 경로에 TLS와 인증/인가가 있는가.
- WebSocket 장기 연결 수 상한을 둘 필요가 있는가.
- topology metadata가 조직 내부 구조로 간주될 때 공유 범위가 적절한가.
- path/method/status/latency가 개인정보나 tenant 정보를 포함할 가능성이 있는가.
- `--send-payload`, `--log-payload`, TLS uprobe가 운영에서 꺼져 있는가.

이 질문 중 하나라도 불명확하면 `ClusterIP`와 `kubectl port-forward` 기준으로 되돌린다.
