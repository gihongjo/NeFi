# nefi protocol 확장 로드맵

이 문서는 nefi가 현재 HTTP/gRPC/DNS/Redis/TCP 중심 topology에서 Pixie 수준의 protocol coverage로 확장하기 위해 필요한 기반 기능, protocol별 구현 항목, server/API/UI 시각화 변경, 검증 기준을 정리한다.

기준 protocol 목록은 Pixie의 공식 지원 목록을 참고한다: HTTP, HTTP2/gRPC, DNS, Redis, MySQL, PostgreSQL, Kafka, AMQP, NATS, MongoDB, Cassandra. 참고 문서: [Pixie Data Sources](https://docs.px.dev/about-pixie/data-sources/).

이 문서는 2026-06-18의 최초 protocol expansion gap 분석에서 시작했고,
2026-06-30 선택형 protocol canary 재검증 결과를 반영한다. 로드맵 최초
기준에서는 topology 제품 protocol을 `http`, `grpc`, `tcp` 3개로 보았다.
BPF protocol enum에는 MySQL, CQL, PgSQL, DNS, Redis, NATS, Mongo, Kafka,
AMQP 번호가 이미 있었지만, agent 이벤트 루프와 semantic pipeline에서 제품
기능으로 안정적으로 쓰는 경로는 HTTP/gRPC 중심이었다.

현재 구현은 DNS/Redis 기본 semantic path와
SQL/Kafka/AMQP/NATS/MongoDB/Cassandra의 기본 off canary pipeline까지 진행된
상태다. 따라서 아래의 순서는 “무엇을 처음부터 만들 것인가”가 아니라
“Pixie-like coverage를 metadata-only 정책으로 어떤 순서로 검증하고 운영
승격할 것인가”를 의미한다.

## 기본 방향

nefi의 확장 방향은 full-body tracing이 아니라 metadata-only semantic topology다.

- raw payload, SQL 원문, message body, Redis value, Kafka payload, AMQP/NATS body, MongoDB document, Cassandra CQL 원문은 agent 밖으로 보내지 않는다.
- protocol parser는 topology와 latency 판단에 필요한 구조화 metadata만 만든다.
- metadata도 cardinality와 민감도 기준으로 제한한다. query name, key, topic, subject, table, collection 같은 값은 cap, redaction, fingerprint를 기본으로 한다.
- HTTP/gRPC path는 path-only로 전송한다. query string은 agent 단계에서 제거하고 path 길이는 cap을 적용한다.
- 새 protocol은 canary에서 명시 flag로 켜고, drop/reserve failure와 CPU/memory 기준을 통과한 뒤 기본 활성화 여부를 결정한다.
- TLS 위 protocol parsing은 plaintext protocol parser와 redaction 정책이 먼저 안정화된 뒤 별도 단계로 검토한다.

## 현재 상태

현재 `/api/v1/topology`의 기본 활성 protocol label은 다섯 가지다. SQL, Kafka, AMQP, NATS, MongoDB, Cassandra semantic은 구현되어 있지만 각각의 opt-in flag가 켜진 agent에서만 추가된다.

| Protocol | 현재 의미 | Semantic metric |
| --- | --- | --- |
| `http` | HTTP/1.x request/response metadata | method, path, status, latency |
| `grpc` | HTTP/2/gRPC 또는 Go gRPC uprobe metadata | gRPC path, status, latency |
| `dns` | DNS request/response metadata-only 1차 pipeline. response는 pending query와 반대 방향일 때만 latency를 닫아 같은 방향 response-like packet 오인을 줄인다 | qtype, capped query name, rcode, latency |
| `redis` | Redis RESP metadata-only 1차 pipeline. response는 pending request와 반대 방향일 때만 latency를 닫고, command-like bulk array response도 같은 direction-aware rule을 적용해 Redis array response 오인을 줄인다 | command, redacted `key_shape`, `key_count`, OK/ERR/ARRAY, latency |
| `postgresql` | PostgreSQL simple query/Parse/Bind/Execute metadata-only 1차 pipeline, statement/portal hash key 기반 execute fingerprint correlation, direction-aware response matching, MsgType 기반 frontend/backend `E` frame disambiguation, 기본 off. 2026-06-18 PostgreSQL live DB optional smoke, SQL overhead gate, 60초 short soak 통과. 2026-07-01 현재 클러스터 gated evidence 경로 통과 | operation, query fingerprint 또는 prepared execution marker fallback, capped table metadata, SQLSTATE, latency |
| `mysql` | MySQL COM_QUERY/COM_STMT_PREPARE/COM_STMT_EXECUTE metadata-only 1차 pipeline, prepare OK statement id 기반 execute fingerprint correlation, direction-aware response matching, 기본 off. 2026-06-18 MySQL frame-aware sink optional smoke, SQL overhead gate, 60초 short soak 통과. 2026-06-30 실제 MySQL 8.x server/client live canary smoke, overhead gate, 60초 short soak 통과. 2026-07-01 현재 클러스터 SQL과 MySQL live gated evidence 경로 통과 | operation, query fingerprint 또는 prepared execution marker fallback, capped table metadata, error code/SQLSTATE, latency |
| `kafka` | Kafka Produce/FETCH metadata-only 1차 pipeline, legacy/flexible frame 일부 지원, 기본 off. BPF inference는 Kafka API version 16까지 수용하고, flexible Fetch v13+의 topic UUID 경로는 `topic:id:<uuid>` metadata로 fallback한다. 2026-06-18 Kafka frame-aware optional smoke, overhead gate, 60초 short soak 통과. 2026-06-30 `protocol-20260630-3fc2344` image 기준 optional smoke, overhead gate, 60초 short soak 재통과. 2026-07-01 현재 클러스터 Kafka와 Kafka live broker/client gated evidence 경로 통과. Kafka live는 Redpanda broker와 controlled Python Kafka client를 사용한다 | api key, capped topic 또는 topic id, producer/consumer direction, error code, latency |
| `amqp` | AMQP Basic.Publish/Deliver/Return/Close metadata-only parser/enricher와 confirm-mode publish latency correlation 구현, 기본 off. Basic.Ack/Nack confirm은 pending publish와 반대 방향일 때만 request latency를 닫아 consumer ack 오인을 줄인다. 2026-06-18 RabbitMQ live optional smoke, overhead gate, 60초 short soak 통과. 2026-06-30 `protocol-20260630-3fc2344` image 기준 optional smoke, overhead gate, 60초 short soak 재통과. 2026-07-01 현재 클러스터 gated evidence 경로 통과 | publish/deliver, producer/consumer direction, capped exchange/routing key, return/close error status, Ack/Nack latency |
| `nats` | NATS PUB/SUB/MSG metadata-only 1차 pipeline, request-reply latency correlation, 기본 off. reply `MSG`는 pending request와 반대 방향일 때만 request latency를 닫아 같은 방향 message 오인을 줄인다. parser는 알려진 control line 뒤만 스캔하고 unknown/body fragment 뒤의 protocol-looking line은 semantic으로 승격하지 않는다. 2026-06-18 NATS live optional smoke, overhead gate, 60초 short soak 통과. 2026-06-30 `protocol-20260630-3fc2344` image 기준 optional smoke, overhead gate, 60초 short soak 재통과. 2026-07-01 현재 클러스터 gated evidence 경로 통과 | publish/subscribe/message/request, producer/consumer direction, capped subject/reply-to, OK/error status, latency |
| `mongodb` | MongoDB OP_MSG/OP_QUERY command metadata-only 1차 pipeline, direction-aware response matching, 기본 off. 2026-06-18 MongoDB live optional smoke, overhead gate, 60초 short soak 통과. 2026-06-30 `protocol-20260630-3fc2344` image 기준 optional smoke, overhead gate, 60초 short soak 재통과. 2026-07-01 현재 클러스터 optional smoke, overhead gate, 60초 short soak와 gated evidence 경로 재통과 | command, capped database/collection, status, latency |
| `cassandra` | Cassandra CQL QUERY/PREPARE/EXECUTE metadata-only 1차 pipeline, prepared id hash 기반 execute fingerprint correlation, direction-aware response matching, 기본 off. 2026-06-18 synthetic CQL optional smoke/overhead gate/60초 short soak와 live Cassandra optional smoke/overhead gate/60초 short soak 통과. 2026-06-30 `protocol-20260630-3fc2344` image 기준 synthetic CQL과 live Cassandra optional smoke, overhead gate, 60초 short soak 재통과. 2026-07-01 현재 클러스터 synthetic CQL과 live Cassandra optional smoke, overhead gate, 60초 short soak 재통과. 2026-07-01 현재 클러스터 synthetic CQL과 live Cassandra gated evidence 경로 통과 | operation, query fingerprint 또는 prepared execution marker fallback, capped keyspace/table, status, latency |
| `tcp` | established socket connection hint | 없음 |

BPF protocol enum에는 이미 Pixie-compatible 번호가 정의되어 있다.

| 번호 | 이름 | 현재 제품 사용 상태 |
| --- | --- | --- |
| 1 | HTTP | semantic metric 사용 |
| 2 | HTTP2 | gRPC semantic 보조 경로로 사용 |
| 3 | MySQL | metadata-only semantic pipeline 1차 연결, `--enable-sql-semantic` 기본 off |
| 4 | CQL | metadata-only semantic pipeline 1차 연결, `--enable-cassandra-semantic` 기본 off |
| 5 | PgSQL | metadata-only semantic pipeline 1차 연결, `--enable-sql-semantic` 기본 off |
| 6 | DNS | metadata-only semantic pipeline 1차 연결, 기본 demo smoke와 `demo-soak` 기준에 포함 |
| 7 | Redis | metadata-only semantic pipeline 1차 연결, 기본 demo smoke와 `demo-soak` 기준에 포함 |
| 8 | NATS | metadata-only semantic pipeline 1차 연결, `--enable-nats-semantic` 기본 off |
| 9 | Mongo | metadata-only semantic pipeline 1차 연결, `--enable-mongo-semantic` 기본 off |
| 10 | Kafka | Produce/FETCH legacy/flexible frame metadata-only semantic pipeline 1차 연결, `--enable-kafka-semantic` 기본 off |
| 12 | AMQP | metadata-only semantic pipeline 1차 연결, `--enable-amqp-semantic` 기본 off |
| 13 | TLS | uprobe 구현 존재, 기본 manifest off |
| 14 | GRPC_HDR | Go gRPC uprobe semantic metric 사용 |

현재 agent 이벤트 루프는 HTTP, HTTP2, DNS, Redis, GRPC header를 기본 경로로 server에 보낸다. PostgreSQL/MySQL은 `--enable-sql-semantic`, Kafka는 `--enable-kafka-semantic`, AMQP는 `--enable-amqp-semantic`, NATS는 `--enable-nats-semantic`, MongoDB는 `--enable-mongo-semantic`, Cassandra는 `--enable-cassandra-semantic`을 켠 경우에만 BPF/user-space filter에 포함한다. main tracepoint BPF에는 같은 설정을 `protocol_enable_mask`로 주입해 opt-in protocol이 꺼진 경우 해당 protocol parser와 ringbuf submit을 건너뛴다. TLS는 main syscall protocol mask의 기본 대상이 아니며, OpenSSL/GoTLS uprobe를 명시적으로 켠 canary 경로에서만 별도 overhead 검증 대상으로 본다. opt-in protocol이 켜져 있어도 semantic metadata가 없는 control/state-only frame은 agent가 correlation state 갱신에만 사용하고 server/store/API/WebSocket으로 보내지 않는다. 이후 작업은 protocol별 demo, live smoke, overhead 승격 검증을 확장하는 단계다.

## 공통 기반 작업

### Protocol registry

protocol별 분산 상수를 줄이기 위해 registry를 둔다.

| 필드 | 용도 |
| --- | --- |
| protocol id | BPF/model/proto numeric protocol 값 |
| API label | topology `protocols[]`에 들어갈 소문자 label |
| badge label | graph edge badge와 detail chip에 쓰는 짧은 label |
| filter label | protocol filter에서 구분성을 높이기 위한 label. 예: badge는 `SQL`, filter는 `PostgreSQL`/`MySQL` |
| category | `http`, `grpc`, `dns`, `cache`, `database`, `queue`, `document`, `tcp` |
| parser | `internal/semantic/<protocol>parse` parser |
| redaction policy | 원문 금지, segment masking, hash/fingerprint, allowlist 여부 |
| cardinality cap | edge별 resource/operation key cap |
| attribute allowlist | latency/detail UI에 표시할 protocol-specific metadata key |
| default enable | 기본 on/off, canary flag, 운영 승격 조건 |

현재 Go 경로는 `internal/model/protocol.go`의 protocol registry가 BPF protocol id, API semantic label, display label, category, main tracepoint 여부, default enable 상태, opt-in group, parser package, redaction policy, protocol attribute allowlist, edge별 protocol/operation/resource key cap을 관리한다. edge cap 기본값은 `model.SemanticOperationResourceKeyLimit`이며, aggregator는 이 registry 정책을 참조한다. agent의 user-space protocol filter와 BPF `protocol_enable_mask`, server topology protocol order, latency detail attribute allowlist는 이 registry를 기준으로 맞춘다. UI의 `ui/src/lib/protocols.js`도 같은 label/order, attribute allowlist, operation/resource key cap, attribute value cap 상수를 유지해야 하며, `scripts/ci/test-protocol-registry-drift.sh` 또는 `make ci-protocol-registry-drift`가 Go/JS protocol filter drift, registry/UI protocol attribute allowlist drift, key cap drift, value cap drift를 CI에서 비교한다. Parser package와 redaction policy는 `internal/model` registry 테스트로 고정한다.

### BPF protocol gate

default-off protocol은 agent가 읽은 뒤 버리는 데 그치지 않고 main tracepoint BPF의 `protocol_enable_mask`에서도 꺼야 한다.

- 기본 mask는 HTTP, HTTP2, DNS, Redis만 포함한다.
- SQL, Kafka, AMQP, NATS, MongoDB, Cassandra CQL은 각각의 enable flag가 켜진 agent에서만 mask에 포함한다.
- Go gRPC header protocol과 TLS uprobe protocol은 별도 uprobe 경로이므로 main tracepoint BPF mask에는 포함하지 않는다.
- agent event loop도 `ProtoTLS`는 TLS uprobe flag가 켜진 경우에만, `ProtoGRPCHeader`는 gRPC uprobe flag가 켜진 경우에만 수용한다.
- disabled protocol은 protocol-specific inference branch와 ringbuf reserve/submit을 건너뛰어 canary 이전 오버헤드를 낮춘다.
- 활성화된 opt-in protocol이라도 AMQP Confirm.Select처럼 latency correlation state에만 필요한 frame은 agent 내부에서 소비하고, 구조화 semantic metadata가 만들어진 이벤트만 server 전송 대상으로 삼는다.
- protocol별 enable 전후 overhead 검증은 `events_read/sent`, `events_filtered`, `bpf_main_events_submitted`, `bpf_main_ringbuf_reserve_failed`, CPU/memory delta를 함께 본다.

2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` live 검증에서
기본 agent 로그의 `BPF protocol filter`는 `HTTP,HTTP2,DNS,Redis`로 확인됐다.
같은 run에서 SSL/TLS uprobe는 disabled 상태였고, 기본 smoke는 HTTP/gRPC/DNS/Redis
edge를 통과했으며 30초 overhead summary는 `bpf_ssl_events_submitted=0`,
`bpf_ssl_ringbuf_reserve_failed=0`, `bpf_main_ringbuf_reserve_failed=0`,
`events_dropped=0`, server drop 0을 보고했다.

### Generic semantic metadata

HTTP/gRPC 전용 필드와 별개로 non-HTTP protocol을 담을 공통 metadata를 사용한다.

| 필드 | 의미 |
| --- | --- |
| `semantic_protocol` | `dns`, `redis`, `postgresql`, `mysql`, `kafka`, `amqp`, `nats`, `mongodb`, `cassandra` |
| `operation` | command, SQL operation, Kafka API, DNS query type 등 |
| `resource` | redacted query name, key shape, table, topic, queue, subject, collection 등 |
| `status` | protocol status, response code, SQLSTATE, error code, rcode 등 |
| `success` | protocol별 성공 여부 |
| `latency_ns` | request-response correlation 결과 |
| `attributes` | UI summary에 필요한 제한된 key-value metadata |
| `truncated` | cardinality나 길이 제한으로 상세가 생략됐는지 |

`TraceEvent`의 raw payload는 계속 비활성 기본값을 유지한다. parser 회귀 확인을 위한 debug payload 경로가 필요하더라도 canary/debug 전용으로 문서화하고 운영 기본 경로에는 넣지 않는다.

### Parser와 correlation

protocol parser는 payload 전체 보관이 아니라 request/response metadata를 만드는 데 집중한다.

- parser 패키지는 `internal/semantic/<protocol>parse`로 분리한다.
- parser 입력은 최대 캡처 바이트이며, truncated frame을 실패가 아닌 partial metadata로 처리할 수 있어야 한다.
- request-response correlation key는 `(pid, fd)` 또는 protocol correlation id를 사용한다.
- cache TTL, cleanup interval, max entries를 protocol별로 제한한다.
- parser가 확신하지 못하는 frame은 semantic metric으로 승격하지 않고 TCP-only edge로 남긴다.

현재 agent semantic enricher는 HTTP, gRPC, DNS, Redis, SQL, Kafka, AMQP confirm-mode publish, NATS request-reply, MongoDB, Cassandra CQL, HPACK decoder cache에 TTL과 hard cap을 적용해 one-way traffic이나 응답 누락이 있어도 correlation cache가 무제한 증가하지 않게 한다. AMQP 1차 parser는 Basic.Return/Channel.Close/Connection.Close error status를 standalone metadata-only로 만들고, Confirm.Select가 관측된 채널에서는 Basic.Publish를 Basic.Ack/Basic.Nack과 매칭해 latency를 계산한다. NATS 일반 PUB/SUB/MSG는 standalone metadata-only 경로를 유지한다.

### Server aggregation과 API

server aggregator는 기존 edge summary 모델을 유지하되 non-HTTP protocol을 같은 semantic edge로 합친다.

- topology edge의 `protocols[]`에 protocol label을 추가한다.
- `total`, `success`, `error`, `success_rate`, `avg_latency_ms`, `semantic_count`, `method_count`는 protocol 공통 metric으로 유지한다.
- method/path summary는 `operation/resource/status` summary로 확장한다.
- `/api/v1/stats`와 WebSocket stats의 endpoint 집계 키는 `namespace/pod/protocol/operation/resource`로 둔다. 같은 workload에서 HTTP `GET /x`와 Redis `GET /x`처럼 operation/resource 문자열이 겹쳐도 서로 합쳐지지 않아야 한다.
- topology edge의 `method_count` cap 키도 protocol을 포함한다. 필드명은 기존 API 호환성 때문에 유지하지만 의미는 protocol/operation/resource cardinality다.
- `/api/v1/topology/edge/latency`의 `methods[]`에는 protocol별 allowlist를 통과한 `attributes`와 status distribution인 `status_counts`를 optional로 포함해 UI detail이 topic, direction, database, keyspace/table, status summary 같은 metadata를 표시할 수 있게 한다.
- `/api/v1/topology/edge/latency`의 edge-level latency summary는 `avg_latency_ms`, `p50_ms`, `p95_ms`, `p99_ms`를 포함한다.
- `/api/v1/topology/edge/latency`는 `protocol` filter가 있으면 matched event, latency sample, method/resource summary, timeseries를 같은 semantic protocol scope로 좁힌다. TCP-only edge는 semantic latency가 없으므로 server API를 `protocol=tcp`만으로 직접 호출하면 빈 latency detail을 반환한다. UI는 TCP-only filter에서 이 detail query를 보내지 않고 connection hint 설명 상태를 표시한다.
- UI detail도 `methods[].attributes`를 그대로 모두 표시하지 않고 protocol별 allowlist helper를 통해 표시한다.
- `/api/v1/events`와 `/ws` event serialization도 같은 registry allowlist를 적용해 unsafe semantic attribute key가 그대로 노출되지 않게 한다.
- 기존 HTTP/gRPC 클라이언트를 깨지 않도록 새 필드는 optional로 추가한다.
- high-cardinality resource는 cap에 도달해도 edge aggregate는 전체 이벤트 기준으로 유지한다.

### 보안과 프라이버시

새 protocol은 [security-privacy.ko.md](security-privacy.ko.md)의 raw payload 금지 원칙을 따른다.

- Redis key/value, SQL query, Kafka payload, AMQP/NATS body, MongoDB document, Cassandra CQL 원문은 저장/전송하지 않는다.
- resource 값은 기본적으로 normalized, redacted, hashed, capped 중 하나로 처리한다.
- UI/API/WebSocket/log에는 parser debug raw bytes를 노출하지 않는다.
- 운영 이슈나 screenshot 공유 시 protocol-specific metadata가 tenant, account, token 값을 포함하지 않는지 확인한다.

## 구현 순서

우선순위는 Kubernetes topology 가치, 구현 난이도, 오버헤드, 프라이버시 리스크를 함께 본다.
고정 확장/승격 순서는 `DNS -> Redis -> PostgreSQL/MySQL -> Kafka -> AMQP/NATS -> MongoDB -> Cassandra`로 둔다.

| 단계 | Protocol | 이유 | 기본 활성화 목표 |
| --- | --- | --- | --- |
| 1 | DNS | service discovery 흐름을 직접 보여주며 구현 대비 효과가 큼 | 1차 구현, demo/soak 검증 후 on 후보 |
| 2 | Redis | 현재 demo에 존재하며 TCP-only에서 semantic edge로 승격 가능 | 1차 구현, demo/soak 검증 후 on 후보 |
| 3 | PostgreSQL, MySQL | 운영 환경에서 핵심 DB 의존성을 semantic edge로 승격 | 1차 구현, 기본 off, 명시 enable |
| 4 | Kafka | topic 기반 비동기 의존성 시각화 가치가 큼 | 1차 구현, 기본 off, 명시 enable |
| 5 | AMQP, NATS | queue/pub-sub topology 보강 | 1차 구현, 기본 off, 명시 enable |
| 6 | MongoDB, Cassandra | document/NoSQL/CQL workload 지원 | 1차 구현, 기본 off, 명시 enable |

## Protocol별 계획

| Protocol | 수집 metadata | 금지 데이터 | Edge/시각화 | 주요 난이도 |
| --- | --- | --- | --- | --- |
| DNS | redacted query name, qtype, rcode, direction-aware latency | full packet, raw domain list 무제한 저장 | workload -> DNS server edge detail에 query summary 표시. domain node는 후순위 | UDP/TCP DNS 처리, query cardinality, same-direction response-like packet 오인 방지 |
| Redis | command, redacted `key_shape`, key count, OK/ERR/ARRAY, latency | value, full key 원문, MONITOR payload | workload -> redis edge에 command/key_shape summary 표시 | pipelining, RESP partial frame, unknown RESP array는 TCP-only fallback. pending request와 반대 방향의 command-like bulk array response는 request로 오인하지 않고 기존 request latency를 닫음 |
| PostgreSQL | operation, normalized query fingerprint 또는 prepared execution marker fallback, optional table, SQLSTATE, direction-aware latency | SQL 원문, statement name, portal name, bind value | workload -> database edge에 operation/fingerprint summary 표시 | startup/auth, long-lived prepared statement/portal TTL tuning, same-direction response-like frame 및 `E` frame request/response 오인 방지 |
| MySQL | command, normalized query fingerprint 또는 prepared execution marker fallback, optional table, error code, direction-aware latency | SQL 원문, statement id, bind value | PostgreSQL과 같은 SQL summary UI 사용 | packet split, long-lived prepared statement TTL tuning, same-direction response-like packet 오인 방지 |
| Kafka | api key, topic, producer/consumer 방향, error code, latency | record payload, key/value | workload -> broker edge 우선. topic virtual node는 후순위 | correlation id, batching, topic cardinality |
| AMQP | publish/deliver/return/close/ack/nack, exchange, queue/routing key redacted, error status, direction-aware confirm-mode publish latency | message body, headers 원문, reply-text 원문 | workload -> broker edge와 queue/exchange/error/latency summary | frame 분할, routing metadata 민감도, publisher confirm과 consumer ack 구분 |
| NATS | publish/subscribe/message/request, subject/reply-to redacted, OK/error status, direction-aware request-reply latency | message body | workload -> broker edge와 subject/status summary | subject cardinality, request-reply correlation과 one-way message 구분, body fragment 안의 protocol-looking line 오인 방지 |
| MongoDB | command, database, collection, status/error, direction-aware latency | document body, filter/update document | workload -> mongodb edge detail에 command/status/latency summary | OP_MSG section parsing, responseTo correlation, same-direction response-like frame 오인 방지, OP_COMPRESSED는 decompression 지원 전까지 TCP-only fallback |
| Cassandra | operation, keyspace/table 추정, status/error, direction-aware latency | CQL 원문, prepared id, bind value | workload -> cassandra edge detail에 operation summary | binary frame, prepared statement, same-direction response-like frame 오인 방지 |

## TLS 확장

TLS는 별도 protocol badge가 아니라 plaintext protocol parsing을 가능하게 하는 관측 경로다.

- OpenSSL/GoTLS uprobe는 기본 off를 유지한다.
- plaintext HTTP/gRPC 외 protocol parser가 안정화되기 전에는 TLS 위 DB/queue parsing을 켜지 않는다.
- TLS uprobe enable은 workload allowlist와 canary node 제한을 필수로 둔다.
- TLS 경로에서도 raw plaintext payload forwarding은 금지한다.
- TLS overhead 검증은 protocol별 plaintext 검증과 별도 측정으로 분리한다.

## UI 시각화 계획

Topology UI는 현재 `semantic_metric`, `tcp_only`, `metadata_only` 구분을 유지한다.

| UI 항목 | 확장 방향 |
| --- | --- |
| protocol badge | `HTTP`, `GRPC`, `DNS`, `REDIS`, `SQL`, `KAFKA`, `AMQP`, `NATS`, `MONGO`, `CQL`, `TCP` |
| protocol filter | edge source filter와 별도로 protocol multi-select 또는 segmented filter 제공 |
| dashboard filter | endpoint metric table도 같은 registry 기반 protocol filter를 제공하되, TCP-only connection hint는 endpoint metric이 아니므로 빈 결과가 가능함을 빈 상태에서 구분 |
| edge detail | 공통 metric과 protocol-specific summary를 분리 |
| latency panel | protocol별 operation/resource summary와 status distribution 표시 |
| truncation 표시 | resource summary cap, sample cap, protocol/operation/resource key cap을 명확히 표시 |
| legend | semantic protocol edge, TCP-only edge, service backend edge를 계속 구분 |

UI는 server가 이미 allowlist한 `methods[].attributes`만 기대하지만, 방어적으로
protocol별 표시 allowlist를 한 번 더 적용한다. 따라서 `query`, `document`,
`payload`, `body`, `headers`, `filter` 같은 원문성 key가 응답에 섞여도
detail 문자열에는 표시하지 않는다.
Dashboard, Topology, Latency의 protocol filter option은 UI registry의 같은
순서와 label을 사용한다. Dashboard는 endpoint metric 행을, Topology와
Latency는 edge 및 edge latency detail scope를 좁힌다. 단 TCP-only filter는
semantic latency detail query 대상이 아니므로 Topology/Latency detail은
connection hint 설명 상태를 표시하고 Dashboard는 빈 endpoint metric 결과가
될 수 있다.

공통 detail:

- total, success, error, success rate
- avg/p50/p95/p99 latency
- observed_by, observation_sources
- semantic_count, tcp_hint_count
- protocol/operation/resource count와 truncation 상태

protocol-specific detail:

- DNS: qtype, rcode, redacted query summary
- Redis: command, OK/ERR, key shape summary
- SQL: operation, fingerprint, optional table, SQLSTATE/error code
- Kafka: api key, topic, producer/consumer 방향, error code
- AMQP/NATS: publish/consume/request, exchange/queue/subject, return/close status summary
- MongoDB/Cassandra: command/operation, database/keyspace, collection/table, status

## Topology matrix 갱신 기준

새 protocol을 구현할 때는 [topology-edge-matrix.ko.md](topology-edge-matrix.ko.md)에 다음 행을 추가한다.

- workload -> workload 또는 workload -> service semantic edge
- semantic protocol + TCP hint 병합 edge
- external/node/loopback endpoint와 결합되는 경우
- protocol-specific summary가 없는 TCP-only fallback edge
- service backend metadata edge와 혼동되지 않는 UI 표시 기준

각 protocol 행은 source/target type, `kind`, `observed_by`, `protocols[]`, semantic metric 여부, TCP hint 병합 여부, 주요 검증 항목을 포함해야 한다.

## 문서 검증 기준

이 문서는 코드, proto, manifest를 바꾸지 않는 설계 기준 문서로도 쓰인다.
문서만 수정하는 단계에서는 다음 검증으로 변경 범위를 제한한다.

- `git diff --check`로 Markdown 공백과 패치 오류를 확인한다.
- `rg -n "protocol-expansion-roadmap" README*.md docs`로 README와 관련 문서 링크를 확인한다.
- `docs/topology-edge-matrix.ko.md`에 새 protocol edge 행을 추가하거나, 아직 구현 전이면 어떤 행을 추가해야 하는지 이 문서에 명시한다.
- `docs/security-privacy.ko.md`와 충돌하지 않도록 raw payload 금지, redaction, cardinality cap, protocol-specific attribute allowlist를 유지한다.
- 이 문서가 `MVP_ROADMAP.ko.md`의 MVP 완료 범위, [improvement-roadmap.ko.md](improvement-roadmap.ko.md)의 post-MVP 개선 후보, [architecture-runtime.ko.md](architecture-runtime.ko.md)의 현재 구조 설명과 역할이 겹치지 않는지 확인한다.
- 문서 변경 단계에서는 공개 API, proto, Kubernetes manifest, 런타임 동작을 변경하지 않는다.

## Demo와 검증 계획

protocol별 demo workload는 한 번에 모두 추가하지 않고 단계별로 둔다.
선택형 protocol은 smoke 전에 `make demo-protocol-enable PROTOCOL=<name>`으로
canary ConfigMap을 patch하고 agent rollout을 기다린다. 검증이 끝나면
`make demo-protocol-disable PROTOCOL=<name>`으로 해당 flag를 원복한다.
`make demo-protocol-check PROTOCOL=<name>` 또는 enable/disable 내부 preflight는
live `nefi-agent` DaemonSet이 해당 `--enable-*-semantic=$(NEFI_ENABLE_*)`
인자와 ConfigMap env binding을 실제로 가지고 있는지 먼저 확인한다. 이 검사는
이미지나 ConfigMap만 갱신되고 manifest가 오래된 상태에서 protocol이 켜진 것처럼
보이는 drift를 smoke 실행 전에 막기 위한 필수 절차다.
선택형 `make demo-<protocol>-test`, `make demo-<protocol>-overhead`,
`make demo-<protocol>-soak`는 실행 전에 `make demo-protocol-require-enabled`를
통해 해당 ConfigMap flag가 실제로 `true`인지 확인한다. flag가 꺼진 경우 긴
smoke timeout까지 기다리지 않고 `make demo-protocol-enable PROTOCOL=<name>`을
먼저 실행하라는 오류로 종료한다.
선택형 protocol smoke의 latency/detail 검증은 `/api/v1/topology/edge/latency`를
`protocol=<label>`로 좁혀 조회한다. 같은 source/target edge에 DNS와 AMQP처럼
여러 semantic protocol이 병합돼도 검증 대상 protocol의 method/resource detail만
판정하기 위한 기준이다. SQL, Kafka, AMQP, NATS, MongoDB, Cassandra처럼 같은
protocol의 후보 edge가 service/workload edge로 여러 개 생길 수 있는 경우에는
첫 edge만 보지 않고 후보 edge 전체에서 기대 latency/detail을 찾는다.
반복 가능한 end-to-end 검증은
`make demo-protocol-validate PROTOCOL=<name> RUN_SOAK=0|1`로 실행한다. 운영
승격 evidence까지 한 번에 확인할 때는
`make demo-protocol-validate-gated PROTOCOL=<name> LOG=/tmp/nefi-<name>.log`를
사용한다. 이 target은 validate 출력 전체를 보존하고, 성공 후
`protocol-gate-check.py`로 final smoke/overhead/soak/cleanup summary를 판정한다. gated
target은 승격 evidence용이므로 soak summary가 필수이며 `RUN_SOAK=0`은 초기에
거부한다. 또한 agent/server CPU와 memory budget을 판정할 수 있도록 네 가지
`NEFI_OVERHEAD_MAX_*` threshold env를 모두 요구한다. 이
runner는 `enable -> up -> test -> overhead -> optional soak -> down -> disable`
순서를 사용하고, 중간 단계가 실패해도 protocol demo workload 제거와 semantic flag
disable을 시도한다. 성공한 gated run은 cleanup summary에서 ConfigMap flag가
`false`로 돌아갔고 agent 로그의 `BPF protocol filter`가 `HTTP,HTTP2,DNS,Redis`
기본값인지도 요구한다. final smoke summary의 `checks.unexpected_edges`와
`checks.unexpected_nodes`는 0이어야 하며, system/CNI namespace endpoint가 demo
topology window에 섞이면 승격 evidence로 보지 않는다. `cassandra-live`는 같은
runner에서 `PROTOCOL=cassandra-live`로
선택하며 toggle flag는 Cassandra CQL과 같은 `enable_cassandra_semantic`을 사용한다.
cleanup 직후 agent rollout은 끝났지만 새 pod의 startup log가 아직 조회되지 않는
경우가 있으므로, cleanup BPF filter 검증은
`NEFI_PROTOCOL_CLEANUP_LOG_ATTEMPTS`와
`NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS`로 로그 조회를 재시도한다.
short soak를 의도한 경우에는 `RUN_SOAK=1`만 사용하지 않고
`NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1`처럼 duration을 명시한다. duration을
지정하지 않으면 soak script의 운영 기본값인 1800초가 적용된다.
모든 선택형 `demo-<protocol>-up` target은 rollout 완료만으로 통과하지 않고
trafficgen의 protocol별 성공 로그를 기다린다. 이 gate는 smoke 실패가 demo traffic
미발생인지, BPF event emission/parser/server aggregation 문제인지 먼저 분리하기
위한 preflight다.
선택형 protocol을 연속으로 검증하면 server store의 API window 안에 직전 protocol
topology edge가 잠시 남을 수 있다. 이 경우 해당 edge는 새 수집 증거가 아니므로
현재 protocol의 `event_protocol_counts`, `event_semantic_protocol_counts`,
`sample_protocol_events`, smoke summary의 `optional_protocol_window`와
`stale_optional_topology_edges`, `unexpected_optional_api_events`, cleanup summary의
ConfigMap flag와 agent BPF protocol filter를 함께 보고 evidence를 판정한다.

| 단계 | Demo workload | Smoke 기준 |
| --- | --- | --- |
| DNS | dnsutils 또는 busybox nslookup loop | DNS semantic edge와 rcode summary 표시 |
| Redis | 기존 redis demo 확장 | Redis command summary와 TCP fallback 병합 |
| PostgreSQL/MySQL | PostgreSQL live DB + MySQL frame smoke + MySQL live canary | SQL operation summary와 query 원문 미노출 |
| Kafka | frame-aware broker sink + producer/consumer client, Redpanda broker + controlled Python live client canary | Produce/FETCH topic 또는 topic id summary와 broker edge 표시 |
| AMQP/NATS | AMQP confirm-mode publisher + NATS broker/client | AMQP/NATS latency summary 표시 |
| MongoDB/Cassandra | MongoDB server/client + CQL frame smoke + optional live Cassandra | command/operation summary 표시 |

현재 SQL 검증은 기본 demo에 포함하지 않고 선택형 PostgreSQL/MySQL demo로 분리한다.

- `make demo-up`으로 기본 HTTP/gRPC/DNS/Redis demo를 먼저 띄운다.
- agent canary 설정에서 `enable_sql_semantic=true`를 명시적으로 켠다.
- `make demo-sql-up`으로 `postgres`, `postgres-trafficgen`, `mysql`, `mysql-trafficgen`을 추가한다.
- `demo-sql-up`은 `postgres trafficgen query count=`, `mysql trafficgen query count=` 로그를 기다려 양쪽 SQL traffic이 실제로 성공했음을 확인한다.
- PostgreSQL은 live DB/client loop로 검증한다.
- MySQL은 auth/TLS/driver split-read 변수를 제거한 frame-aware sink/client로 `COM_QUERY` metadata path를 먼저 검증한다. trafficgen은 Kubernetes service IP 환경변수로 접속해 SQL smoke 중 불필요한 DNS edge를 만들지 않고, response는 `recv(4096)` 기반 buffered read로 받아 latency completion frame을 한 syscall에서 관측하게 한다.
- 실제 MySQL server/client 조합은 `make demo-mysql-live-up`, `make demo-mysql-live-test`, `make demo-mysql-live-overhead`, `make demo-mysql-live-soak`, `make demo-mysql-live-down`으로 별도 canary에서 검증한다. 이 target은 digest-pinned MySQL 8.x server와 MySQL CLI client를 사용하고, TLS 변수는 줄이기 위해 client에 `--ssl-mode=DISABLED`를 지정한다. server는 demo init SQL과 `--mysql-native-password=ON`으로 `mysql_native_password`를 강제해 `caching_sha2_password` RSA public key retrieval 변수를 제거한다.
- MySQL live canary는 `NEFI_SMOKE_EXPECT_POSTGRES=0`, `NEFI_SMOKE_EXPECT_MYSQL=1`, `NEFI_SMOKE_MYSQL_SRC=nefi-demo/mysql-live-trafficgen`, `NEFI_SMOKE_MYSQL_DST_CONTAINS=mysql-live`로 기존 SQL smoke를 재사용한다.
- MySQL live 검증에서는 native auth로 TLS/RSA 변수를 줄인 뒤에도 남는 MySQL 8.x auth handshake, client/server syscall 선택, header/body split이 semantic parser 입력에 미치는 영향을 확인한다.
- 2026-06-30 live canary 재검증에서 MySQL CLI의 COM_QUERY payload가 command 뒤에 단일 NUL byte를 둔 뒤 SQL text를 보내는 경로를 확인했다. parser는 이 NUL byte를 framing padding으로 취급하고, SQL 원문은 계속 agent 밖으로 보내지 않고 fingerprint/table metadata만 생성한다.
- 2026-06-30 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=mysql-live`가 통과했다. smoke summary는 `topology_protocol_counts.mysql=2`, MySQL `CREATE`/`INSERT`/`SELECT` semantic events, `table=demo_items`, `status=OK` latency detail, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다. 60초 short soak summary는 `status=pass`, restart failure 0, overhead `max_drop_delta=0`을 보고했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`)에서 실제 MySQL 8.x server/client gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=mysql-live LOG=/tmp/nefi-mysql-live-gated.log`가 통과했다. gate checker는 `semantic={mysql:590}`, `topology={mysql:2}`, `overhead_protocol=mysql-live`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.mysql=2`, `event_semantic_protocol_counts.mysql=590`, MySQL `CREATE=196`, `INSERT=196`, `SELECT=198`, protocol-filtered `mysql_latency.sample_count=145`, `table=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. `CREATE`/`INSERT` detail은 capped fingerprint/resource로 `truncated=true`가 표시됐고 SQL 원문은 노출되지 않았다. final MySQL edge는 semantic metric과 TCP hint가 병합되어 `protocols[]`에 `mysql,tcp`가 함께 보였고, 이는 semantic edge와 TCP hint 병합 기준에 맞는다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `11-36m`, `87-89Mi`, server `24m`, `63Mi`, 60초 agent `10-43m`, `90-91Mi`, server `17m`, `54Mi`였다. live MySQL workload 자체는 soak 중 `mysql-live=448Mi`, `mysql-live-trafficgen=15Mi`를 사용했으며 nefi agent overhead가 아니라 검증 workload 비용으로 분리해 본다. cleanup은 `enable_sql_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, MySQL live demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 strict detail evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=mysql-live LOG=/tmp/nefi-mysql-live-gated-strict.log`가 통과했다. gate checker는 MySQL `CREATE`/`INSERT`/`SELECT` operation evidence와 latency detail attribute `operation`, `command`, `table`, `status`를 요구했고 `semantic={mysql:654}`, `topology={mysql:2}`, `operations={mysql:{CREATE:218, INSERT:218, SELECT:218}}`, `details={mysql:CREATE[operation,command,table,status]}`, `overhead_protocol=mysql-live`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.mysql=2`, `event_semantic_protocol_counts.mysql=654`, `mysql_latency.sample_count=162`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. `CREATE`/`INSERT` detail에는 capped fingerprint/resource의 `truncated=true`가 표시됐고 SQL 원문은 노출되지 않았다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, resource sample은 30초 agent `10-40m`, `88-90Mi`, server `17m`, `52Mi`, 60초 agent `8-44m`, `89-90Mi`, server `17m`, `60Mi`였다. live MySQL workload 자체는 soak 중 `mysql-live=434Mi`, `mysql-live-trafficgen=2Mi`를 사용했으며 nefi agent overhead가 아니라 검증 workload 비용으로 분리해 본다. cleanup은 `enable_sql_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, MySQL live demo deployment/service 삭제를 확인했다. 이 run 직전에는 cleanup checker가 `--since=5m` 로그 윈도우에 의존해 긴 rollout/soak 후 agent 시작 로그를 놓치는 플래키가 확인되어, cleanup 로그 조회 기준을 이번 rollout restart의 `--since-time`으로 바꾼 뒤 재검증했다.
- `make demo-sql-test`는 기존 smoke 조건에 더해 `NEFI_SMOKE_EXPECT_SQL=1`로 PostgreSQL/MySQL semantic edge, latency detail, `operation`/`command` allowlist attribute를 요구한다.
- 2026-06-30 재검증에서 `NEFI_SMOKE_OUTPUT=summary RUN_SOAK=0 make demo-protocol-validate PROTOCOL=sql`이 통과했다. summary는 PostgreSQL `CREATE`/`INSERT`/`SELECT`, MySQL frame-aware sink의 `CREATE`/`INSERT`/`SELECT` semantic events, `table=demo_items`, `status=OK` latency detail, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다. 30초 overhead gate도 drop/reserve failure 0으로 통과했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`)에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=sql`이 통과했다. final smoke summary는 `topology_protocol_counts.postgresql=2`, `topology_protocol_counts.mysql=2`, `event_semantic_protocol_counts.postgresql=570`, `event_semantic_protocol_counts.mysql=258`, PostgreSQL/MySQL `CREATE`/`INSERT`/`SELECT` semantic events와 `table=demo_items`, `status=OK` latency detail, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, resource sample은 agent `15-48m`, `87-90Mi`, server `24m`, `53Mi`였다. cleanup 후 `enable_sql_semantic=false`, SQL demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=sql LOG=/tmp/nefi-sql-gated.log`가 통과했다. gate checker는 `semantic={postgresql:574, mysql:272}`, `topology={postgresql:2, mysql:2}`, `overhead_protocol=sql`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.postgresql=2`, `topology_protocol_counts.mysql=2`, `event_semantic_protocol_counts.postgresql=574`, `event_semantic_protocol_counts.mysql=272`, PostgreSQL `CREATE=190`/`INSERT=192`/`SELECT=192`, MySQL `CREATE=92`/`INSERT=90`/`SELECT=90`, `postgres_latency.sample_count=133`, `mysql_latency.sample_count=15`, `table=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. MySQL latency detail의 일부 capped fingerprint/resource에는 `truncated=true`가 표시됐고 SQL 원문은 노출되지 않았다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `16-40m`, `90-91Mi`, server `17m`, `59Mi`, 60초 agent `17-44m`, `89Mi`, server `17m`, `48Mi`였다. cleanup은 `enable_sql_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, SQL demo deployment/service 삭제를 확인했다. run 초반에는 직전 AMQP 검증의 stale topology edge가 잠시 남았지만 soak pre-smoke와 final smoke에서는 inactive clean으로 정리됐다.
- 2026-07-03 같은 클러스터에서 strict detail evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=sql LOG=/tmp/nefi-sql-gated-strict.log`가 통과했다. gate checker는 PostgreSQL/MySQL 모두 `CREATE`/`INSERT`/`SELECT` operation evidence와 latency detail attribute `operation`, `command`, `table`, `status`를 요구했고 `semantic={postgresql:560, mysql:234}`, `topology={postgresql:2, mysql:1}`, `operations={postgresql:{CREATE:188, INSERT:186, SELECT:186}, mysql:{CREATE:78, INSERT:78, SELECT:78}}`, `details={postgresql:INSERT[operation,command,table,status], mysql:SELECT[operation,command,table,status]}`, `overhead_protocol=sql`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `postgres_latency.sample_count=141`, `mysql_latency.sample_count=117`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, resource sample은 30초 agent `11-46m`, `88-89Mi`, server `22m`, `63Mi`, 60초 agent `11-45m`, `89Mi`, server `21m`, `65Mi`였다. cleanup은 `enable_sql_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, SQL demo deployment/service 삭제를 확인했다.
- `make demo-sql-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-sql-soak`로 drop/reserve failure와 short soak를 확인한다. protocol별 overhead/soak target은 summary의 `protocol` 필드를 해당 protocol label로 남기고, soak summary에는 smoke expectation과 restart check 결과를 함께 남겨 enable 전후 비교 evidence가 섞이지 않게 한다.
- 검증 후 `make demo-sql-down`으로 SQL demo workload만 제거한다.

Kafka 검증도 기본 demo에 포함하지 않고 선택형 Kafka demo로 분리한다.

- agent canary 설정에서 `enable_kafka_semantic=true`를 명시적으로 켠다.
- `make demo-kafka-up`으로 frame-aware plaintext Kafka sink와 `kafka-trafficgen` producer/consumer loop를 추가하고, `kafka trafficgen request count=` 로그를 기다려 Produce/FETCH request-response가 살아 있음을 확인한다.
- `make demo-kafka-test`는 기존 smoke 조건에 더해 `NEFI_SMOKE_EXPECT_KAFKA=1`로 Kafka Produce/FETCH semantic edge와 latency detail을 요구한다.
- Kafka parser와 agent semantic enricher는 Produce/FETCH를 metadata-only로 처리하고 `direction=producer|consumer` attribute를 생성한다. legacy topic-name frame은 capped topic을 쓰고, flexible Fetch v13+처럼 topic UUID만 있는 frame은 `topic:id:<uuid>` resource로 fallback한다.
- 이 smoke는 실제 Kafka broker 기능 전체가 아니라 Produce/FETCH frame inference, response correlation, topic/direction metadata, raw payload 미노출을 먼저 검증한다.
- 실제 Kafka broker/client 조합은 `make demo-kafka-live-up`, `make demo-kafka-live-test`, `make demo-kafka-live-overhead`, `make demo-kafka-live-soak`, `make demo-kafka-live-down`으로 별도 canary에서 검증한다. 이 target은 digest-pinned Redpanda broker를 실제 broker로 유지하되, trafficgen은 controlled Python Kafka client를 사용한다. `rpk`는 topic 생성 init 단계에만 사용하고 steady Produce/FETCH traffic은 같은 socket에서 `sendall`과 `recv(4096)`으로 만든다.
- Kafka live canary는 `NEFI_SMOKE_EXPECT_KAFKA=1`, `NEFI_SMOKE_KAFKA_SRC=nefi-demo/kafka-live-trafficgen`, `NEFI_SMOKE_KAFKA_DST_CONTAINS=kafka-live`로 기존 Kafka smoke를 재사용한다. flexible Fetch v13+처럼 topic name 대신 topic UUID가 관측되는 경우에도 `topic:id:<uuid>` resource fallback을 정상 Kafka latency detail로 인정한다.
- 2026-06-18 short soak 재검증에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=kafka`가 통과했다. soak summary는 `status=pass`, restart failure 0, Kafka `PRODUCE`/`FETCH` semantic events와 `topic=nefi-demo`, `status=OK` latency detail, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다.
- 2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` live canary에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=kafka`가 통과했다. smoke summary는 `kafka_edges=1`, `event_protocol_counts.kafka(10)=236`, `PRODUCE`/`FETCH` semantic events, `topic=nefi-demo`, `direction=producer|consumer`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했다. cleanup 후 `enable_kafka_semantic=false`, agent BPF protocol filter `HTTP,HTTP2,DNS,Redis`, Kafka demo pod 삭제를 확인했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`) 재검증의 첫 run에서 Kafka semantic event와 topology edge는 관측됐지만 smoke runner가 `kafka_edges[0]` 하나만 latency 검증 대상으로 삼아 false negative가 발생했다. 실제 응답에서는 workload edge가 `FETCH`만 갖고 service edge가 `PRODUCE`/`FETCH` detail을 모두 갖는 형태가 가능하므로, smoke runner는 Kafka 후보 edge 전체에서 기대 latency detail을 찾도록 수정했다. 같은 수정에서 WebSocket 검사는 handshake와 같은 read에 섞인 frame을 버리지 않고 10초 window 안에서 event frame을 기다리도록 바꿨다.
- 2026-07-01 수정 후 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=kafka`가 통과했다. final smoke summary는 `topology_protocol_counts.kafka=3`, `event_semantic_protocol_counts.kafka=216`, `PRODUCE=108`, `FETCH=108`, `topic=nefi-demo`, `direction=producer|consumer`, `status=OK`, `kafka_latency_ok=true`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, 60초 resource sample은 agent `10-44m`, `89Mi`, server `14m`, `75Mi`였다. cleanup 후 `enable_kafka_semantic=false`, Kafka demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=kafka LOG=/tmp/nefi-kafka-gated.log`가 통과했다. gate checker는 `semantic={kafka:234}`, `topology={kafka:2}`, `overhead_protocol=kafka`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.kafka=2`, `event_semantic_protocol_counts.kafka=234`, `FETCH=128`, `PRODUCE=106`, protocol-filtered `kafka_latency.sample_count=13`, `topic=nefi-demo`, `direction=producer|consumer`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `11-37m`, `87-90Mi`, server `29m`, `62Mi`, 60초 agent `8-36m`, `88-89Mi`, server `13m`, `70Mi`였다. cleanup은 `enable_kafka_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, Kafka demo deployment/service 삭제를 확인했다. run 초반에는 직전 MongoDB 검증의 stale topology edge가 잠시 남았지만 final smoke에서는 inactive clean으로 정리됐다.
- 2026-07-01 code path 보강에서 BPF Kafka API version 상한을 12에서 16으로 올리고, parser가 flexible Fetch v13+ request/response의 topic UUID를 `id:<uuid>` 형태의 metadata-only topic surrogate로 요약하도록 추가했다. 이는 최신 Kafka/Redpanda client가 topic name 대신 topic id를 쓰는 fetch 경로가 TCP-only로 떨어지는 위험을 줄이기 위한 호환성 보강이다.
- 2026-07-01 Redpanda/rpk produce-consume loop로 live broker/client gated validation을 시도했을 때 DNS noise는 service IP 사용으로 제거됐지만, Kafka event는 standalone `PRODUCE api:PRODUCE` request metadata에 머물렀고 `status`/`latency`/topology edge가 생성되지 않았다. 따라서 rpk produce/consume loop는 승격 evidence 경로로 쓰지 않고, Redpanda broker + controlled Python client canary로 바꿔 실제 broker는 유지하면서 client syscall/read shape을 통제한다. 첫 Python client는 Fetch API v2를 사용해 Redpanda가 연결을 닫았으므로 Fetch API v4 frame으로 조정했다.
- 같은 검증 중 broker-side response fragment가 불가능한 Kafka error code로 오인되어 false error semantic event가 생길 수 있음을 확인했다. Kafka response parser는 표준 범위를 크게 벗어난 error code를 response metadata로 승격하지 않도록 guard를 둔다.
- smoke와 protocol gate checker는 `/api/v1/events`의 모든 semantic event에서 `semantic_status=ERROR_<code>`와 `semantic_status_code`가 충돌하거나, `ERROR_<code>` status에 numeric code가 없거나, Kafka가 아닌 protocol에서 음수 `semantic_status_code`가 나오면 실패한다. smoke runner는 `/ws` event frame에도 같은 consistency check를 적용한다. gated evidence는 `checks.semantic_status_codes_consistent=true`와 `semantic_status_code_violations=[]`를 포함해야 한다. 이 공통 검증은 Kafka의 `-1` 예외를 제외하고, protocol별 status code 범위를 임의로 해석하지 않으면서 API에 노출된 status 문자열과 numeric code의 최소 일관성을 확인한다.
- smoke와 protocol gate checker는 `/api/v1/events`의 Kafka `semantic_status_code`와 `ERROR_<code>` status가 `-1..200` 범위를 벗어나면 실패한다. gated evidence는 `checks.kafka_status_codes_sane=true`와 `kafka_status_code_violations=[]`를 포함해야 한다. 이는 parser 단위 guard가 실제 API evidence까지 유지되는지 확인하기 위한 Kafka 전용 sanity gate이며, raw payload 수집을 추가하지 않는다.
- 2026-07-01 같은 클러스터에서 Kafka live broker/client guarded image evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=kafka-live LOG=/tmp/nefi-kafka-live-gated-guard.log`가 `ghcr.io/gihongjo/nefi-agent:protocol-20260701-973e37e` 기준으로 통과했다. gate checker는 `semantic={kafka:330}`, `topology={kafka:1}`, `overhead_protocol=kafka-live`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.kafka=1`, `event_semantic_protocol_counts.kafka=330`, Kafka `FETCH=161`, `PRODUCE=169`, protocol-filtered `kafka_latency.sample_count=109`, `topic=nefi-demo`, `direction=producer|consumer`, `status=OK`, Kafka sample edge `success_rate=100`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, 60초 resource sample은 agent `11m/79Mi`, `37m/89Mi`, server `18m/71Mi`였다. live Kafka workload 자체는 soak 중 Redpanda 약 `153Mi`, Python trafficgen 약 `7Mi`를 사용했으며 nefi agent/server overhead와 분리해 본다. cleanup은 `enable_kafka_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, Kafka live demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 stricter gate evidence schema 기준으로 synthetic Kafka gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=kafka LOG=/tmp/nefi-kafka-gated-strict.log`가 통과했다. gate checker는 `semantic={kafka:236}`, `topology={kafka:1}`, `operations={kafka:{FETCH:118, PRODUCE:118}}`, `details={kafka:FETCH[api,direction,topic,status]}`, `overhead_protocol=kafka`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.kafka=1`, `event_semantic_protocol_counts.kafka=236`, Kafka `FETCH=118`, `PRODUCE=118`, protocol-filtered `kafka_latency.sample_count=118`, `topic=nefi-demo`, `direction=producer|consumer`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 30초 및 60초 overhead/soak는 agent `delta`/`rates` telemetry schema, `resources.thresholds`, `duration_seconds=60`, `smoke.enabled=true`, Kafka expectation, `overhead.resource_thresholds`, restart failure 0, `max_drop_delta=0`, drop/reserve/server drop failure 0을 모두 포함해 통과했다. resource sample은 30초 agent `11-44m`, `87-90Mi`, server `19m`, `69Mi`, 60초 agent `8-41m`, `89-90Mi`, server `13m`, `72Mi`였다. cleanup은 `enable_kafka_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, Kafka demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 Kafka live broker/client strict detail evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=kafka-live LOG=/tmp/nefi-kafka-live-gated-strict.log`가 통과했다. gate checker는 Kafka `FETCH`/`PRODUCE` operation evidence와 latency detail attribute `api`, `direction`, `topic`, `status`를 요구했고 `semantic={kafka:348}`, `topology={kafka:1}`, `operations={kafka:{FETCH:174, PRODUCE:174}}`, `details={kafka:FETCH[api,direction,topic,status]}`, `overhead_protocol=kafka-live`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.kafka=1`, `event_semantic_protocol_counts.kafka=348`, `kafka_latency.sample_count=116`, `topic=nefi-demo`, `direction=producer|consumer`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, resource sample은 30초 agent `10-39m`, `88-90Mi`, server `16m`, `47Mi`, 60초 agent `13-42m`, `89-90Mi`, server `15m`, `63Mi`였다. live Kafka workload 자체는 soak 중 Redpanda 약 `154Mi`, Python trafficgen 약 `7Mi`를 사용했으며 nefi agent/server overhead와 분리해 본다. cleanup은 `enable_kafka_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, Kafka live demo deployment/service 삭제를 확인했다. run 초반과 soak pre-smoke에서 직전 MySQL live topology edge가 잠시 남았지만 final smoke에서는 inactive clean으로 정리됐다.
- `make demo-kafka-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-kafka-soak`로 drop/reserve failure와 short soak를 확인한다.
- 검증 후 `make demo-kafka-down`으로 Kafka demo workload만 제거한다.

AMQP 검증도 기본 demo에 포함하지 않고 선택형 AMQP demo로 분리한다.

- agent canary 설정에서 `enable_amqp_semantic=true`를 명시적으로 켠다.
- `make demo-amqp-up`으로 RabbitMQ endpoint와 `amqp-trafficgen` confirm-mode publish loop를 추가하고, trafficgen의 `amqp trafficgen published count=` 로그가 관측될 때까지 기다려 demo traffic 자체가 살아 있음을 먼저 확인한다.
- `amqp-trafficgen`은 Basic.Ack frame이 BPF에서 한 syscall payload로 보이도록 response를 `recv(4096)` 기반 buffered read로 수신한다. header/payload/frame-end를 여러 `recv_exact` 호출로 쪼개면 ACK/NACK이 AMQP로 분류되지 않아 PUBLISH request-only event만 남는다.
- `make demo-amqp-test`는 기존 smoke 조건에 더해 `NEFI_SMOKE_EXPECT_AMQP=1`로 AMQP publish semantic edge와 latency detail을 요구한다.
- 이 smoke는 Confirm.Select, Basic.Publish, Basic.Ack 기반 metadata-only correlation을 실제 broker 경로에서 검증한다.
- 2026-06-18 재검증에서 split-read 기반 `recv_exact` trafficgen은 AMQP event가 `PUBLISH` request-only에 머물러 semantic edge 0으로 실패했다. `recv(4096)` buffered read로 Basic.Ack frame을 한 syscall payload에서 관측하게 바꾼 뒤 `make demo-protocol-validate PROTOCOL=amqp RUN_SOAK=0`가 통과했다. smoke summary에서 `topology_protocol_counts.amqp=1`, AMQP latency detail `status=ACK`, AMQP overhead `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`을 확인했다.
- 2026-06-18 short soak 재검증에서 `NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=amqp`가 통과했다. soak summary는 `status=pass`, restart failure 0, AMQP `PUBLISH` semantic events와 `status=ACK` latency detail, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다.
- 2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` live canary에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=amqp`가 통과했다. smoke/soak summary는 `amqp_edges=1`, `event_protocol_counts.amqp(12)=152`, AMQP `PUBLISH` semantic events, `exchange=amq.topic`, `routing_key=nefi.demo`, `direction=producer`, `status=ACK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했다. cleanup 후 `enable_amqp_semantic=false`, agent BPF protocol filter `HTTP,HTTP2,DNS,Redis`, AMQP demo pod 삭제를 확인했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`) 재검증 중 AMQP service edge가 DNS lookup과 같은 source/target으로 병합되어 unfiltered latency detail에 DNS method가 함께 표시되는 것을 확인했다. smoke runner는 optional protocol latency detail을 `protocol=<label>`로 조회하도록 보강해, edge 병합은 유지하되 AMQP 판정은 AMQP `PUBLISH` detail만 대상으로 삼게 했다.
- 2026-07-01 보강 후 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=amqp`가 통과했다. final smoke summary는 `topology_protocol_counts.amqp=1`, `event_semantic_protocol_counts.amqp=153`, `PUBLISH=153`, protocol-filtered `amqp_detail.sample_count=51`, `exchange=amq.topic`, `routing_key=nefi.demo`, `direction=producer`, `status=ACK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, 60초 resource sample은 agent `10-45m`, `89Mi`, server `17m`, `64Mi`였다. cleanup 후 `enable_amqp_semantic=false`, AMQP demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=amqp LOG=/tmp/nefi-amqp-gated.log`가 통과했다. gate checker는 `semantic={amqp:150}`, `topology={amqp:1}`, `overhead_protocol=amqp`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.amqp=1`, `event_semantic_protocol_counts.amqp=150`, `PUBLISH=150`, protocol-filtered `amqp_detail.sample_count=51`, `exchange=amq.topic`, `routing_key=nefi.demo`, `direction=producer`, `status=ACK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 같은 source/target에서 DNS와 AMQP가 병합되어 edge `protocols[]`에 `dns,amqp`가 함께 보였지만, latency/detail 판정은 `protocol=amqp` scope로 제한되어 AMQP `PUBLISH` summary만 검증했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `36-62m`, `87-89Mi`, server `13m`, `67Mi`, 60초 agent `11-40m`, `88-89Mi`, server `15m`, `65Mi`였다. cleanup은 `enable_amqp_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, AMQP demo deployment/service 삭제를 확인했다. run 초반에는 직전 Kafka 검증의 stale topology edge가 잠시 남았지만 final smoke에서는 inactive clean으로 정리됐다.
- 2026-07-01 같은 클러스터에서 최신 status evidence schema 기준으로 `ghcr.io/gihongjo/nefi-agent:protocol-20260701-973e37e` AMQP gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=amqp LOG=/tmp/nefi-amqp-gated-current.log`가 통과했다. gate checker는 `semantic={amqp:153}`, `topology={amqp:1}`, `overhead_protocol=amqp`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.amqp=1`, `event_semantic_protocol_counts.amqp=153`, AMQP `PUBLISH=153`, protocol-filtered `amqp_detail.sample_count=52`, `exchange=amq.topic`, `routing_key=nefi.demo`, `direction=producer`, `status=ACK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. AMQP service edge는 DNS lookup과 같은 source/target으로 병합되어 `protocols[]`에 `dns,amqp`가 함께 보였지만, latency/detail 판정은 `protocol=amqp` scope로 제한되어 AMQP `PUBLISH` summary만 검증했다. run 초반에는 직전 NATS 검증의 stale topology edge가 잠시 남았지만 final smoke에서는 inactive clean으로 정리됐다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `13-43m`, `88-90Mi`, server `31m`, `55Mi`, 60초 agent `14-45m`, `89-90Mi`, server `13m`, `58Mi`였다. cleanup은 `enable_amqp_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, AMQP demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 stricter gate evidence schema 기준으로 AMQP gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=amqp LOG=/tmp/nefi-amqp-gated-strict.log`가 통과했다. gate checker는 `semantic={amqp:168}`, `topology={amqp:1}`, `operations={amqp:{PUBLISH:168}}`, `details={amqp:PUBLISH[method,direction,exchange,routing_key,status]}`, `overhead_protocol=amqp`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.amqp=1`, `event_semantic_protocol_counts.amqp=168`, AMQP `PUBLISH=168`, protocol-filtered `amqp_detail.sample_count=56`, `method=PUBLISH`, `exchange=amq.topic`, `routing_key=nefi.demo`, `direction=producer`, `status=ACK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. final AMQP service edge는 DNS lookup과 병합되어 `protocols[]`에 `dns,amqp`가 함께 보였지만, latency/detail 판정은 `protocol=amqp` scope로 제한되어 AMQP `PUBLISH` summary만 검증했다. 30초 및 60초 overhead/soak는 agent `delta`/`rates` telemetry schema, `resources.thresholds`, `duration_seconds=60`, `smoke.enabled=true`, AMQP expectation, `overhead.resource_thresholds`, restart failure 0, `max_drop_delta=0`, drop/reserve/server drop failure 0을 모두 포함해 통과했다. resource sample은 30초 agent `8-44m`, `78-89Mi`, server `22m`, `57Mi`, 60초 agent `12-45m`, `78-89Mi`, server `16m`, `50Mi`였다. cleanup은 `enable_amqp_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, AMQP demo deployment/service 삭제를 확인했다.
- 2026-06-18 live 재검증에서 BPF 내부 iovec scatter-gather 재조립 시도는 폐기했다. 4개 iovec prefix를 이어 붙이는 방식은 `bpf_probe_read_user` size bound 검증 실패 또는 `TpSysExitReadv` program size 초과로 agent가 CrashLoopBackOff가 됐다. 다음 접근은 BPF에서 payload를 크게 재조립하지 말고, 작은 고정 header capture와 user-space correlation/parser 보강 또는 별도 lightweight event format을 설계한 뒤 verifier/load 검증부터 통과시켜야 한다.
- parser와 agent 단위 테스트는 Basic.Publish/Basic.Deliver의 `direction=producer|consumer` metadata와 Basic.Deliver consumer summary를 검증한다.
- `make demo-amqp-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-amqp-soak`로 drop/reserve failure와 short soak를 확인한다.
- 검증 후 `make demo-amqp-down`으로 AMQP demo workload만 제거한다.

NATS 검증도 기본 demo에 포함하지 않고 선택형 NATS demo로 분리한다.

- agent canary 설정에서 `enable_nats_semantic=true`를 명시적으로 켠다.
- `make demo-nats-up`으로 plaintext NATS server와 `nats-trafficgen` request-reply loop를 추가하고, `nats trafficgen request count=` 로그를 기다려 request-reply가 완료됨을 확인한다.
- `nats-trafficgen`은 BPF frame inference와 request-reply latency correlation을 검증하기 위해 `CONNECT`, `SUB`, `PUB`을 같은 socket에서 별도 send로 전송하고, 같은 fd에서 reply `MSG`를 buffered read로 수신한다. 한 바이트 단위 read는 BPF가 `MSG` frame을 인식하지 못하므로 사용하지 않는다.
- `make demo-nats-test`는 기존 smoke 조건에 더해 `NEFI_SMOKE_EXPECT_NATS=1`로 NATS request semantic edge와 latency detail을 요구한다.
- 2026-06-18 live 재검증에서 `make demo-protocol-validate PROTOCOL=nats RUN_SOAK=0`가 통과했다. smoke summary에서 `topology_protocol_counts.nats=2`, NATS latency detail `status=OK`, NATS overhead `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`을 확인했다.
- 2026-06-18 short soak 재검증에서 `NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=nats`가 통과했다. soak summary는 `status=pass`, restart failure 0, NATS `REQUEST`/`MESSAGE`/`PUBLISH`/`SUBSCRIBE` semantic events, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다.
- 2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` live canary에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=nats`가 통과했다. smoke/soak summary는 `nats_edges=2`, `event_protocol_counts.nats(8)=347`, NATS `REQUEST`/`MESSAGE`/`PUBLISH`/`SUBSCRIBE` semantic events, `subject=svc.lookup`, `direction=producer|consumer`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했다. cleanup 후 `enable_nats_semantic=false`, agent BPF protocol filter `HTTP,HTTP2,DNS,Redis`, NATS demo pod 삭제를 확인했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`)에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=nats`가 통과했다. final smoke summary는 `topology_protocol_counts.nats=4`, `event_semantic_protocol_counts.nats=263`, `REQUEST=106`, `MESSAGE=52`, `PUBLISH=52`, `SUBSCRIBE=53`, `subject=svc.lookup`, `direction=producer|consumer`, `status=OK`, protocol-filtered `nats_detail.sample_count=1`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, 60초 resource sample은 agent `11-45m`, `89-92Mi`, server `19m`, `67Mi`였다. cleanup 후 `enable_nats_semantic=false`, NATS demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=nats LOG=/tmp/nefi-nats-gated-2.log`가 통과했다. gate checker는 `semantic={nats:361}`, `topology={nats:4}`, `overhead_protocol=nats`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.nats=4`, `event_semantic_protocol_counts.nats=361`, `REQUEST=170`, `SUBSCRIBE=85`, `MESSAGE=53`, `PUBLISH=53`, `nats_detail.sample_count=14`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `13-49m`, `88-90Mi`, server `13m`, `78Mi`, 60초 agent `9-39m`, `88-90Mi`, server `14m`, `72Mi`였다. cleanup은 `enable_nats_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, NATS demo deployment/service 삭제를 확인했다. 최초 gated 시도에서 한 agent pod의 `BPF protocol filter` startup log가 rollout 직후 아직 조회되지 않아 cleanup만 실패했으므로, cleanup 검증은 로그 조회 retry를 사용하도록 보강했다.
- 2026-07-01 같은 클러스터에서 최신 status evidence schema 기준으로 `ghcr.io/gihongjo/nefi-agent:protocol-20260701-973e37e` NATS gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=nats LOG=/tmp/nefi-nats-gated-current.log`가 통과했다. gate checker는 `semantic={nats:260}`, `topology={nats:2}`, `overhead_protocol=nats`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.nats=2`, `event_semantic_protocol_counts.nats=260`, NATS `REQUEST=104`, `MESSAGE=52`, `PUBLISH=52`, `SUBSCRIBE=52`, protocol-filtered `nats_detail.sample_count=52`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `12-43m`, `87-89Mi`, server `21m`, `57Mi`, 60초 agent `11-50m`, `88-89Mi`, server `18m`, `62Mi`였다. cleanup은 `enable_nats_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, NATS demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 stricter gate evidence schema 기준으로 NATS gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=nats LOG=/tmp/nefi-nats-gated-strict.log`가 통과했다. gate checker는 `semantic={nats:273}`, `topology={nats:2}`, `operations={nats:{REQUEST:109}}`, `details={nats:REQUEST[command,direction,subject,reply_to,status]}`, `overhead_protocol=nats`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.nats=2`, `event_semantic_protocol_counts.nats=273`, NATS `REQUEST=109`, `MESSAGE=55`, `PUBLISH=55`, `SUBSCRIBE=54`, protocol-filtered `nats_detail.sample_count=54`, `command=REQUEST`, `subject=svc.lookup`, `reply_to=(multiple)`, `direction=producer`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 첫 smoke에서 직전 AMQP topology edge와 NATS events window가 잠깐 stale/empty로 보였지만, soak pre-smoke와 final smoke에서는 inactive clean과 expected semantic events로 정리됐다. 30초 및 60초 overhead/soak는 agent `delta`/`rates` telemetry schema, `resources.thresholds`, `duration_seconds=60`, `smoke.enabled=true`, NATS expectation, `overhead.resource_thresholds`, restart failure 0, `max_drop_delta=0`, drop/reserve/server drop failure 0을 모두 포함해 통과했다. resource sample은 30초 agent `13-39m`, `87-90Mi`, server `23m`, `66Mi`, 60초 agent `11-43m`, `89-90Mi`, server `17m`, `58Mi`였다. cleanup은 `enable_nats_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, NATS demo deployment/service 삭제를 확인했다.
- parser와 agent 단위 테스트는 PUB/REQUEST의 `direction=producer`, SUB/MSG의 `direction=consumer` metadata와 request-reply latency correlation을 검증한다.
- `make demo-nats-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-nats-soak`로 drop/reserve failure와 short soak를 확인한다.
- 검증 후 `make demo-nats-down`으로 NATS demo workload만 제거한다.

MongoDB 검증도 기본 demo에 포함하지 않고 선택형 MongoDB demo로 분리한다.

- agent canary 설정에서 `enable_mongo_semantic=true`를 명시적으로 켠다.
- `make demo-mongo-up`으로 plaintext MongoDB server와 `mongodb-trafficgen` raw OP_MSG loop를 추가하고, `mongodb trafficgen command count=` 로그를 기다린다. `mongodb-trafficgen`은 BPF frame inference와 response latency correlation을 검증하기 위해 짧은 BSON `find` command를 같은 socket에서 전송하고, 같은 fd에서 response OP_MSG를 buffered read로 수신한다. 드라이버/쉘이 만드는 압축 frame이나 분할 read에 의존하지 않는다.
- `make demo-mongo-test`는 기존 smoke 조건에 더해 `NEFI_SMOKE_EXPECT_MONGO=1`로 MongoDB command semantic edge, `demo_items` collection detail, latency detail을 요구한다.
- 2026-06-18 live 재검증에서 `make demo-protocol-validate PROTOCOL=mongo RUN_SOAK=0`가 통과했다. smoke summary에서 `topology_protocol_counts.mongodb=1`, MongoDB latency detail `command=FIND`, `database=nefi`, `collection=demo_items`, `status=OK`, MongoDB overhead `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`을 확인했다.
- 2026-06-18 short soak 재검증에서 `NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=mongo`가 통과했다. soak summary는 `status=pass`, restart failure 0, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다.
- 2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` live canary에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=mongo`가 통과했다. smoke/soak summary는 `mongo_edges=1`, `event_protocol_counts.mongodb(9)=106`, MongoDB `FIND` semantic events, `database=nefi`, `collection=demo_items`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했다. cleanup 후 `enable_mongo_semantic=false`, agent BPF protocol filter `HTTP,HTTP2,DNS,Redis`, MongoDB demo pod 삭제를 확인했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`)에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=mongo`가 통과했다. final smoke summary는 `topology_protocol_counts.mongodb=1`, `event_semantic_protocol_counts.mongodb=106`, MongoDB `FIND` semantic events, protocol-filtered `mongo_detail.sample_count=53`, `database=nefi`, `collection=demo_items`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, 60초 resource sample은 agent `9-42m`, `79-88Mi`, server `23m`, `56Mi`였다. cleanup 후 `enable_mongo_semantic=false`, MongoDB demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=mongo LOG=/tmp/nefi-mongo-gated.log`가 통과했다. gate checker는 `semantic={mongodb:106}`, `topology={mongodb:1}`, `overhead_protocol=mongo`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.mongodb=1`, `event_semantic_protocol_counts.mongodb=106`, `FIND=106`, protocol-filtered `mongo_detail.sample_count=53`, `database=nefi`, `collection=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `11-42m`, `87-89Mi`, server `23m`, `78Mi`, 60초 agent `11-43m`, `88-89Mi`, server `16m`, `57Mi`였다. cleanup은 `enable_mongo_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, MongoDB demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 최신 status evidence schema 기준으로 `ghcr.io/gihongjo/nefi-agent:protocol-20260701-973e37e` MongoDB gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=mongo LOG=/tmp/nefi-mongo-gated-current-2.log`가 통과했다. gate checker는 `semantic={mongodb:106}`, `topology={mongodb:1}`, `overhead_protocol=mongo`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.mongodb=1`, `event_semantic_protocol_counts.mongodb=106`, MongoDB `FIND=106`, protocol-filtered `mongo_detail.sample_count=55`, `database=nefi`, `collection=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `60-139m`, `82-87Mi`, server `14m`, `44Mi`, 60초 agent `8-45m`, `79-88Mi`, server `22m`, `51Mi`였다. cleanup은 `enable_mongo_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, MongoDB demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 stricter gate evidence schema 기준으로 MongoDB gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=mongo LOG=/tmp/nefi-mongo-gated-strict.log`가 통과했다. gate checker는 `semantic={mongodb:120}`, `topology={mongodb:1}`, `operations={mongodb:{FIND:120}}`, `details={mongodb:FIND[command,database,collection,status]}`, `overhead_protocol=mongo`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.mongodb=1`, `event_semantic_protocol_counts.mongodb=120`, MongoDB `FIND=120`, protocol-filtered `mongo_detail.sample_count=60`, `database=nefi`, `collection=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 30초 및 60초 overhead/soak는 agent `delta`/`rates` telemetry schema, `resources.thresholds`, `duration_seconds=60`, `smoke.enabled=true`, MongoDB expectation, `overhead.resource_thresholds`, restart failure 0, `max_drop_delta=0`, drop/reserve/server drop failure 0을 모두 포함해 통과했다. resource sample은 30초 agent `9-39m`, `79-89Mi`, server `17m`, `49Mi`, 60초 agent `7-44m`, `81-90Mi`, server `19m`, `58Mi`였다. cleanup은 `enable_mongo_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, MongoDB demo deployment/service 삭제를 확인했다.
- parser와 agent 단위 테스트는 OP_MSG top-level `$db` database metadata와 collection metadata를 검증하고, filter/update document value가 노출되지 않는지 확인한다.
- `make demo-mongo-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-mongo-soak`로 drop/reserve failure와 short soak를 확인한다.
- 검증 후 `make demo-mongo-down`으로 MongoDB demo workload만 제거한다.

Cassandra 검증도 기본 demo에 포함하지 않고 선택형 Cassandra CQL demo로 분리한다.

- agent canary 설정에서 `enable_cassandra_semantic=true`를 명시적으로 켠다.
- `make demo-cassandra-up`으로 Alpine 기반 `cassandra-sink`와 `cassandra-trafficgen` CQL frame loop를 추가하고, `cassandra trafficgen frame count=` 로그를 기다린다. synthetic frame loop는 같은 connection에서 `SELECT`, `PREPARE`, `EXECUTE`를 순서대로 만들어 prepared execution correlation을 검증한다.
- `make demo-cassandra-test`는 기존 smoke 조건에 더해 `NEFI_SMOKE_EXPECT_CASSANDRA=1`로 CQL request/response correlation, latency sample, `SELECT`/`INSERT` `query:` fingerprint detail을 요구한다.
- parser와 agent 단위 테스트는 CQL `SELECT`, `INSERT`, `CREATE TABLE`의 keyspace/table metadata를 cap/sanitize해 추정하고, `PREPARE` 성공 후 같은 connection의 `EXECUTE`는 prepared id hash 기반으로 기존 query fingerprint/keyspace/table을 복원하는지 검증한다. cache miss 시에는 `EXECUTE`/`prepared` fallback을 유지하며, CQL 원문, prepared id, literal/bind value가 resource/attributes에 노출되지 않는지 검증한다.
- 이 smoke는 parser/topology의 metadata-only CQL frame capture와 request/response correlation을 검증하는 1차 단계이며, 실제 Cassandra 서버가 query를 accept했는지는 검증하지 않는다.
- 2026-06-18 synthetic 재검증에서 `make demo-protocol-validate PROTOCOL=cassandra RUN_SOAK=0`가 통과했다. smoke summary에서 `topology_protocol_counts.cassandra=1`, CQL latency detail `SELECT`/`PREPARE`/`INSERT`, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, Cassandra overhead `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`을 확인했다.
- 2026-06-18 synthetic short soak 재검증에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=cassandra`가 통과했다. soak summary는 `status=pass`, restart failure 0, Cassandra `SELECT`/`PREPARE`/`EXECUTE` semantic events와 `table=demo_items`, `status=OK` latency detail, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다.
- 2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` synthetic canary에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=cassandra`가 통과했다. smoke/soak summary는 `cassandra_edges=1`, `event_protocol_counts.cassandra(4)=177`, Cassandra `SELECT`/`PREPARE`/`EXECUTE`/`INSERT` semantic events, `query:*` fingerprint, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했다. cleanup 후 `enable_cassandra_semantic=false`, agent BPF protocol filter `HTTP,HTTP2,DNS,Redis`, Cassandra synthetic demo pod 삭제를 확인했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`)에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=cassandra`가 통과했다. final smoke summary는 `topology_protocol_counts.cassandra=1`, `event_semantic_protocol_counts.cassandra=177`, Cassandra `SELECT=86`, `PREPARE=45`, `EXECUTE=42`, `INSERT=4` semantic events, protocol-filtered `cassandra_latency.sample_count=46`, `query:*` fingerprint, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 첫 smoke에서 이전 MongoDB topology edge가 stale window로 잠깐 남았지만 final smoke는 `stale_optional_topology_edges={}`와 MongoDB `inactive_clean`을 보고했다. 30초 및 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, 60초 resource sample은 agent `13-40m`, `81-87Mi`, server `14m`, `75Mi`였다. cleanup 후 `enable_cassandra_semantic=false`, Cassandra synthetic demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 synthetic CQL gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=cassandra LOG=/tmp/nefi-cassandra-gated.log`가 통과했다. gate checker는 `semantic={cassandra:174}`, `topology={cassandra:1}`, `overhead_protocol=cassandra`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.cassandra=1`, `event_semantic_protocol_counts.cassandra=174`, Cassandra `SELECT=85`, `PREPARE=45`, `EXECUTE=40`, `INSERT=4`, protocol-filtered `cassandra_latency.sample_count=45`, `query:*` fingerprint, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. Cassandra service edge는 service lookup DNS와 같은 source/target으로 병합되어 `protocols[]`에 `dns,cassandra`가 함께 보였지만, latency/detail 판정은 `protocol=cassandra` scope로 제한되어 CQL summary만 검증했다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `92-112m`, `87-91Mi`, server `11m`, `47Mi`, 60초 agent `9-41m`, `87-90Mi`, server `16m`, `60Mi`였다. cleanup은 `enable_cassandra_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, Cassandra synthetic demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 stricter gate evidence schema 기준으로 synthetic CQL gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=cassandra LOG=/tmp/nefi-cassandra-gated-strict.log`가 통과했다. gate checker는 `semantic={cassandra:187}`, `topology={cassandra:1}`, `operations={cassandra:{INSERT:4, SELECT:91}}`, `details={cassandra:SELECT[operation,table,status]}`, `overhead_protocol=cassandra`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.cassandra=1`, `event_semantic_protocol_counts.cassandra=187`, Cassandra `SELECT=91`, `PREPARE=48`, `EXECUTE=44`, `INSERT=4`, protocol-filtered `cassandra_latency.sample_count=49`, `query:*` fingerprint, `table=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`, `kafka_status_code_violations=[]`를 보고했다. 30초 및 60초 overhead/soak는 agent `delta`/`rates` telemetry schema, `resources.thresholds`, `duration_seconds=60`, `smoke.enabled=true`, Cassandra expectation, `overhead.resource_thresholds`, restart failure 0, `max_drop_delta=0`, drop/reserve/server drop failure 0을 모두 포함해 통과했다. resource sample은 30초 agent `12-37m`, `88-90Mi`, server `20m`, `76Mi`, 60초 agent `8-39m`, `87-90Mi`, server `17m`, `67Mi`였다. cleanup은 `enable_cassandra_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, Cassandra synthetic demo deployment/service 삭제를 확인했다.
- `make demo-cassandra-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-cassandra-soak`로 drop/reserve failure와 short soak를 확인한다.
- 검증 후 `make demo-cassandra-down`으로 Cassandra CQL demo workload만 제거한다.

Cassandra 운영 승격 전에는 실제 Cassandra server/client 기반 live smoke를 별도로 실행한다.

- `make demo-cassandra-live-up`으로 `cassandra-live` server와 `cassandra-live-trafficgen` raw CQL frame loop를 추가하고, `cassandra live trafficgen query count=` 로그를 기다린다. `cassandra-live-trafficgen`은 실제 Cassandra server에 native protocol v4 `STARTUP`/`QUERY` frame을 보내되, BPF frame inference와 response latency correlation을 검증하기 위해 같은 socket에서 짧은 `INSERT`/`SELECT` query와 buffered response read를 반복한다.
- `make demo-cassandra-live-test`는 같은 smoke 기준을 `cassandra-live-trafficgen -> cassandra-live` edge에 적용해 실제 Cassandra가 `CREATE KEYSPACE`, `CREATE TABLE`, `INSERT`, `SELECT`를 accept하는 경로를 검증한다.
- 2026-06-18 live 재검증에서 `make demo-protocol-validate PROTOCOL=cassandra-live RUN_SOAK=0`가 통과했다. smoke summary에서 `topology_protocol_counts.cassandra=3`, live CQL latency detail `CREATE`/`INSERT`/`SELECT`, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, Cassandra live overhead `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`을 확인했다.
- 2026-06-18 live short soak 재검증에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=cassandra-live`가 통과했다. soak summary는 `status=pass`, restart failure 0, live Cassandra `INSERT`/`SELECT` semantic events와 `keyspace=nefi_demo`, `table=demo_items`, `status=OK` latency detail, `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`을 보고했다.
- 2026-06-30 `ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344` live canary에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=cassandra-live`가 통과했다. smoke/soak summary는 `cassandra_edges=2`, `event_protocol_counts.cassandra(4)=188`, live Cassandra `CREATE`/`INSERT`/`SELECT` semantic events, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`를 보고했다. 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했다. cleanup 후 `enable_cassandra_semantic=false`, agent BPF protocol filter `HTTP,HTTP2,DNS,Redis`, live Cassandra demo pod 삭제를 확인했다.
- 2026-07-01 현재 클러스터(`nks_main-cluster01_609717c8-d35f-4001-b60d-d0ae08cfd977`)에서 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 RUN_SOAK=1 make demo-protocol-validate PROTOCOL=cassandra-live`가 통과했다. final smoke summary는 `topology_protocol_counts.cassandra=2`, `event_semantic_protocol_counts.cassandra=180`, live Cassandra `CREATE=8`, `INSERT=86`, `SELECT=86` semantic events, protocol-filtered `cassandra_latency.sample_count=44`, `query:*` fingerprint, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. 30초 및 60초 overhead/soak는 `events_dropped=0`, `bpf_main_ringbuf_reserve_failed=0`, `bpf_ssl_events_submitted=0`, server `hub_client_drops=0`, `store_subscriber_drops=0`, restart failure 0으로 통과했고, 60초 resource sample은 agent `10-39m`, `78-81Mi`, server `12m`, `63Mi`였다. live Cassandra workload 자체는 soak 중 약 `715-723Mi`를 사용했으며 nefi agent overhead가 아니라 검증 workload 비용으로 분리해 본다. cleanup 후 `enable_cassandra_semantic=false`, live Cassandra demo deployment/service 삭제를 확인했다.
- 2026-07-01 같은 클러스터에서 live Cassandra gated evidence 경로인 `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=cassandra-live LOG=/tmp/nefi-cassandra-live-gated.log`가 통과했다. gate checker는 `semantic={cassandra:172}`, `topology={cassandra:2}`, `overhead_protocol=cassandra-live`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.cassandra=2`, `event_semantic_protocol_counts.cassandra=172`, live Cassandra `CREATE=8`, `INSERT=82`, `SELECT=82`, protocol-filtered `cassandra_latency.sample_count=42`, `query:*` fingerprint, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`를 보고했다. final Cassandra edge는 semantic metric과 TCP hint가 병합되어 `protocols[]`에 `cassandra,tcp`가 함께 보였고, 이는 semantic edge와 TCP hint 병합 기준에 맞는다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, resource sample은 30초 agent `10-40m`, `79-89Mi`, server `16m`, `60Mi`, 60초 agent `11-37m`, `81-90Mi`, server `18m`, `56Mi`였다. live Cassandra workload 자체는 soak 중 `701-709Mi`를 사용했으며 nefi agent overhead가 아니라 검증 workload 비용으로 분리해 본다. cleanup은 `enable_cassandra_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, live Cassandra demo deployment/service 삭제를 확인했다.
- 2026-07-03 같은 클러스터에서 stricter gate evidence schema 기준으로 live Cassandra gated evidence를 다시 캡처했다. `NEFI_SMOKE_OUTPUT=summary NEFI_SOAK_SMOKE_OUTPUT=summary NEFI_OVERHEAD_OUTPUT=summary NEFI_SOAK_OVERHEAD_OUTPUT=summary NEFI_SOAK_DURATION_SECONDS=60 NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 NEFI_PROTOCOL_CLEANUP_LOG_DELAY_SECONDS=1 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=cassandra-live LOG=/tmp/nefi-cassandra-live-gated-strict.log`가 통과했다. gate checker는 `semantic={cassandra:184}`, `topology={cassandra:2}`, `operations={cassandra:{INSERT:92, SELECT:92}}`, `details={cassandra:SELECT[operation,table,status]}`, `overhead_protocol=cassandra-live`, `soak=present`, `cleanup=present`를 PASS로 판정했다. final smoke summary는 `topology_protocol_counts.cassandra=2`, `event_semantic_protocol_counts.cassandra=184`, live Cassandra `INSERT=92`, `SELECT=92`, protocol-filtered `cassandra_latency.sample_count=44`, `keyspace=nefi_demo`, `table=demo_items`, `status=OK`, `checks.unexpected_edges=0`, `checks.unexpected_nodes=0`, `stale_optional_topology_edges={}`, `events_payload_clean=true`, `events_semantic_attributes_clean=true`, `websocket_payload_clean=true`, `semantic_status_code_violations=[]`를 보고했다. final Cassandra edge는 semantic metric과 TCP hint가 병합되어 `protocols[]`에 `cassandra,tcp`가 함께 보였고, 이는 semantic edge와 TCP hint 병합 기준에 맞는다. run 초반 직전 Kafka live topology edge가 stale window로 잠깐 남았지만 soak pre-smoke와 final smoke에서는 `stale_optional_topology_edges={}`와 inactive clean으로 정리됐다. 30초 및 60초 overhead/soak는 `max_drop_delta=0`, failure 없음, restart failure 0으로 통과했고, drop/reserve/server drop failure도 0이었다. resource sample은 30초 agent `10-40m`, `80-90Mi`, server `19m`, `71Mi`, 60초 agent `8-44m`, `79-89Mi`, server `17m`, `69Mi`였다. live Cassandra workload 자체는 `cassandra-live=709-718Mi`, `cassandra-live-trafficgen=6Mi`를 사용했으며 nefi agent overhead가 아니라 검증 workload 비용으로 분리해 본다. cleanup은 `enable_cassandra_semantic=false`, `agent_bpf_protocol_filter_default=true`, agent filter `HTTP,HTTP2,DNS,Redis`, live Cassandra demo deployment/service 삭제를 확인했다.
- live target은 Cassandra JVM 비용이 크므로 기본 선택형 demo와 분리하고, canary node와 short soak에서만 사용한다. 최근 live/gated soak resource sample에서 `cassandra-live` pod는 약 701-743Mi를 사용했으므로, 이는 nefi agent overhead가 아니라 검증 workload 비용으로 별도 취급한다.
- `make demo-cassandra-live-overhead`와 `NEFI_SOAK_DURATION_SECONDS=60 make demo-cassandra-live-soak`로 drop/reserve failure와 short soak를 확인한다.
- 검증 후 `make demo-cassandra-live-down`으로 live Cassandra workload만 제거한다.

공통 검증:

- 빠른 host-safe protocol semantic 회귀: registry/UI drift만 볼 때는 `make ci-protocol-registry-drift`, parser와 server/agent semantic 경로까지 함께 볼 때는 `make ci-protocol-semantics`를 사용한다. Linux agent semantic enricher 실행 검증은 `make ci-linux-agent`로 확인한다.
- protocol 승격 evidence gate 회귀: `scripts/ci/test-protocol-gate-check.py`와 `make ci-k8s-check-scripts`로 protocol alias별 smoke/overhead/soak/cleanup mapping, resource threshold, cleanup BPF filter, 공통 semantic status/code consistency gate, Kafka status sanity gate, latency detail edge-level `avg_latency_ms`/`p50_ms`/`p95_ms`/`p99_ms`, `methods[].status_counts`, `methods[].attributes`, `event_semantic_operation_counts` 유지 여부를 확인한다.
- parser unit test: 정상 frame, truncated frame, malformed payload, redaction.
- HTTP/gRPC parser unit test: query string 미노출, path cap, malformed path 무시.
- agent test: protocol filter, metadata-only 전송, sender queue drop 없음.
- server test: generic semantic aggregation, latency summary, protocol/operation/resource cap.
- UI test: Dashboard endpoint protocol filter(`/ws` stats와 REST stats), Topology/Latency protocol badge/filter/detail panel, TCP-only protocol filter의 semantic latency no-fetch 상태, truncation 표시.
- Kubernetes smoke: 기본 protocol은 `make demo-test`, 선택형 protocol은 `make demo-<protocol>-test`; payload-free/API-WebSocket semantic attribute allowlist와 latency detail edge-level `avg_latency_ms`/`p50_ms`/`p95_ms`/`p99_ms`, `methods[].status_counts` 확인 후 `make demo-overhead` 또는 protocol별 `*-overhead`, short soak를 실행.
- 운영 검증: enable 전후 `events_read/sent`, `events_filtered`, `bpf_main_events_submitted`, `events_dropped`, `bpf_*_reserve_failed`, CPU/memory를 비교하고, overhead summary의 `protocol` field가 검증 대상과 일치하는지 확인한다. `NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES=250 NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB=256 NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES=500 NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB=512 RUN_SOAK=1 make demo-protocol-validate-gated PROTOCOL=<protocol> LOG=/tmp/nefi-<protocol>.log`로 evidence 저장과 gate 판정을 한 번에 수행한다. gated runner는 optional protocol enable 전에 `make demo-latency-schema-check`와 같은 live server latency schema preflight를 실행해 `/api/v1/topology/edge/latency`의 edge-level `avg_latency_ms`/`p50_ms`/`p95_ms`/`p99_ms`가 현재 schema인지 확인한다. `p50_ms`가 없거나 `null`인 stale server image는 canary workload 배포 전에 거부한다. 기존 로그에는 `python3 scripts/protocol-gate-check.py --protocol <protocol> --log /tmp/nefi-<protocol>.log --require-soak --require-resource-thresholds` 또는 `make protocol-gate-check PROTOCOL=<protocol> LOG=/tmp/nefi-<protocol>.log`를 사용한다. gated evidence는 smoke summary의 `checks.unexpected_edges=0`과 `checks.unexpected_nodes=0`, overhead summary의 agent `delta`/`rates` telemetry schema와 `resources.thresholds`, soak summary의 `duration_seconds`, `smoke.enabled=true`, protocol expectation, `overhead.resource_thresholds`, cleanup summary의 `config_disabled=true`와 `agent_bpf_protocol_filter_default=true`를 모두 포함해야 한다.
- gated evidence는 status/code, operation, detail attribute, edge latency percentile 검증 결과도 현재 schema로 포함해야 한다. `semantic_status_code_violations=[]`와 `kafka_status_code_violations=[]`가 빈 list로 존재해야 하며, latency detail의 protocol별 성공 summary에는 edge-level `avg_latency_ms`, `p50_ms`, `p95_ms`, `p99_ms`와 `methods[].status_counts`의 status code `0` count, protocol-specific `methods[].attributes`가 있어야 한다. smoke summary의 `event_semantic_operation_counts`에는 SQL `CREATE/INSERT/SELECT`, Kafka `PRODUCE/FETCH`, AMQP `PUBLISH`, NATS `REQUEST`, MongoDB `FIND`, Cassandra `INSERT/SELECT` 같은 protocol별 필수 operation count가 있어야 한다. 필드가 없는 오래된 로그는 stale evidence로 보고 같은 image/tag에서 다시 캡처한다.
- system/CNI namespace exclusion 유지 확인.

## 완료 기준

각 protocol은 다음 조건을 모두 만족해야 완료로 본다.

- raw payload 없이 topology semantic edge가 생성된다.
- protocol-specific metadata가 redaction/cap 정책을 통과한다.
- TCP-only fallback과 semantic edge 병합이 기존 UI 의미 구분을 깨지 않는다.
- `/api/v1/topology`, `/api/v1/topology/edge/latency`, `/ws`에서 protocol label과 summary가 일관되고, latency detail의 `avg_latency_ms`/`p50_ms`/`p95_ms`/`p99_ms`와 `status_counts`가 UI latency/status distribution과 smoke 기준을 만족한다.
- `make demo-overhead` 또는 protocol별 `*-overhead`, short soak에서 drop/reserve failure delta가 0이다.
- canary에서 CPU/memory budget을 초과하지 않는다.
- 문서, topology edge matrix, troubleshooting, user guide가 같은 protocol 상태를 설명한다.
