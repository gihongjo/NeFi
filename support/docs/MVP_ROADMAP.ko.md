# nefi MVP 로드맵

이 문서는 nefi를 MVP까지 끌고 가기 위한 작업 순서와 완료 기준을 고정한다.

## MVP 정의

MVP는 다음 상태를 의미한다.

> Kubernetes 클러스터에 배포하면 모든 application namespace의 workload, service, node, external endpoint 간 네트워크 관계를 안전한 오버헤드 안에서 실시간 topology로 보여주고, HTTP/gRPC edge는 가능한 범위에서 latency, status, method/path까지 확인할 수 있다.

## 현재 기준선

- 기본 관측 범위는 모든 application namespace다.
- `kube-system`, `nefi`, `calico-system`, `tigera-operator` 등 system/CNI namespace와 `calico*`, `kubelet`, `containerd*` 등 핵심 프로세스는 기본 제외된다.
- TCP connection hint로 request parsing 이전의 연결 edge를 표시한다.
- HTTP/gRPC semantic metric edge와 TCP-only edge, service backend edge를 `/topology` 응답과 UI에서 구분한다.
- gRPC uprobe는 전역 attach가 아니라 opt-in workload에만 붙는다.
- agent telemetry에서 event drop, BPF ringbuf reserve failure, gRPC attach 상태를 확인할 수 있다.
- Kustomize `base`, `overlays/canary`, `overlays/prod`와 `support/scripts/ci/verify-deploy.sh`가 있다.
- Helm chart는 MVP 범위에서 도입하지 않고, Kustomize overlay를 단일 설치 경로로 유지한다.

## 진행 원칙

- 한 번에 한 milestone 또는 그 안의 작은 checklist 단위로 개발한다.
- 각 작업은 계획, 개발, 검토, 테스트, 커밋 순서로 닫는다.
- system/CNI namespace에 uprobe를 붙이는 변경은 MVP 범위에서 금지한다.
- gRPC semantic 수집은 opt-in allowlist를 유지한다.
- API 기존 필드는 깨지지 않게 optional 필드 확장으로 진행한다.
- 성능 보호가 필요한 집계 필드는 cardinality cap 또는 TTL을 둔다.
- 클러스터 배포는 canary 또는 명시된 이미지 태그 검증 후 prod로 확장한다.

## Milestone 0: 최신 코드 배포 검증

목표: 현재 로컬 코드의 topology edge summary 변경을 실제 클러스터에 반영하고 화면/API를 확인한다.

상태: 완료. 단, 브라우저 화면 클릭 기반의 시각 검증은 Milestone 3에서 별도로 수행한다.

결과:

- server image: `ghcr.io/gihongjo/nefi-server:topology-summary-20260611231800-309efee`
- agent image: `ghcr.io/gihongjo/nefi-agent:grpc-attach-telemetry-20260611220500-0d90bfe`
- live `/api/v1/topology`에서 edge summary 필드 확인 완료.
- live `/topology` HTML과 최신 UI asset 응답 확인 완료.
- 30초 telemetry delta 기준 drop/reserve failure 증가 없음.

작업:

- [x] server image를 최신 커밋 기준으로 빌드/push한다.
- [x] deploy manifest의 server image pin을 새 태그로 갱신한다.
- [x] `support/scripts/ci/verify-deploy.sh`를 통과시킨다.
- [x] `kubectl apply -k support/deploy/overlays/prod` 또는 필요 시 canary 순서로 배포한다.
- [x] `/api/v1/topology`에서 `protocols`, `observation_sources`, `semantic_count`, `tcp_hint_count`, `method_count`, `has_semantic_metrics`가 보이는지 확인한다.
- [x] Topology UI bundle과 live asset이 최신 badge 코드를 포함하는지 확인한다.

완료 기준:

- server rollout 성공.
- agent 2대 이상 연결 유지.
- `events_dropped`, BPF ringbuf reserve failure 증가 없음.
- gRPC demo edge가 `protocols=["grpc"]`, `method_count > 0`로 표시됨.

검증:

```bash
go test ./source/...
npm --prefix source/ui run build
support/scripts/ci/verify-deploy.sh
support/scripts/ci/test-arm64-compile.sh
kubectl -n nefi rollout status deployment/nefi-server --timeout=180s
kubectl -n nefi get pods -o wide
```

## Milestone 1: Demo/Golden Topology 테스트

목표: MVP 핵심 edge 유형이 회귀 없이 유지되도록 재현 가능한 demo와 golden 검증을 만든다.

상태: 완료

완료된 범위:

- `make demo-test`가 HTTP semantic edge, gRPC semantic edge, workload -> service edge, service -> backend inferred edge, Redis TCP-only hint를 검증한다.
- smoke test가 `/topology`의 `protocols`, `observation_sources`, `semantic_count`, `tcp_hint_count`, `method_count`, `has_semantic_metrics`를 확인한다.
- smoke test가 `/topology/edge/latency`의 gRPC method/path/status detail을 확인한다.
- `external-trafficgen`이 낮은 대역폭의 장기 HTTP 다운로드를 유지해 workload -> external IP edge를 재현한다.
- `node-trafficgen`이 `catalog-nodeport`를 node IP로 호출해 workload -> node edge를 재현한다.
- `namespace=nefi-demo` topology 응답이 demo namespace workload/service와 node/external endpoint만 포함하는지 확인한다.

남은 범위:

- 없음.

필수 edge 유형:

- [x] workload -> workload HTTP semantic edge
- [x] workload -> workload gRPC semantic edge
- [x] workload -> service edge
- [x] service -> backend workload inferred edge
- [x] workload -> node edge
- [x] workload -> external IP edge
- [x] TCP-only connection hint edge

작업:

- [x] `nefi-demo` 배포 스크립트를 정리한다.
- [x] demo traffic generator가 HTTP/gRPC/TCP-only 흐름을 안정적으로 만든다.
- [x] `/api/v1/topology` 응답을 검사하는 smoke/golden test를 추가한다.
- [x] `/api/v1/topology/edge/latency`에서 gRPC method/path/status가 나오는지 검증한다.
- [x] namespace filter가 demo namespace에서 기대 edge만 보여주는지 확인한다.

완료 기준:

- fresh cluster 또는 기존 cluster에서 demo 재생성이 가능하다.
- golden test가 edge type, observed source, protocol, count 필드를 확인한다.
- server 재시작 후에도 TCP hint 기반 topology가 빠르게 복구된다.

발견한 개선 후보:

- `WorkloadName`은 현재 pod 이름 기반 heuristic이다. 8자리 ReplicaSet hash와 일반 이름 오탐은 보정했지만, MVP 이후 ownerReference 기반 workload 식별로 바꾸는 것이 더 정확하다.

검증:

```bash
make demo-up
make demo-test
curl -s http://127.0.0.1:18081/api/v1/topology | jq .
curl -s 'http://127.0.0.1:18081/api/v1/topology/edge/latency?src=<src>&dst=<dst>&window=300' | jq .
```

## Milestone 2: 오버헤드/안전장치 정량화

목표: nefi가 Kubernetes 클러스터에 주는 비용과 실패 상태를 수치로 판단할 수 있게 만든다.

작업:

- [x] agent/server resource requests/limits를 정한다.
- [x] payload capture 기본값을 재검토한다.
- [x] event rate, sent rate, drop delta, BPF reserve failure delta를 확인하는 smoke script를 만든다.
- [x] gRPC uprobe attach count, failed count, retry pending count의 정상 범위를 문서화한다.
- [x] scanner interval, max method key, conn hint TTL 같은 cardinality/주기 설정을 문서화한다.
- [x] 최소 30분 soak test 절차를 작성한다.

결정 및 완료 상태:

- HTTP/HTTP2/gRPC enrichment를 agent-side metadata 생성으로 이전했다.
- `--send-payload` CLI와 server-side payload fallback parser를 제거했다.
- protobuf의 legacy `Payload` 필드는 wire compatibility를 위해 유지하지만 sender는 설정하지 않고 collector가 즉시 폐기한다.
- gRPC attach, scanner 주기, cardinality/TTL 기준은 [support/docs/operational-safety.ko.md](operational-safety.ko.md)를 기준으로 검증한다.
- 30분 soak test는 `make demo-soak`를 기준으로 수행한다.

완료 기준:

- MVP demo traffic에서 agent CPU/memory가 안정적으로 유지된다.
- 30분 동안 drop/reserve failure delta가 0 또는 허용 기준 이내다.
- system/CNI Pod의 restart 증가가 없다.
- gRPC uprobe failure가 0이며, opt-in 대상 외 attach가 없다.

검증:

```bash
kubectl -n nefi top pods
kubectl get pods -A | rg 'calico|tigera|nefi'
curl -s http://127.0.0.1:18081/api/v1/agents | jq .
make demo-overhead
make demo-soak
```

## Milestone 3: UI MVP 완성도

목표: 사용자가 topology를 보고 edge 의미를 혼동하지 않게 만든다.

작업:

- [x] edge badge 색상과 라벨을 HTTP/gRPC/TCP/service backend 기준으로 정리한다.
- [x] node, service, workload, loopback, external IP endpoint의 시각 구분을 점검한다.
- [x] edge detail panel에서 source, protocol, semantic count, TCP hint count, method count를 명확히 보여준다.
- [x] namespace filter, connected-only filter, edge type filter의 조합을 검증한다.
- [x] empty/loading/error 상태를 정리한다.
- [x] 작은 화면에서 panel과 controls가 겹치지 않는지 확인한다.

완료 기준:

- topology 화면만 보고 TCP-only edge와 HTTP/gRPC semantic edge를 구분할 수 있다.
- service backend inferred edge가 실제 traffic metric처럼 오해되지 않는다.
- UI production build가 warning 없이 통과한다.

검증:

```bash
npm --prefix source/ui run build
npm --prefix source/ui run test:topology
```

## Milestone 4: 배포 패키징

목표: 사용자가 MVP를 예측 가능한 방식으로 설치, 검증, 확장, 롤백할 수 있게 한다.

작업:

- [x] Kustomize overlay를 MVP 기본 설치 경로로 확정한다.
- [x] Helm chart 도입 여부를 결정한다. MVP에서는 보류하고 Kustomize 단일 배포 경로를 유지한다.
- [x] canary -> prod 전환 절차를 README와 roadmap에 맞춘다.
- [x] image tag, app version, git commit 매핑 규칙을 정한다.
- [x] rollback 절차를 작성한다.
- [x] resource limit, namespace exclude, gRPC allowlist를 설정값으로 노출한다.

결정:

- MVP에서는 Helm chart를 만들지 않는다.
- 배포/검증/rollback 절차는 Kustomize overlay 기준으로 고정한다.
- Helm은 post-MVP에서 `values.yaml` 기반 설정 요구, chart repository 배포, multi-environment release packaging이 필요해질 때 도입한다.
- canary -> prod 전환 절차는 [support/docs/deployment.ko.md](deployment.ko.md)를 기준으로 검증한다.
- image tag, app version, git commit 매핑은 [support/docs/release-versioning.ko.md](release-versioning.ko.md)를 기준으로 관리한다.
- rollback 절차는 [support/docs/rollback.ko.md](rollback.ko.md)를 기준으로 수행한다.
- resource limit, namespace exclude, gRPC allowlist 설정은 [support/docs/configuration.ko.md](configuration.ko.md)를 기준으로 관리한다.

완료 기준:

- fresh checkout에서 manifest render와 dry-run이 통과한다.
- canary node 1대에서 시작해 prod 전체 노드로 확장 가능하다.
- 배포 문서만 보고 설치/롤백이 가능하다.

검증:

```bash
support/scripts/ci/verify-deploy.sh
make deploy-diff-canary
make deploy-diff-prod
```

## Milestone 5: 운영 문서와 Troubleshooting

목표: MVP 사용자가 문제를 스스로 진단할 수 있게 한다.

작업:

- [x] 설치 전 요구 사항을 정리한다.
- [x] agent/server health checklist를 작성한다.
- [x] Calico/CNI 영향 확인 절차를 문서화한다.
- [x] gRPC uprobe가 disabled/failed일 때 의미와 조치 방법을 작성한다.
- [x] topology에 edge가 없을 때 확인 순서를 작성한다.
- [x] drop/reserve failure가 증가할 때 확인 순서를 작성한다.

완료 기준:

- 문제가 생겼을 때 `kubectl`, `/api/v1/agents`, `/api/v1/topology` 기준으로 원인 후보를 좁힐 수 있다.
- MVP demo를 실행하고 성공 여부를 판단하는 문서가 있다.

문서:

- [support/docs/troubleshooting.ko.md](troubleshooting.ko.md)

## Milestone 6: MVP Release Cut

목표: MVP로 배포 가능한 기준점을 태그로 고정한다.

작업:

- [x] 모든 milestone 완료 여부를 점검한다.
- [ ] release image를 빌드/push한다.
- [ ] release manifest image pin을 고정한다.
- [ ] `release-commit-manifests`로 release manifest commit을 남긴다.
- [ ] canary smoke/overhead/soak와 prod soak 결과를 release evidence로 기록한다.
- [ ] Git tag를 생성한다.
- [x] README의 상태를 MVP 기준으로 갱신한다.

완료 기준:

- fresh checkout 기준 테스트와 배포 검증이 통과한다.
- 실제 클러스터에서 demo topology가 재현된다.
- 주요 오버헤드 수치와 known limitation이 문서화된다.

검증:

```bash
go test ./source/...
npm --prefix source/ui run build
support/scripts/ci/verify-deploy.sh
support/scripts/ci/test-arm64-compile.sh
support/scripts/ci/test-linux-agent.sh
```

사전 점검:

- [support/docs/release-readiness.ko.md](release-readiness.ko.md)

## MVP 이후

MVP 이후 작업은 다음으로 미룬다.

- 영구 저장소
- 알림 기능
- 멀티 클러스터
- 대시보드 인증
- 장기 보존/검색 기능
- Pixie 수준의 rich protocol coverage

## 다음 작업 후보

현재 우선순위는 다음 순서다.

1. 사용자 확인 후 release tag와 server/agent image tag를 확정한다.
2. `make release-preflight RELEASE_VERSION=... RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1`로 release tag/image tag와 로컬 검증 상태를 확인한다.
3. image tag source sha와 같은 checkout에서 release image를 build/push한다.
4. `make release-image-check AGENT_IMAGE=... SERVER_IMAGE=...`로 registry image 존재를 확인한다.
5. `make release-pin AGENT_IMAGE=... SERVER_IMAGE=...`로 manifest pin을 release image로 고정한다.
6. `make deploy-verify`로 render/dry-run과 system/CNI 제외, 핵심 프로세스 deny, gRPC opt-in 정책을 다시 확인한다.
7. `make release-commit-manifests AGENT_IMAGE=... SERVER_IMAGE=... RELEASE_VERSION=...`로 release manifest commit을 남긴다.
8. canary -> prod 순서로 release image를 배포한다.
9. canary 배포 직후 `make demo-test`, `make demo-overhead`, `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak` 결과를 확인한다.
10. prod 배포 직후 `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak` 결과를 확인한다.
11. canary/prod 검증 결과를 `make release-evidence` 출력에 기록한다.
12. `make release-status RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`로 manifest/live image alignment와 image source lineage를 빠르게 재확인한다.
13. `make release-gate RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`로 tag 직전 gate를 통과시킨다.
14. 검증된 release manifest commit에 Git tag를 생성한다.
