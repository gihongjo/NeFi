# collector write path 보안 설계

이 문서는 `nefi-collector:9090` gRPC write 경로의 신뢰 경계와 agent identity 검증 선택지를 정리한다. 현재 MVP는 collector 자체 인증을 구현하지 않고, Service split, `ClusterIP`, 외부 노출 금지, 선택 적용 NetworkPolicy로 write 경로를 제한한다. collector를 더 넓은 네트워크 경계에 노출해야 하는 운영 환경에서는 이 문서의 agent identity 설계 중 하나를 먼저 선택해야 한다.

## 현재 결정

현재 기본 배포 결정은 다음과 같다.

- `nefi-server` Service는 HTTP/API/UI/WebSocket `8080`만 노출한다.
- `nefi-collector` Service는 gRPC collector `9090`만 노출한다.
- 두 Service는 모두 `ClusterIP`이며, `NodePort`, `LoadBalancer`, 외부 ingress로 직접 노출하지 않는다.
- agent는 `--server-addr=nefi-collector.nefi.svc.cluster.local:9090`로 collector에 연결한다.
- 선택 적용용 [network-policy-collector-agent-only.example.yaml](../deploy/network-policy-collector-agent-only.example.yaml)은 collector source를 `nefi-agent`로 제한하는 예제다.
- `nefi-agent`는 `hostNetwork`를 사용하므로 NetworkPolicy source selector가 CNI별로 다르게 동작할 수 있다. 적용 전 canary에서 `make demo-test`와 `make demo-overhead`를 수행한다.

이 결정은 collector를 cluster 내부 agent 전용 write 경로로 보는 MVP 기준이다. collector에 접근 가능한 임의 client가 있으면 fake event, fake telemetry, store pressure로 topology와 overhead 판단을 오염시킬 수 있다.

## 위협 모델

| 위협 | 영향 | MVP 통제 |
| --- | --- | --- |
| 내부 Pod가 collector로 fake event 전송 | topology edge, latency, protocol count 오염 | collector Service 분리, `ClusterIP`, NetworkPolicy 예제 |
| 내부 Pod가 fake telemetry 전송 | agent 상태, drop/reserve counter, attach 상태 오염 | collector Service 분리, 운영 접근 source 제한 |
| 대량 event stream 전송 | store/hub pressure, CPU/memory 증가 | Service 노출 제한, resource budget/soak 기준 |
| collector 외부 공개 | 외부에서 topology 오염과 pressure 유발 | `NodePort`/`LoadBalancer`/ingress 금지 verifier |
| 단순 shared secret 유출 | fake client가 정상 agent처럼 동작 | secret rotation과 감사가 약하므로 기본 선택 아님 |

## Agent Identity 선택지

### 1. NetworkPolicy 유지

현재 MVP 기본값이다.

- 장점: 코드 변경과 key 배포가 없다.
- 장점: Service split과 함께 collector write 경로를 운영 네트워크 경계 안에 둔다.
- 한계: hostNetwork agent source가 CNI에 따라 selector 기반 NetworkPolicy와 다르게 동작할 수 있다.
- 한계: collector에 도달한 gRPC client 자체를 application layer에서 식별하지 않는다.

적합한 경우:

- collector가 `ClusterIP` 내부로만 유지된다.
- cluster 내부 접근 통제가 충분하고, nefi namespace 접근자가 제한되어 있다.
- CNI별 NetworkPolicy canary 결과가 확인됐다.

### 2. Kubernetes ServiceAccount TokenReview

agent가 projected service account token을 gRPC metadata로 보내고, server가 Kubernetes TokenReview API로 검증하는 방식이다.

설계 기준:

- agent ServiceAccount는 `nefi-agent`로 제한한다.
- token audience는 `nefi-collector` 같은 collector 전용 audience로 둔다.
- server는 TokenReview 권한만 추가로 가진다.
- collector는 namespace/name이 `nefi/nefi-agent`인 token만 수락한다.
- token이 없거나 audience/issuer/subject가 맞지 않으면 stream을 거부한다.
- token 검증 실패는 topology event로 저장하지 않고 collector counter/log에만 남긴다.

장점:

- Kubernetes identity를 사용하므로 별도 secret 배포가 없다.
- token rotation과 audience를 Kubernetes에 맡길 수 있다.
- fake client negative test를 단위/integration test로 만들기 쉽다.

비용:

- server RBAC에 TokenReview 권한이 추가된다.
- collector stream마다 검증 cache/TTL이 필요하다.
- 비 Kubernetes 실행이나 local 개발 경로에는 별도 우회 또는 dev token 전략이 필요하다.

선택 조건:

- `nefi-collector:9090` 접근 source를 NetworkPolicy만으로 충분히 설명하기 어렵다.
- 내부 multi-tenant cluster에서 nefi namespace 밖 Pod가 collector Service에 도달할 수 있다.
- 운영 감사에서 application-layer agent identity가 필요하다.

### 3. mTLS

agent와 collector가 서로 인증서를 검증하는 방식이다.

장점:

- Kubernetes API TokenReview 호출 없이 connection layer에서 강한 identity를 제공한다.
- SPIRE, cert-manager 같은 기존 workload identity 체계와 결합할 수 있다.

비용:

- 인증서 발급, rotation, trust bundle 관리가 필요하다.
- local 개발, canary, rollback 절차가 복잡해진다.
- 현재 MVP의 단순 배포 경로보다 운영 전제가 크다.

선택 조건:

- 조직에 workload mTLS 인프라가 이미 있다.
- collector write 경로가 cluster 내부 network boundary만으로 충분히 보호되지 않는다.
- 감사와 compliance 요구가 TokenReview보다 강하다.

### 4. Shared Secret 또는 HMAC

agent와 server가 같은 Secret을 공유하고 gRPC metadata에 HMAC 또는 bearer token을 보내는 방식이다.

장점:

- 구현이 단순하다.
- Kubernetes TokenReview 권한이 필요 없다.

한계:

- Secret 유출 시 fake client 방어가 약하다.
- rotation, audit, per-agent identity가 약하다.
- hostNetwork privileged agent와 같은 namespace Secret 접근 정책을 함께 검토해야 한다.

현재 기본 선택으로 두지 않는다. 임시 canary나 air-gapped 환경에서만 별도 설계 후 검토한다.

## 권장 단계

1. MVP와 기본 운영: Service split, `ClusterIP`, 외부 노출 금지, NetworkPolicy 예제를 유지한다.
2. 내부 multi-tenant 운영: TokenReview 기반 agent identity를 우선 검토한다.
3. workload identity 인프라가 있는 운영: mTLS를 검토한다.
4. collector를 ingress, NodePort, LoadBalancer로 직접 노출하는 구성은 금지한다. 인증을 추가해도 기본 금지를 해제하지 않는다.

## 검증 기준

현재 MVP 기준:

- `make deploy-verify`가 `nefi-server`와 `nefi-collector` Service split을 확인한다.
- `make deploy-verify`가 `NodePort`/`LoadBalancer` 노출을 거부한다.
- `make ci-security-privacy`가 collector write 경로 정책 문서와 deploy verifier guard를 확인한다.
- NetworkPolicy 예제를 적용한 canary에서는 `make demo-test`, `make demo-overhead`를 통과해야 한다.

TokenReview 도입 시 추가할 검증:

- token 없는 fake collector client는 `Unauthenticated`로 거부된다.
- `nefi-agent`가 아닌 ServiceAccount token은 거부된다.
- audience가 다른 token은 거부된다.
- 정상 `nefi-agent` token은 stream을 열 수 있다.
- TokenReview API 실패 시 fail closed로 동작한다.
- 거부된 stream은 store에 event를 남기지 않는다.

mTLS 도입 시 추가할 검증:

- client 인증서 없는 fake collector client는 handshake에서 거부된다.
- trust bundle이 맞지 않는 client 인증서는 거부된다.
- 정상 agent 인증서는 stream을 열 수 있다.
- 인증서 rotation 중 agent 재연결이 bounded retry 안에서 회복된다.

## 현재 보류 항목

MVP에서는 TokenReview와 mTLS를 구현하지 않는다. 이유는 다음과 같다.

- 현재 기본 배포는 collector를 외부 노출하지 않고 Service split으로 write 경로를 분리한다.
- agent가 `hostNetwork`와 privileged 권한을 가지므로 identity 설계는 RBAC, Secret, CNI 정책과 함께 검토해야 한다.
- TokenReview 또는 mTLS는 공개 동작, RBAC, 배포 문서, negative test를 함께 바꾸는 별도 설계 변경이다.

따라서 collector write 경로를 더 넓게 노출해야 하는 요구가 생기면, 먼저 이 문서를 기준으로 TokenReview 또는 mTLS 설계를 선택하고 별도 작업으로 진행한다.
