# MVP Release Readiness

이 문서는 MVP release cut 직전의 검증 결과와 남은 blocker를 기록한다.

## 문서화된 검증 Checkpoint

- branch: `fix/observability-hardening`
- 마지막으로 문서에 고정한 full local preflight: 2026-06-12T02:00:43Z, commit `9d1adb12f020e9144de27919cbb0e132182dc6f3`
- 문서화된 local preflight images: `nefi-agent:release-preflight-9d1adb1`, `nefi-server:release-preflight-9d1adb1`
- 문서화된 release candidate images: `ghcr.io/gihongjo/nefi-agent:mvp-20260612020043-9d1adb1`, `ghcr.io/gihongjo/nefi-server:mvp-20260612020043-9d1adb1`
- 이 섹션은 과거 검증 checkpoint다. release cut 직전 최종 기준은 항상 clean worktree에서 다시 실행한 `make release-preflight RELEASE_VERSION=...` 출력의 source commit과 image tag로 고정한다.

## 완료된 Milestone 점검

- Milestone 0: 최신 코드 배포 검증 완료
- Milestone 1: demo/golden topology 테스트 완료
- Milestone 2: 오버헤드/안전장치 정량화 완료
- Milestone 3: UI MVP 완성도 완료
- Milestone 4: 배포 패키징 완료
- Milestone 5: 운영 문서와 troubleshooting 완료

## 사전 검증 결과

통과:

- `go test ./...`
- `npm --prefix ui run build`
- `scripts/ci/verify-deploy.sh`
- `scripts/ci/test-arm64-compile.sh`
- `scripts/ci/test-linux-agent.sh`
- `scripts/ci/verify-generated-ebpf.sh`
- `npm --prefix ui run test:topology`
- `npm --prefix ui audit --audit-level=moderate`
- `make ci-ui-audit`
- `make ci-release-scripts`
- `make release-preflight RELEASE_VERSION=v0.1.0-mvp.1 RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1`
- `make release-status RELEASE_VERSION=v0.1.0-mvp.1`
- `make release-pin AGENT_IMAGE=... SERVER_IMAGE=...`
- `scripts/ci/build-images.sh`
- `make demo-test`
- `make demo-overhead`
- `NEFI_SOAK_DURATION_SECONDS=60 make demo-soak`

참고:

- gRPC header scan loop는 Linux 5.8+ bounded loop verifier 전제에 맞춰 unroll 강제를 제거했고, `scripts/ci/verify-generated-ebpf.sh`에서 generated artifact diff 검증이 통과한다.
- `cytoscape-dagre` 업데이트로 `dagre/graphlib/lodash` tree가 제거됐고, UI dependency audit은 0건이다.
- `release-pin`은 현재 manifest pin으로 idempotent 실행이 통과했고, `:latest` tag 입력은 의도대로 거부했다.
- `make release-preflight RELEASE_VERSION=v0.1.0-mvp.1 RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1`는 문서화된 checkpoint에서 clean worktree, release version 형식, local/remote tag 충돌, image tag 산출, Go/UI/audit/deploy render, Linux/arm64, generated eBPF diff, local agent/server image build를 모두 통과했다.
- 현재 `release-preflight`의 기본 `RUN_CHECKS=1` 경로에는 release helper tests도 포함된다.
- 현재 release helper는 빠른 로컬 preflight에서는 원격 tag 확인을 기본 비활성화하고, tag 직전 `release-gate`에서는 원격 tag 충돌 확인을 기본 활성화한다. 기본 조회 timeout은 15초다.
- 현재 `release-status`/`release-gate`는 server/agent image tag의 source sha 일치, image source commit이 release manifest commit의 ancestor인지, image source 이후 변경이 release manifest 또는 release 문서에 한정되는지도 확인한다.
- 현재 `agent-image`/`server-image`는 image tag source sha와 현재 checkout commit이 다르면 build/push를 거부한다.
- `.dockerignore` 추가 후 Docker build context가 크게 줄었고, 문서화된 checkpoint에서는 agent context 약 1.45MB, server context 약 11.85kB로 agent/server 이미지 모두 성공했다.
- Docker image build는 Go build cache mount를 사용하고, Go module cache는 `agent-build-base`/server build layer에 남긴다. 문서화된 checkpoint에서 agent/server image build는 대부분 cache hit로 통과했다.
- Linux container package test와 generated eBPF 재생성은 host temp/cache mount를 사용해 Docker overlay `/tmp` 공간 부족을 회피한다. Linux package test는 module download 없이 통과했다. 문서화된 checkpoint 직후 Docker BuildKit cache는 약 2.7GB다.
- 60초 soak는 restart delta 0, drop/reserve failure delta 0, gRPC failed/retry 0으로 통과했다.
- 정식 release 전에는 release image를 배포한 상태에서 30분 soak를 다시 수행한다.

## Live Cluster 상태

현재 live cluster image:

```text
nefi-server: ghcr.io/gihongjo/nefi-server:external-edge-20260611235528-8388e75
nefi-agent:  ghcr.io/gihongjo/nefi-agent:grpc-attach-telemetry-20260611220500-0d90bfe
```

현재 manifest pin:

```text
nefi-server: ghcr.io/gihongjo/nefi-server:topology-summary-20260611231800-309efee
nefi-agent:  ghcr.io/gihongjo/nefi-agent:grpc-attach-telemetry-20260611220500-0d90bfe
```

차이:

- server live image가 manifest pin보다 최신이다.
- release cut 전에는 현재 commit 기준 server/agent release image를 build/push하고 manifest pin을 그 image tag로 갱신해야 한다.
- 2026-06-12T02:07:19Z 기준 `make release-status RELEASE_VERSION=v0.1.0-mvp.1 AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:mvp-20260612020043-9d1adb1 SERVER_IMAGE=ghcr.io/gihongjo/nefi-server:mvp-20260612020043-9d1adb1`는 clean worktree에서 image source lineage를 통과했고, manifest/live image가 아직 release candidate와 다르다는 blocker만 표시했다.
- 2026-06-11T23:59:27Z 기준 `make release-gate RELEASE_VERSION=v0.1.0-mvp.1 ...`는 registry image 존재, manifest 재현성, rollout status까지 통과한 뒤 `live server image mismatch`에서 의도대로 실패했다.

## 남은 Release 작업

외부 상태를 바꾸는 작업이므로 사용자 확인 후 수행한다.

1. release tag 이름을 확정한다. 예: `v0.1.0-mvp.1`
2. `make release-preflight RELEASE_VERSION=...`를 수행해 release image tag와 로컬 검증 상태를 확인한다.
3. image tag source sha와 같은 checkout에서 server/agent image를 build/push한다.
4. `make release-image-check AGENT_IMAGE=... SERVER_IMAGE=...`로 push된 release image tag가 registry에서 조회되는지 확인한다.
5. `make release-pin AGENT_IMAGE=... SERVER_IMAGE=...`로 `deploy/base`, `deploy/overlays/canary`, `deploy/overlays/prod`, flat YAML image pin을 release image tag로 갱신한다.
6. `make deploy-verify`를 다시 수행한다.
7. canary -> prod 순서로 release image를 배포한다.
8. `make demo-test`, `make demo-overhead`, `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak`를 수행한다.
9. `make release-evidence RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...` 결과에 release image, live image, smoke/soak 결과를 기록한다.
10. `make release-status RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`로 manifest/live image alignment와 image source lineage를 빠르게 재확인한다.
11. `make release-gate RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`로 registry/manifest/live image/source lineage/tag gate를 통과시킨다.
12. Git tag를 생성한다.
