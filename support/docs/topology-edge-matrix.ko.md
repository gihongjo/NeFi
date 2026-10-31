# topology edge matrix

이 문서는 `/api/v1/topology`가 지원해야 하는 edge 조합을 고정한다. 새 edge source, endpoint type, protocol, metric 필드를 추가할 때는 이 표와 `source/internal/server/api` topology test를 함께 갱신해야 한다.

Pixie 수준의 protocol coverage로 확장하기 위한 단계별 계획은 [protocol-expansion-roadmap.ko.md](protocol-expansion-roadmap.ko.md)에서 관리한다. 새 protocol을 제품 기능으로 추가할 때는 이 문서의 Edge Matrix에 semantic edge, TCP fallback, 병합 edge, UI 표시 기준을 함께 추가한다.

## Endpoint Type

| Type | ID 형식 | 설명 |
| --- | --- | --- |
| `workload` | `<namespace>/<workload>` | ownerReference 기반 workload identity. K8s metadata resolver가 없으면 Pod 이름 heuristic fallback 사용 |
| `service` | `service/<namespace>/<service>` | Kubernetes Service endpoint |
| `node` | `node/<node-name>` | Kubernetes Node endpoint |
| `external_ip` | `<ip>` | Kubernetes 객체로 해석되지 않은 외부 IP |
| `loopback` | `<ip>` | loopback IP |
| `external` | `<name>` | IP로 파싱되지 않는 외부 endpoint fallback |

## Edge Matrix

| ID | Source -> Target | Kind | Observed by | Protocols | Semantic metric | TCP hint | 주요 검증 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| `TM-HTTP-WORKLOAD` | workload -> workload | `traffic_metric` | `metrics` | `http` | 있음 | 없음 | HTTP total/success/error/method_count/latency |
| `TM-HTTP-IPV6-LOOPBACK` | workload -> loopback | `traffic_metric` | `metrics` | `http` | 있음 | 선택 | native IPv6 `remote_addr=::1`, legacy `remote_ip=0`, HTTP status/latency와 loopback endpoint type |
| `TM-HTTP-OPENSSL` | workload -> workload/service/external_ip | `traffic_metric` | `metrics` | `http` | 있음 | 선택 | OpenSSL `SSL_set_fd`, socket-specific custom BIO syscall 또는 제한된 단일-socket fallback으로 fd/remote를 복원한 HTTP/1.x response만 method/path/status/latency로 집계. TLS badge나 plaintext payload는 노출하지 않으며 기본 off canary |
| `TM-GRPC-WORKLOAD` | workload -> workload | `traffic_metric` | `metrics` | `grpc` | 있음 | 없음 | gRPC status/path/latency, pending status 제외 |
| `TM-GRPC-OPENSSL` | workload -> workload/service/external_ip | `traffic_metric` | `metrics` | `grpc` | 있음 | 선택 | OpenSSL에서 fd를 복원하고 bounded reassembly한 HTTP/2 HEADERS/CONTINUATION을 디코딩한 완료 gRPC response만 path/status/stream/latency로 집계. TLS badge, query, plaintext payload는 노출하지 않으며 기본 off canary |
| `TM-DNS-SERVER` | workload -> workload/service/external_ip | `traffic_metric` | `metrics` | `dns` | 있음 | 선택 | DNS qtype/rcode/capped query summary, request-only event 제외 |
| `TM-REDIS-WORKLOAD` | workload -> workload/service | `traffic_metric` | `metrics` | `redis` | 있음 | 선택 | Redis command/OK/ERR/redacted `key_shape`/`key_count`, value/key 원문 미노출 |
| `TM-REDIS-OPENSSL` | workload -> workload/service | `traffic_metric` | `metrics` | `redis` | 있음 | 선택 | fd/remote를 복원한 OpenSSL Redis response만 command/redacted `key_shape`/status/latency로 집계. TLS badge, key/value, plaintext payload는 노출하지 않으며 기본 off canary |
| `TM-POSTGRES-OPENSSL` | workload -> workload/service | `traffic_metric` | `metrics` | `postgresql` | 있음 | 선택 | fd/remote를 복원한 OpenSSL PostgreSQL backend response가 반대 방향 query와 correlation된 경우만 operation/query fingerprint/capped table/status/latency로 집계. TLS badge, SQL 원문, bind 값, plaintext payload는 노출하지 않으며 기본 off canary |
| `TM-MYSQL-OPENSSL` | workload -> workload/service | `traffic_metric` | `metrics` | `mysql` | 있음 | 선택 | fd를 확보한 OpenSSL MySQL response가 반대 방향 query와 correlation된 경우만 operation/fingerprint/capped table/status/latency로 집계. attach 후 demo client 재연결, control 0건, IPv4-mapped 주소의 `remote_addr`/`remote_ip` 일치, SQL/값 미노출을 검증 |
| `TM-SQL-WORKLOAD` | workload -> workload/service | `traffic_metric` | `metrics` | `postgresql` 또는 `mysql` | 있음 | 선택 | SQL operation/query fingerprint/table/status, SQL 원문/bind value 미노출, 기본 off gate |
| `TM-KAFKA-WORKLOAD` | workload -> workload/service | `traffic_metric` | `metrics` | `kafka` | 있음 | 선택 | Kafka api/topic/error summary, record payload/key/value 미노출, 기본 off gate |
| `TM-MESSAGING-WORKLOAD` | workload -> workload/service | `traffic_metric` | `metrics` | `amqp` 또는 `nats` | 있음 | 선택 | correlation된 AMQP broker Ack/Nack, 명시적 오류, NATS request/reply 결과만 집계. broker Ack/reply 수신은 consumer 업무 성공을 의미하지 않음 |
| `OBS-MESSAGING` | workload -> workload/service/external_ip | `protocol_observation` | `protocol_observation` | `amqp` 또는 `nats` | 없음 | 선택 | standalone PUB/SUB/MSG 및 confirm 없는 publish/deliver. observed_count와 capped operation/resource만 표시, 성공률·latency 제외 |
| `MERGED-OBS-TCP` | workload -> workload | `protocol_observation` | `both` | messaging protocol + `tcp` | 없음 | 있음 | 관측 수와 TCP hint 유지, metric으로 승격하지 않음 |
| `MERGED-OBS-RESULT` | workload -> workload | `traffic_metric` | `metrics` 또는 `both` | 관측/결과 protocol | 있음 | 선택 | 확인된 total과 observed_count 분리, confirmed_protocols로 관측 protocol의 latency 조회 차단 |
| `TM-DOCUMENT-CQL-WORKLOAD` | workload -> workload/service | `traffic_metric` | `metrics` | `mongodb` 또는 `cassandra` | 있음 | 선택 | Mongo command/database/collection/status/latency, CQL query fingerprint/keyspace/table/status/latency, document/CQL 원문 미노출, 기본 off gate |
| `TM-SERVICE` | workload -> service | `traffic_metric` | `metrics` | `http` 또는 `grpc` | 있음 | 없음 | Service endpoint type과 `service/<ns>/<name>` ID |
| `TM-NODE` | node -> workload 또는 workload -> node | `traffic_metric` | `metrics` | `http` 또는 `grpc` | 있음 | 선택 | Node endpoint가 workload로 오인되지 않음 |
| `TCP-WORKLOAD` | workload -> workload | `tcp_hint` | `conn_hint` | `tcp` | 없음 | 있음 | `observed_only=true`, metric count 0 |
| `TCP-EXTERNAL-IP` | workload -> external_ip | `tcp_hint` | `conn_hint` | `tcp` | 없음 | 있음 | 외부 IP endpoint type |
| `TCP-LOOPBACK` | workload -> loopback | `tcp_hint` | `conn_hint` | `tcp` | 없음 | 있음 | loopback endpoint type |
| `MERGED-SEMANTIC-TCP` | workload -> workload | `traffic_metric` | `both` | semantic protocol + `tcp` | 있음 | 있음 | semantic count와 TCP hint count 동시 유지 |
| `SVC-BACKEND` | service -> workload | `service_backend` | `service_backend` | 없음 | 없음 | 없음 | Service selector 기반 metadata edge이며 metric처럼 보이지 않음 |

## 공통 불변 조건

- `traffic_metric` edge는 완료된 semantic response event에서만 생성한다. HTTP/gRPC는 기존 전용 필드를, DNS 이후 protocol은 generic semantic metadata를 사용한다.
- standalone AMQP/NATS는 `observed=3`으로 관계를 유지하고 결과 metric에서 분리한다. [messaging-result-semantics.ko.md](messaging-result-semantics.ko.md)에 wire/API/한도/배포 gate를 정의한다. AMQP 정상 close code 200은 metric 후보에서 제외하고 종료된 confirm state를 제거한다. 새 관측 모델의 live canary는 아직 미완료다.
- remote endpoint identity는 canonical IPv4/IPv6 `remote_addr`를 우선 사용하고 legacy `remote_ip`는 IPv4 compatibility로만 유지한다. native IPv6가 서로 다른 external/loopback endpoint로 분리되고 IPv4-mapped IPv6는 IPv4 identity로 합쳐져야 한다.
- TLS는 transport capture source이며 별도 topology protocol이 아니다. OpenSSL HTTP/1.x, HTTP/2 gRPC, Redis, PostgreSQL, MySQL canary도 `protocols[]`에는 각각 `http`, `grpc`, `redis`, `postgresql`, `mysql`만 넣고 fd가 없거나 parser가 확신하지 못한 평문은 edge로 만들지 않는다.
- attach 이전에 성립한 장기 TLS 연결은 `SSL_set_fd` 또는 안전한 socket-specific fd 근거를 확보하지 못하면 semantic으로 승격하지 않는다. MySQL gate는 attach 후 demo client 두 개만 재연결한다. 이 검증을 기존 TLS 연결의 무중단 semantic 지원 근거로 해석하지 않는다.
- `TM-HTTP-OPENSSL`의 live evidence는 Nginx `SSL_set_fd` server event의 workload -> workload edge와 curl/OpenSSL 3.3 `SSL_set0_rbio`/`SSL_set0_wbio` custom BIO client event의 workload -> service edge를 포함한다. custom BIO는 같은 스레드의 socket-specific syscall에서 단일 fd를 확인하거나 fork 상속/PID 미등록 cgroup 허용 process에서 connected socket이 정확히 하나인 IPv4 client path만 이 행의 지원 범위에 포함한다. 두 번째 fd가 관측되면 fail-closed한다.
- `TM-GRPC-OPENSSL`의 live evidence는 Nginx `SSL_set_fd` server event의 workload -> workload edge와 curl/OpenSSL 3.3 custom BIO HTTP/2 client의 workload -> service edge를 포함한다. TLS 호출 사이에 분할된 preface/frame과 HEADERS/CONTINUATION 재조립까지 검증했으며, parser는 frame/header block 16KiB와 cache 1024개/30초 한도를 적용한다.
- `TM-REDIS-OPENSSL`의 live evidence는 target Redis 7.4.8/libssl server workload만 TLS allowlist에 넣은 workload -> workload edge를 포함한다. 같은 image의 control server에는 semantic event/edge가 없었다. request는 agent cache에만 남기고 반대 방향 response가 완료된 경우에만 Redis edge를 만들며, RESP로 인식된 frame은 HTTP/2 parser cache를 만들지 않는다.
- `TM-POSTGRES-OPENSSL`의 live evidence는 target PostgreSQL 16.14/libssl server workload만 TLS allowlist에 넣은 workload -> workload edge를 포함한다. 같은 image의 control server에는 semantic event/edge가 없었고, query는 agent cache에만 남기며 반대 방향 backend response로 완료된 `CREATE`/`INSERT`/`SELECT`만 edge와 latency에 반영했다. Startup/Auth frame은 HTTP/2 state를 만들지 않는다.
- `tcp_hint` edge는 method/status/latency metric을 갖지 않는다.
- `service_backend` edge는 관측된 Service node가 있을 때만 표시한다.
- `workload` endpoint는 K8s ownerReference resolver가 있으면 semantic edge, TCP hint edge, service backend edge, event-only node 모두 같은 workload ID를 사용한다.
- 같은 src/dst에 semantic metric과 TCP hint가 있으면 하나의 edge로 병합하고 `observed_by=both`를 사용한다.
- `observation_sources`, `protocols`, `has_semantic_metrics`, `semantic_count`, `tcp_hint_count`, `method_count`는 UI가 edge 의미를 구분하는 기준 필드다.
- `traffic_metric` edge의 protocol/operation/resource 상세는 edge당 최대 64개 key로 제한한다. cap을 넘으면 `method_count=64`, `method_key_limit=64`, `method_keys_truncated=true`로 표시하고 total/success/error/latency aggregate는 계속 전체 이벤트 기준으로 유지한다.
- `/api/v1/topology/edge/latency`는 edge-level `avg_latency_ms`, `p50_ms`, `p95_ms`, `p99_ms`, latency sample, method summary, scan limit을 별도 metadata로 노출한다. method summary에는 protocol별 allowlist를 통과한 `attributes`와 status distribution인 `status_counts`를 optional로 포함한다. `protocol` query filter가 있으면 matched event, latency sample, method summary, timeseries를 같은 semantic protocol 범위로 제한한다. `tcp` filter는 semantic latency가 없으므로 API를 직접 호출하면 빈 latency detail을 반환하고, UI는 TCP-only filter에서 detail query를 보내지 않은 채 connection hint 설명 상태를 표시한다. `samples_truncated` 또는 `method_summaries_truncated`가 true이면 UI는 상세 일부가 생략됐음을 표시해야 한다.
- namespace filter에서는 application namespace workload/service edge만 남기고, node/external/loopback endpoint는 허용한다.
- system/CNI workload에는 local tracing attach를 하지 않는다. 다만 application workload가 호출한 DNS server 같은 remote endpoint는 관측된 의존성으로 표시될 수 있으며, CNI daemon process를 local source로 만들면 안 된다.

## UI 표시 기준

Topology UI는 edge 의미를 다음 상태로 나눠 표시한다.

| 상태 | 대상 | Graph label | Panel metric 표시 |
| --- | --- | --- | --- |
| `semantic_metric` | `traffic_metric` edge | `HTTP`, `GRPC`, `DNS`, `REDIS`, `SQL`, `KAFKA`, `AMQP`, `NATS`, `MONGO`, `CQL`, 기타 semantic protocol label, `METRIC` | total, success, error, success rate, protocol/operation/resource, latency |
| `tcp_only` | `tcp_hint` edge | `TCP` | TCP hint count와 last seen만 표시. success/latency/method는 표시하지 않음 |
| `protocol_only` | `protocol_observation` edge | `AMQP`, `NATS` | 결과 미확인 관측 수와 capped operation/resource, 선택적 TCP hints/last seen. 성공률·latency 제외 |
| `metadata_only` | `service_backend` edge | `BACKEND` | service selector backend 관계만 표시. request count, success rate, latency는 표시하지 않음 |

`service_backend` edge는 dotted amber line, `tcp_only` edge는 dashed slate line으로 표시한다. 두 edge 모두 traffic success color scale을 사용하지 않는다.
UI summary와 filter label은 TCP hint가 병합된 metric edge와 혼동되지 않도록 `TCP-only` edge 수를 별도로 표시한다. `kind`가 누락됐더라도 `observed_by=service_backend` 또는 `observation_sources`에 `service_backend`가 있으면 UI는 service backend metadata edge로 취급한다.

## 검증 위치

- API matrix: `source/internal/server/api/handler_test.go`, `source/internal/server/api/observations_test.go`
- Demo smoke: `support/scripts/k8s-smoke-test.sh`
- Native IPv6 loopback smoke: `support/scripts/k8s-ipv6-loopback-smoke.sh`, `support/deploy/demo-ipv6-loopback-workload.yaml`, `make demo-ipv6-loopback-test`
- OwnerReference smoke: `support/scripts/k8s-owner-smoke-test.sh`
- Optional protocol demo manifests: `support/deploy/demo-sql-workloads.yaml`, `support/deploy/demo-mysql-live-workloads.yaml`, `support/deploy/demo-kafka-workloads.yaml`, `support/deploy/demo-amqp-workloads.yaml`, `support/deploy/demo-nats-workloads.yaml`, `support/deploy/demo-mongo-workloads.yaml`, `support/deploy/demo-cassandra-workloads.yaml`, `support/deploy/demo-cassandra-live-workloads.yaml`
- UI transform/detail/tooltip policy: `npm --prefix source/ui run test:topology`
- UI topology semantics CI: `make ci-ui-topology`
- UI screenshot review: `make ui-topology-screenshot`
- UI screenshot review with an existing browser: `make ui-topology-screenshot-existing-browser`
- UI screenshot review URL only: `make ui-topology-screenshot-serve`
- UI screenshot review in Linux container: `make ui-topology-screenshot-docker`

`make ui-topology-screenshot`는 기본적으로 `PLAYWRIGHT_BROWSERS_PATH=0`을
사용해 workspace-local Chromium을 설치한 뒤 mock topology를 production
build로 렌더링한다. canvas가 비어 있지 않은지 확인하고, `semantic_metric`,
`tcp_only`, `metadata_only` edge를 각각 선택해 detail panel에서 metric 필드가
올바르게 표시되거나 숨겨지는지 검증한다.
macOS 실행 sandbox가 Chromium의 MachPort launch를 막는 경우에는 screenshot
검증에 한해 `--single-process`로 자동 재시도한다. 이 fallback은 제품 런타임이
아니라 mock topology screenshot review에만 적용된다.

`make ci-ui-topology`는 브라우저 실행 환경이 없는 CI에서도 topology UI의
edge 의미 분류, detail/tooltip field gate, screenshot runner assertion,
production build를 고정한다. 실제 screenshot review를 대체하지는 않는다.

## 선택형 Protocol Smoke

기본 demo smoke는 HTTP, gRPC, DNS, Redis, TCP hint, Service backend edge를
검증한다. 기본 off protocol은 canary node에서 해당 semantic flag를 명시적으로
켠 뒤 선택형 demo smoke로 검증한다.

선택형 protocol의 승격 evidence는 개별 smoke만 보지 않고
`make demo-protocol-validate-gated PROTOCOL=<name>` 경로로 고정한다. 이
경로는 smoke, overhead, 60초 short soak, cleanup summary, CPU/memory budget,
agent BPF protocol filter 원복을 한 번에 확인한다. 아래 `Smoke target`은 문제
분리를 위한 개별 검증 target이며, 현재 클러스터 기준 gated evidence는
2026-07-15 기준 SQL, MySQL live, Kafka, Kafka live, AMQP, NATS, MongoDB,
Cassandra CQL, Cassandra live가 현재 attribute evidence gate를 통과했다.

| Protocol | Enable flag | Demo target | Smoke target | Matrix 기대값 |
| --- | --- | --- | --- | --- |
| PostgreSQL/MySQL | `enable_sql_semantic=true` | `make demo-sql-up` | `make demo-sql-test` | `TM-SQL-WORKLOAD`, `protocols[]`에 `postgresql`/`mysql`, query fingerprint/table summary, SQL 원문 미노출. `PROTOCOL=sql` gated 검증에서 PostgreSQL live DB와 MySQL frame-aware sink의 smoke/overhead/60초 short soak/cleanup이 통과해야 한다. |
| MySQL live server/client canary | `enable_sql_semantic=true` | `make demo-mysql-live-up` | `make demo-mysql-live-test` | 실제 MySQL 8.x server/client 경로에서 `TM-SQL-WORKLOAD`, `protocols[]`에 `mysql`, command/query fingerprint/table summary, SQL 원문 미노출을 검증한다. `PROTOCOL=mysql-live` gated 검증은 MySQL CLI COM_QUERY NUL-prefix parser fallback과 live workload cleanup까지 포함한다. |
| Kafka | `enable_kafka_semantic=true` | `make demo-kafka-up` | `make demo-kafka-test` | `TM-KAFKA-WORKLOAD`, `protocols[]`에 `kafka`, Produce/FETCH topic summary와 producer/consumer direction, payload/key/value 미노출. `PROTOCOL=kafka` gated 검증에서 frame-aware broker sink/producer-consumer trafficgen smoke/overhead/60초 short soak/cleanup이 통과해야 한다. |
| Kafka live broker/client canary | `enable_kafka_semantic=true` | `make demo-kafka-live-up` | `make demo-kafka-live-test` | Redpanda broker와 controlled Python Kafka client 경로에서 `TM-KAFKA-WORKLOAD`, `protocols[]`에 `kafka`, Produce/FETCH topic 또는 topic id summary, producer/consumer direction, payload/key/value 미노출을 검증한다. `rpk`는 topic 생성 init에만 사용한다. `PROTOCOL=kafka-live` gated 검증은 실제 broker/client workload cleanup까지 포함한다. |
| AMQP | `enable_amqp_semantic=true` | `make demo-amqp-up` | `make demo-amqp-test` | `TM-MESSAGING-WORKLOAD`, `protocols[]`에 `amqp`, Basic.Publish routing summary와 producer direction, Basic.Deliver consumer metadata 단위 검증, Basic.Return/Close error status, confirm-mode Ack/Nack latency, body/header/reply-text 미노출. `PROTOCOL=amqp` gated 검증에서 RabbitMQ live buffered-read trafficgen 경로가 통과해야 한다. |
| NATS | `enable_nats_semantic=true` | `make demo-nats-up` | `make demo-nats-test` | `TM-MESSAGING-WORKLOAD`, `protocols[]`에 `nats`, request subject/reply-to/status summary와 latency, PUB/REQUEST producer direction, SUB/MSG consumer direction, body 미노출. `PROTOCOL=nats` gated 검증에서 buffered-read request-reply trafficgen 경로가 통과해야 한다. |
| MongoDB | `enable_mongo_semantic=true` | `make demo-mongo-up` | `make demo-mongo-test` | `TM-DOCUMENT-CQL-WORKLOAD`, `protocols[]`에 `mongodb`, command/database/collection/status/latency summary, document/filter 미노출. `PROTOCOL=mongo` gated 검증에서 buffered-read raw OP_MSG trafficgen smoke/overhead/60초 short soak/cleanup이 통과해야 한다. |
| Cassandra CQL | `enable_cassandra_semantic=true` | `make demo-cassandra-up` | `make demo-cassandra-test` | `TM-DOCUMENT-CQL-WORKLOAD`, `protocols[]`에 `cassandra`, query fingerprint/keyspace/table/status/latency, CQL 원문 미노출. `PROTOCOL=cassandra` gated 검증에서 synthetic CQL sink/trafficgen smoke/overhead/60초 short soak/cleanup이 통과해야 한다. |
| Cassandra CQL live | `enable_cassandra_semantic=true` | `make demo-cassandra-live-up` | `make demo-cassandra-live-test` | 실제 Cassandra server/client 경로에서 `TM-DOCUMENT-CQL-WORKLOAD`, `protocols[]`에 `cassandra`, query fingerprint/keyspace/table/status/latency, CQL 원문 미노출. `PROTOCOL=cassandra-live` gated 검증에서 live server/client trafficgen smoke/overhead/60초 short soak/cleanup이 통과해야 한다. |

AMQP 선택형 smoke는 RabbitMQ endpoint로 confirm-mode publish를 수행해
Confirm.Select, Basic.Publish, Basic.Ack 기반 latency correlation을 검증한다.
Cassandra CQL 선택형 smoke는 경량 sink로 request/response correlation과
latency를 빠르게 검증한다. 운영 승격 전에는 별도 live smoke로 실제
Cassandra server가 query를 accept하는 경로까지 확인한다.

workspace-local Chromium 설치가 어렵거나 이미 설치된 Chromium 계열 브라우저를
사용하려면 `make ui-topology-screenshot-existing-browser`를 사용한다. 예:

```sh
NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH="/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" make ui-topology-screenshot-existing-browser
```

Playwright channel을 지원하는 환경에서는
`NEFI_TOPOLOGY_SCREENSHOT_CHANNEL=chrome make ui-topology-screenshot-existing-browser`
처럼 channel을 지정할 수 있다.

macOS sandbox가 Chromium 실행을 막는 환경에서는
`make ui-topology-screenshot-docker`를 사용한다. 이 target은 Playwright Linux
container 안에서 `npm ci`, production build, screenshot review를 수행하며,
host의 `source/ui/node_modules`는 Docker volume으로 분리한다.

브라우저 실행 환경만 막혀 있고 production build와 mock API를 직접 확인해야
하면 `make ui-topology-screenshot-serve`를 사용한다. 이 target은 같은 mock
topology와 production build를 `http://127.0.0.1:18082/topology?__nefi_test=1`
로 제공하며, 일반 브라우저 또는 별도 browser automation 세션에서 graph와
detail panel을 확인할 수 있게 한다. 포트가 충돌하면
`NEFI_TOPOLOGY_SCREENSHOT_PORT=<port> make ui-topology-screenshot-serve`로
바꿔 실행한다.
