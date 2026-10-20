# Messaging 관측과 결과 분리 설계

## 상태와 목적

2026-10-20 코드 검토에서 확인한 AMQP/NATS 집계 의미의 불일치를 기록한다.
이 문서는 [protocol 확장 로드맵](protocol-expansion-roadmap.ko.md)의 metadata-only
정책과 [edge matrix](topology-edge-matrix.ko.md)의 완료 응답 기준을 지키면서,
단방향 messaging 의존성도 시각화하기 위한 수정 제안이다.

**관측/결과 분리는 사용자 승인을 받았으며 구현 중이다. 새 API 표현은 아직 미완료다.** 아래의 AMQP
종료 처리만 별도로 수정했다. 메모리 정책, protocol 기본 활성화와 클러스터 배포는
이 검토에서 변경하지 않는다.

## 확인한 현재 동작

| 위치 | 현재 동작 | 문제 |
| --- | --- | --- |
| `cmd/nefi-agent/semantic_enricher.go:enrichNATS` | standalone PUB/SUB/MSG를 `semanticStandaloneMetadata`로 전달 | 발행/구독 관측만으로 처리 결과를 알 수 없음 |
| `semanticStandaloneMetadata` | 오류가 아니면 `SemanticResultSuccess` 설정. AMQP standalone도 같은 helper 사용 | `OBSERVED` 상태가 성공으로 승격됨 |
| `internal/server/aggregator/aggregator.go:semanticRecordFields` | unknown이 아닌 결과를 metric으로 집계하고 unknown은 제외 | agent를 unknown으로만 바꾸면 성공 오인은 줄지만 기존 messaging semantic edge도 사라질 수 있음 |
| `Aggregator.Snapshot` | success / total로 success rate 계산 | 관측이 success로 들어오면 확인되지 않은 성공률이 표시됨 |
| `docs/topology-edge-matrix.ko.md` | `traffic_metric`은 완료된 semantic response만 허용 | 위 standalone 경로가 문서 불변 조건에 부합하지 않음 |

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

## 권장 결과 모델

| 분류 | 예 | topology | 성공/실패·latency |
| --- | --- | --- | --- |
| pending | reply를 기다리는 NATS request, confirm-mode AMQP publish | 기존 TCP 관계 유지; 완료 count로 올리지 않음 | 제외 |
| protocol observation | NATS PUB/SUB/unsolicited MSG, confirm 없는 AMQP publish/deliver | protocol/operation/resource 관측 관계 유지 | 성공으로 추정하지 않음 |
| confirmed protocol result | 반대 방향 NATS reply, correlation된 AMQP broker Ack/Nack | 결과 metric edge | 확인한 protocol 결과만 집계 |
| control | 정상 close, heartbeat/flow control, confirm mode 설정 | 별도 수집 metric으로 세지 않음 | 요청 완료로 세지 않음 |

여기서 AMQP broker Ack는 consumer 처리 완료의 증거가 아니다. NATS reply 수신도
본문에 들어 있는 업무 성공/실패를 알 수 있다는 뜻이 아니다. metadata-only를 유지하며
UI에 표시하는 결과의 의미를 protocol별로 명시해야 한다.

## 구현 제안

1. `pending/unknown=0`, `success=1`, `error=2`는 유지하고 명시적인 observation 결과를 추가한다. 후보 값은 `observed=3`이다. 현재 proto는 uint32지만 validator, sender, collector, REST/WebSocket serializer와 문서의 값 정의를 함께 변경해야 한다. pending을 observed로 재해석하지 않는다.
2. AMQP/NATS agent에서 관측과 확인된 결과를 명시적으로 분기한다. NATS 1xx control이나 알려지지 않은 header status를 성공 reply로 승격하지 않는다. AMQP confirm/consumer ack를 혼동하지 않는다.
3. 기존 `total/success/error/semantic_count/latency`는 확인된 결과 기준을 유지한다. 별도의 bounded `observed_count`와 protocol/operation/resource 관측 summary를 추가해 단방향 관계가 사라지지 않게 한다. 관측 수는 중복 제거된 업무 요청 수라는 의미가 아니다.
4. observed-only edge의 kind/source/UI 분류를 새로 정의한다. 예시 이름은 `protocol_observation`이며 최종 이름과 schema는 구현 시 확정한다. `tcp_only`나 Service backend로 오인하지 않고, protocol badge와 관측 수는 표시하되 성공률/latency는 숨긴다. 결과 metric/TCP와 병합돼도 관측 수와 결과 수를 분리한다.
5. Dashboard/Topology/edge detail/Latency 및 REST/WebSocket client를 함께 검증한다. 관측만 있을 때 0% 또는 100% 성공으로 표시하지 않는다. 관측 metadata가 latency sample, 성공 status code 0 분포와 RPS에 들어가지 않게 한다.
6. 기존 `hasCompletedTLSMetadata`의 unknown 여부 검사도 새 observation 값을 완료 결과로 취급하지 않도록 고친다. 초기 관측 분리는 plaintext 선택형 경로에서 검증하고, TLS observation을 허용하는 정책은 별도 신뢰도/격리 gate로 검증한다.
7. 구버전 collector는 새 결과 값을 거부할 수 있다. agent/server/UI를 같은 소스의 이미지로 검증하고 한 노드에서 canary/원복한다. 기존 결과 metric과 기본 on protocol이 보존되는지 확인한 뒤 승격한다.

## Stream 연결의 추가 선행 조건

`StreamParser`는 연속된 바이트라는 근거가 필요하다. 현재 `DataEvent`에는 timestamp,
PID/fd, direction, MsgSize는 있지만 연결 generation/socket cookie나 방향별 stream
offset/sequence는 없다. 다음 이유로 parser를 바로 호출하는 것만으로 지원을 선언할 수 없다.

- BPF가 인식한 protocol은 connection에 pin되지만 attach/관측 시작 시 첫 이벤트가 frame 시작이라는 보장은 없다. 최초 inference 이전의 분할 header도 복원할 수 없다.
- 4096-byte capture보다 긴 syscall의 누락분, ringbuf reserve 실패와 FD/PID 재사용을 구분해야 한다. MsgSize로 확인한 capture truncation은 즉시 parser/pending state를 폐기해야 한다. sender drop은 parser 입력 누락이 아니라 이미 만든 metadata의 전송 손실이므로 별도로 판정한다.
- ringbuf의 전역 drop 카운터만으로 특정 연결의 모든 chunk가 연속이었다고 입증할 수 없다. 연결 식별과 sequence/offset 같은 근거 또는 보수적인 무효화 정책을 먼저 설계해야 한다.
- cache TTL/cap 만료 후 본문 중간에서 새 parser를 만들어 재동기화하면 body를 control line으로 오인할 수 있다. plain/TLS source와 방향도 correlation key에서 분리해야 한다.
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
