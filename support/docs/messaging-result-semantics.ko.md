# Messaging 관측과 결과 분리 설계

## 상태와 목적

2026-10-20 코드 검토에서 확인한 AMQP/NATS 집계 의미의 불일치를 기록한다.
이 문서는 [protocol 확장 로드맵](protocol-expansion-roadmap.ko.md)의 metadata-only
정책과 [edge matrix](topology-edge-matrix.ko.md)의 완료 응답 기준을 지키면서,
단방향 messaging 의존성도 시각화하기 위한 결과 모델과 검증 기준이다.

**사용자 승인에 따라 agent/server/UI에 관측/결과 분리를 구현했다. 클러스터 canary와
운영 overhead/soak gate는 아직 미완료다.** 메모리 정책, protocol 기본 활성화와
클러스터 배포는 이 변경에서 수정하지 않는다.

## 수정 전 확인한 동작

| 위치 | 현재 동작 | 문제 |
| --- | --- | --- |
| `source/cmd/nefi-agent/semantic_enricher.go:enrichNATS` | standalone PUB/SUB/MSG를 `semanticStandaloneMetadata`로 전달 | 발행/구독 관측만으로 처리 결과를 알 수 없음 |
| `semanticStandaloneMetadata` | 오류가 아니면 `SemanticResultSuccess` 설정. AMQP standalone도 같은 helper 사용 | `OBSERVED` 상태가 성공으로 승격됨 |
| `source/internal/server/aggregator/aggregator.go:semanticRecordFields` | unknown이 아닌 결과를 metric으로 집계하고 unknown은 제외 | agent를 unknown으로만 바꾸면 성공 오인은 줄지만 기존 messaging semantic edge도 사라질 수 있음 |
| `Aggregator.Snapshot` | success / total로 success rate 계산 | 관측이 success로 들어오면 확인되지 않은 성공률이 표시됨 |
| `support/docs/topology-edge-matrix.ko.md` | `traffic_metric`은 완료된 semantic response만 허용 | 위 standalone 경로가 문서 불변 조건에 부합하지 않음 |

기존 Linux/arm64 `TestSemanticEnricherNATSPublishAndError`,
`TestSemanticEnricherNATSRequestReplyLatency`,
`TestSemanticEnricherNATSSameDirectionMessageDoesNotCloseRequest`를 실제 실행해
통과한 것을 확인했다. 첫 테스트는 publish 관측을 success로 기대하고 있다.
따라서 기존 테스트의 통과는 이 기준을 구현하고 있다는 증거이지, 브로커 수락이나
consumer 처리가 성공했다는 증거가 아니다. 기존 NATS request/reply의 정상 응답
correlation 자체와 standalone 관측의 의미 문제는 구분한다.

## 별도로 수정한 AMQP 종료 처리

- `channel.close` / `connection.close`의 reply code `200`을 오류로 분류하던 동작을 수정했다. `200`은 정상 종료에 쓰인다. 근거: [RabbitMQ Erlang client guide](https://www.rabbitmq.com/client-libraries/erlang-client-user-guide).
- parser는 정상 종료를 `OBSERVED`, error=false, semantic status code 0으로 구분한다. agent는 이 제어 프레임을 성공/오류 traffic metric 후보로 전송하지 않는다. reply-text는 계속 버린다.
- 정상/오류 채널 종료 모두 해당 `(pod,pid,fd,channel)`의 confirm sequence와 pending publish를 지운다. 연결 종료는 같은 `(pod,pid,fd)`의 모든 채널을 지운다. 다른 Pod/PID/fd/채널의 상태는 보존한다.
- 재사용된 채널에서 과거 delivery tag가 새 ACK와 매칭되지 않게 한다. 종료 뒤 confirm mode를 다시 시작한 채널의 새 publish/ACK는 정상 correlation되어야 한다.
- 정상 종료 오분류와 pending 잔존은 수정 전 회귀 테스트에서 각각 실패하는 것을 재현했다. 이 수정은 standalone publish/deliver의 관측과 성공 분리 전체를 해결한 것이 아니다.
- 추가 map 순회는 close 처리 시에만 수행하며 기존 bounded cache를 사용한다. 상시 scanner, 새 BPF map, protocol enable 변경은 없다. 운영 close 폭주 시 CPU 비용까지 0이라고 주장하지 않는다.

## 결과 모델

| 분류 | 예 | topology | 성공/실패·latency |
| --- | --- | --- | --- |
| pending | reply를 기다리는 NATS request, confirm-mode AMQP publish | 기존 TCP 관계 유지; 완료 count로 올리지 않음 | 제외 |
| protocol observation | NATS PUB/SUB/unsolicited MSG, confirm 없는 AMQP publish/deliver | protocol/operation/resource 관측 관계 유지 | 성공으로 추정하지 않음 |
| confirmed protocol result | 반대 방향 NATS reply, correlation된 AMQP broker Ack/Nack | 결과 metric edge | 확인한 protocol 결과만 집계 |
| control | 정상 close, heartbeat/flow control, confirm mode 설정 | 별도 수집 metric으로 세지 않음 | 요청 완료로 세지 않음 |

여기서 AMQP broker Ack는 consumer 처리 완료의 증거가 아니다. NATS reply 수신도
본문에 들어 있는 업무 성공/실패를 알 수 있다는 뜻이 아니다. metadata-only를 유지하며
UI에 표시하는 결과의 의미를 protocol별로 명시해야 한다.

## 구현 계약

1. `pending/unknown=0`, `success=1`, `error=2`를 유지하고 `observed=3`을 추가했다. proto uint32 필드 번호와 기존 wire 값은 바꾸지 않았다. pending을 observed로 재해석하지 않는다.
2. AMQP/NATS agent에서 관측과 확인된 결과를 명시적으로 분기한다. NATS 1xx control이나 알려지지 않은 header status를 성공 reply로 승격하지 않는다. AMQP confirm/consumer ack를 혼동하지 않는다.
3. 기존 `total/success/error/semantic_count/latency`는 확인된 결과 기준을 유지한다. 별도의 bounded `observed_count`와 protocol/operation/resource 관측 summary를 추가해 단방향 관계가 사라지지 않게 한다. 관측 수는 중복 제거된 업무 요청 수라는 의미가 아니다.
4. observed-only edge의 kind와 observation source는 `protocol_observation`, UI state는 `protocol_only`다. `tcp_only`나 Service backend로 오인하지 않고, protocol badge와 관측 수는 표시하되 성공률/latency는 숨긴다. 결과 metric/TCP와 병합돼도 관측 수와 결과 수를 분리한다.
5. Dashboard/Topology/edge detail/Latency 및 REST/WebSocket client를 함께 검증한다. 관측만 있을 때 0% 또는 100% 성공으로 표시하지 않는다. 관측 metadata가 latency sample, 성공 status code 0 분포와 RPS에 들어가지 않게 한다.
6. 기존 `hasCompletedTLSMetadata`의 unknown 여부 검사도 새 observation 값을 완료 결과로 취급하지 않도록 고친다. 초기 관측 분리는 plaintext 선택형 경로에서 검증하고, TLS observation을 허용하는 정책은 별도 신뢰도/격리 gate로 검증한다.
7. 구버전 collector는 새 결과 값을 거부할 수 있다. agent/server/UI를 같은 소스의 이미지로 검증하고 한 노드에서 canary/원복한다. 기존 결과 metric과 기본 on protocol이 보존되는지 확인한 뒤 승격한다.

### API와 저장 한도

- 기존 `total/success/error/semantic_count/avg_latency_ms`는 확인된 protocol 결과만 센다. 관측 전용 edge의 이 값들은 호환상 0이며 UI는 이를 0% 성공률 또는 0ms 측정값으로 표시하지 않는다.
- `observed_count`는 미확인 관측 수, `observed_protocol_counts`는 protocol별 미확인 관측 수다. 양쪽 workload의 관측이 함께 들어오면 각각 세므로 업무 메시지 수나 중복 제거된 요청 수가 아니다.
- `observation_summaries[]`에는 `protocol/operation/resource/count`만 담는다. edge의 1초 bucket과 조회 window 병합 결과 각각 최대 64개 key를 보관한다. `observation_summary_limit`, `observation_summaries_truncated`로 생략을 알리며 전체 관측 수는 계속 누적한다. cap 이후 새 key를 순회해 복원하지 않는다.
- Dashboard/REST stats/WebSocket stats의 관측 행은 Pod/protocol당 하나로 합친다. `method=OBSERVED`, `path=(observations)`이며 실제 operation/resource는 Topology의 capped 상세에서 확인한다.
- 결과와 관측이 섞인 edge는 `traffic_metric`을 유지하며 `confirmed_protocols`로 실제 결과가 있는 protocol을 알려준다. 관측만 있는 protocol을 선택하면 다른 protocol의 latency를 조회하지 않는다.
- NATS `PUBLISH/SUBSCRIBE/REQUEST`, AMQP `PUBLISH` 관측은 command 방향을 사용한다. NATS `MESSAGE`, AMQP `DELIVER`는 응답/전달 방향을 사용해 client -> broker 의존성을 유지한다. 관측은 latency 시계열과 status 분포에서 제외한다.
- sender와 collector는 `observed=3`의 latency/status code/완료 status 속성을 제거하며 상충하는 HTTP/gRPC 완료 metadata도 지운다. 원문 payload는 계속 전송/보관하지 않는다.

### 비용과 검증 범위

새 BPF map, probe, scanner, polling loop는 추가하지 않았다. 관측 counter와 bounded summary map,
API 직렬화 비용 및 bucket 구조체 필드 크기는 증가한다. 상세 map은 관측이 들어올 때만 만들고
관측이 없는 edge에는 새 API 상세 필드를 보내지 않는다. 로컬 microbenchmark는 운영
CPU/RSS 예산이나 이전 버전 대비 개선을 입증하지 않으므로 단일 노드 측정을 대체하지 않는다.

검증 코드는 `semantic_observations_test.go`, 각 계층의 `observations_test.go`,
`support/scripts/ui-topology-filter-check.mjs`, `support/scripts/ui-topology-screenshot-check.mjs`에 있다.
현재 소스로 재배포하지 않았으므로 아래의 live canary 완료 기준은 남아 있다.

2026-10-20 로컬 검증:

- `make ci-protocol-semantics ci-protocol-docs ci-ui-topology`: 통과. protocol registry/BPF ABI guard, 기존 parser/집계/API/Hub와 UI 빌드 회귀 검사를 포함한다.
- host `go test -race`의 model/sender/collector/aggregator/API/Hub: 통과. Linux/arm64 컨테이너의 agent/sender/collector/aggregator race 검사도 통과했다.
- `npm --prefix source/ui run test:topology:screenshot`: 설치된 Chrome을 별도 테스트 브라우저로 사용해 통과. canvas nonblank, 관측 전용 패널의 성공률·latency 부재, 관측 필터의 no-fetch, 혼합 edge, 기존 SQL/DNS/messaging 상세, Dashboard WebSocket/REST를 검증했다. 실제 클러스터 통신 결과가 아니라 고정 fixture 기반 UI 증거다.
- 기존 method-cap API 테스트의 고정 50ms 대기를 집계 완료 조건/3초 제한으로 교체했다. 해당 테스트와 observation API 회귀를 race 모드에서 10회 반복해 통과했다.

## 배포 전 검증 도구

`support/scripts/observation_contract.py`는 REST event/topology와 WebSocket event의 관측 계약을
검사한다. 관측의 성공 status/latency 오염, 잘못된 kind/source, protocol별 관측 합계,
summary 64개 cap/중복/누락, 혼합 edge의 confirmed_protocols와 결과 성공률을 확인한다.
smoke는 관측 summary에도 기존 metadata redaction 검사를 적용한다. 검출 결과는 위치와
사유만 반환하며 body/resource 원문을 오류 메시지에 복사하지 않는다.

모든 protocol 승격 로그에는 `observation_contract_version=1`과
`observation_contract_violations=[]`가 필요하다. AMQP/NATS는
`observation_event_protocol_counts`와 `observation_topology_protocol_counts`에서 대상
protocol의 양수 count도 요구한다. 기존 confirmed reply/Ack/Nack latency/detail 조건을
대체하지 않으며 두 종류의 evidence를 모두 확인한다. API 호출별 window가 다르므로
event 수와 topology 수가 같아야 한다는 조건은 두지 않는다.

검증은 명시적으로 실행하는 smoke/CI에서만 동작한다. agent/server의 상시 polling,
BPF ABI, protocol 기본 flag, 메모리 정책은 바꾸지 않는다. 이전 성공 로그를 새 계약의
운영 승격 증거로 재해석하지 않으며, 새 이미지로 다시 canary해야 한다.

AMQP demo는 같은 연결의 channel 2에서 confirm 없는 `nefi.demo.observed` 발행을,
channel 1에서 Confirm.Select 이후 기존 `nefi.demo` 발행/Ack를 만든다. 새 Pod/연결은
추가하지 않지만 데모 traffic 자체는 증가하므로 새 overhead evidence를 캡처해야 한다.
YAML은 기존 Kubernetes YAML decoder로 읽고 embedded Python의 실제 전송 순서를
offline socket으로 검증한다. `NEFI_AMQP_DEMO_TEST_ADDR=<loopback-ip:port>`를 명시하면
같은 프로그램을 로컬 RabbitMQ에서 3회 실행하는 opt-in 테스트도 제공한다. 기본 CI는
네트워크에 연결하지 않는다. 이 테스트는 broker와의 frame 호환성 검사이며 BPF capture나
현재 agent의 운영 메모리 예산을 입증하지 않는다.

2026-10-20 검증 도구 보강 결과: `make ci-protocol-gate-check`,
`make ci-k8s-check-scripts`, `make ci-protocol-docs`, `make ci-security-privacy`가
통과했다. 기본 관측 계약 테스트는 12개 통과/명시적 broker 시험 1개 skip이며,
demo manifest와 같은 RabbitMQ digest의 격리된 로컬 broker를 지정한 실행에서는
13개 모두 통과했다. 관측/confirm 채널을 함께 사용하는 실제 demo 프로그램을 새
연결로 3회 실행했고 사용한 container/익명 volume은 제거했다. 최초 로컬 준비 검사의
root 진단 명령이 cookie 소유권 문제를 일으켜 broker가 종료됐으며, broker 사용자로
진단해 해결한 뒤 재검증했다. 이 실패는 nefi agent OOM이나 클러스터 장애가 아니다.

## Stream 연결의 추가 선행 조건

FD 재사용의 opt-in 실패 재현과 공통 capture 계층의 승인/검증 경계는
[연결 수명 설계](connection-lifecycle-design.ko.md)에서 관리한다. 현재 관측/결과 분리는
완료된 이벤트의 분류를 고친 것이며, 다른 연결끼리의 잘못된 correlation까지 해결한
것은 아니다. 그 경계의 재현 테스트는 아직 실패하고 신규 운영 승격의 선행 조건이다.

`StreamParser`는 연속된 바이트라는 근거가 필요하다. 현재 `DataEvent`에는 timestamp,
PID/fd, direction, MsgSize는 있지만 연결 generation/socket cookie나 방향별 stream
offset/sequence는 없다. 다음 이유로 parser를 바로 호출하는 것만으로 지원을 선언할 수 없다.

- BPF가 인식한 protocol은 connection에 pin되지만 attach/관측 시작 시 첫 이벤트가 frame 시작이라는 보장은 없다. 최초 inference 이전의 분할 header도 복원할 수 없다.
- 4096-byte capture보다 긴 syscall의 누락분, ringbuf reserve 실패와 FD/PID 재사용을 구분해야 한다. MsgSize로 확인한 capture truncation은 즉시 parser/pending state를 폐기해야 한다. sender drop은 parser 입력 누락이 아니라 이미 만든 metadata의 전송 손실이므로 별도로 판정한다.
- ringbuf의 전역 drop 카운터만으로 특정 연결의 모든 chunk가 연속이었다고 입증할 수 없다. 연결 식별과 sequence/offset 같은 근거 또는 보수적인 무효화 정책을 먼저 설계해야 한다.
- cache TTL/cap 만료 후 본문 중간에서 새 parser를 만들어 재동기화하면 body를 control line으로 오인할 수 있다. plain/TLS source와 방향도 correlation key에서 분리해야 한다.
- AMQP confirm state도 현재 `(pod,pid,fd,channel)` key를 사용한다. protocol close를 관측하면 정리하지만, close 없이 끊긴 socket의 FD/channel 재사용까지 같은 연결로 볼 위험은 별도 lifecycle/generation 검증이 필요하다. 위 데모의 관측 채널은 confirm을 켜지 않으며 이 FD 재사용 경계를 입증하는 시험은 아니다.
- 한 syscall에 여러 메시지가 있으면 기존의 metadata 1개 반환/전송 경로를 batch 경로로 확장해야 한다. 결과별 최초 header timestamp와 올바른 remote metadata를 보존한다.

필요한 BPF ABI 확장은 크기/정렬/양 아키텍처 generated 파일/fresh checkout build와
drop·메모리 예산 검증을 동반한다. 승인 대기 중인 memory 정책과 30분 gate를 우회해
전역 capture 또는 TLS attach를 켜지 않는다.

## 완료 기준

- 관측만 있는 발행·구독이 사라지지 않고 성공률·latency도 만들어 내지 않는다.
- 정상 close/control/1xx가 성공·오류 요청 수나 pending 완료를 늘리지 않는다.
- correlation된 reply/Ack/Nack와 명시적 오류 결과는 기존 metric으로 유지된다.
- parser/agent/sender/collector/aggregator/API/UI에 observation/결과 혼합과 unknown/control의 회귀 테스트가 있다.
- standalone 관측만 있는 demo와 confirmed request/reply demo를 각각 검증한다. UI는 observed-only, result-only, TCP 병합, Service backend를 모두 구분한다.
- 원문 message/header/body를 agent 밖으로 보내지 않고 resource cardinality cap을 유지한다.
- 현재 소스의 단일 노드 canary, overhead/soak, system/CNI 보호, 기존 이미지/범위 원복을 확인한다.
