# MVP Release Readiness

이 문서는 MVP release cut 직전의 검증 결과와 남은 blocker를 기록한다.

## 검증 Checkpoint 기준

- branch: `fix/observability-hardening`
- 이 문서는 움직이는 release candidate image tag를 Git에 고정하지 않는다.
- release cut 직전 최종 기준은 clean worktree에서 실행한 `make release-preflight RELEASE_VERSION=... RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1` 출력의 source commit과 image tag다.
- release image build/push는 image tag source sha와 같은 checkout에서 수행한다. release manifest/docs commit 위에서 기존 source sha tag를 다시 build/push하지 않는다.
- release manifest/docs commit을 추가한 뒤에는 `AGENT_IMAGE`/`SERVER_IMAGE`를 명시해 `release-status`/`release-gate`에서 source lineage를 확인한다.

## 완료된 Milestone 점검

- Milestone 0: 최신 코드 배포 검증 완료
- Milestone 1: demo/golden topology 테스트 완료
- Milestone 2: 오버헤드/안전장치 정량화 완료
- Milestone 3: UI MVP 완성도 완료
- Milestone 4: 배포 패키징 완료
- Milestone 5: 운영 문서와 troubleshooting 완료

## 사전 검증 결과

통과:

- `support/scripts/ci/test-go.sh`
- `npm --prefix source/ui run build`
- `support/scripts/ci/verify-deploy.sh`
- `support/scripts/ci/test-linux-compile.sh`
- `support/scripts/ci/test-linux-agent.sh`
- `support/scripts/ci/verify-generated-ebpf.sh`
- `npm --prefix source/ui run test:topology`
- `npm --prefix source/ui audit --audit-level=moderate`
- `make ci-ui-topology`
- `make ci-ui-audit`
- `make ci-deploy-policy`
- `make ci-release-scripts`
- `make ci-k8s-check-scripts`
- `make ci-roadmap`
- `make ci-security-privacy`
- `make ci-protocol-gate-check`
- `make release-preflight RELEASE_VERSION=v0.1.0-mvp.1 RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1`
- `make release-status RELEASE_VERSION=v0.1.0-mvp.1`
- `make release-pin AGENT_IMAGE=... SERVER_IMAGE=...`
- `support/scripts/ci/build-images.sh`
- `make demo-test`
- `make demo-overhead`
- `NEFI_SOAK_DURATION_SECONDS=60 make demo-soak`

참고:

- gRPC header scan loop는 Linux 5.8+ bounded loop verifier 전제에 맞춰 unroll 강제를 제거했고, `support/scripts/ci/verify-generated-ebpf.sh`에서 generated artifact diff 검증이 통과한다.
- `cytoscape-dagre` 업데이트로 `dagre/graphlib/lodash` tree가 제거됐고, UI dependency audit은 0건이다.
- `release-pin`은 현재 manifest pin으로 idempotent 실행이 통과했고, `:latest` tag 입력은 의도대로 거부했다.
- `make release-preflight RELEASE_VERSION=v0.1.0-mvp.1 RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1`는 clean worktree, release version 형식, local/remote tag 충돌, image tag 산출, Go/UI/audit/deploy render와 deploy policy regression, Kubernetes check script validation, Linux amd64/arm64 compile-only, Docker Linux agent test, generated eBPF diff, local agent/server image build를 모두 검증한다.
- 현재 `release-preflight`의 기본 `RUN_CHECKS=1` 경로에는 release helper tests와 Kubernetes smoke/overhead/soak script validation도 포함된다.
- 현재 release helper는 빠른 로컬 preflight에서는 원격 tag 확인을 기본 비활성화하고, tag 직전 `release-gate`에서는 원격 tag 충돌 확인을 기본 활성화한다. 기본 조회 timeout은 15초다.
- 현재 `release-status`/`release-gate`는 server/agent image tag의 source sha 일치, image source commit이 release manifest commit의 ancestor인지, image source 이후 변경이 release manifest 또는 release 문서에 한정되는지도 확인한다.
- 현재 `release-status`는 `source_lineage_ready`, `manifest_alignment_ready`, `live_alignment_ready`를 분리해 표시한다. release image 후보가 현재 commit 기준으로 안전해도 manifest pin과 live cluster가 아직 전환되지 않았으면 뒤의 두 값은 `no`가 되는 것이 정상이다.
- 현재 `release-evidence`는 `release-status`와 같은 blocker helper를 사용해 `Release Blockers` 섹션을 출력한다. 또한 image build/push, manifest pin, canary 검증, prod 검증, release gate 순서의 체크리스트를 출력한다. evidence만 보더라도 source lineage, manifest alignment, live alignment 중 무엇이 남았는지와 어느 검증 단계가 완료됐는지 확인할 수 있어야 한다.
- 현재 `agent-image`/`server-image`는 image tag source sha와 현재 checkout commit이 다르면 build/push를 거부한다.
- 현재 `support/deploy/demo-workloads.yaml`의 demo workload image는 모두 digest pin이어야 하며, `support/scripts/ci/verify-deploy.sh`는 tag-only demo image를 거부한다. `release-evidence`는 `Demo Manifest Images`와 `Demo Manifest Unpinned Images` 섹션으로 이 상태를 증거화한다.
- `.dockerignore` 추가 후 Docker build context가 크게 줄었다. 최근 full local image build 기준 agent context는 약 1.45MB, server context는 약 11.85kB다.
- Docker image build는 Go build cache mount를 사용하고, Go module cache는 `agent-build-base`/server build layer에 남긴다.
- Linux container package test와 generated eBPF 재생성은 host temp/cache mount를 사용해 Docker overlay `/tmp` 공간 부족을 회피한다.
- 로컬 디스크 여유가 낮으면 Go package build 병렬도를 줄여 `GO_TEST_PARALLELISM=1 support/scripts/ci/test-go.sh`, `GO_TEST_PARALLELISM=1 make ci-security-privacy`, `GO_TEST_PARALLELISM=1 support/scripts/ci/test-linux-compile.sh` 순서로 실행한다. 무거운 검증을 동시에 실행하지 않는다.
- 로컬 Docker build 검증 후에는 필요 시 `docker builder prune -af`, `docker volume prune -f`, `docker image prune -f`로 build cache, unused volume, dangling image를 정리한다. tag가 붙은 release/demo image는 `docker image prune -f`로는 지워지지 않는다.
- 현재 soak 기준은 topology smoke, restart delta 0, drop/reserve failure delta 0, gRPC failed/retry 0을 포함한다.
- 정식 release 전에는 release image를 배포한 상태에서 30분 soak를 다시 수행한다.

## Live Cluster 상태

현재 live cluster image (2026-07-01 KST `kubectl -n nefi get support/deploy/ds`
확인 기준):

```text
nefi-server: ghcr.io/gihongjo/nefi-server:protocol-20260618-653a21046933
nefi-agent:  ghcr.io/gihongjo/nefi-agent:protocol-20260630-3fc2344
```

현재 manifest pin:

```text
nefi-server: ghcr.io/gihongjo/nefi-server:mvp-20260612124348-80c74da
nefi-agent:  ghcr.io/gihongjo/nefi-agent:mvp-20260612124348-80c74da
```

차이:

- live server/agent image는 protocol 확장 canary 검증에 쓰인 image이며 manifest pin보다 최신이다.
- live server와 live agent의 source sha가 서로 다르므로 이 조합 자체는 release 후보 쌍이 아니다.
- release cut 전에는 같은 checkout 기준 server/agent release image를 build/push하고 manifest pin을 그 image tag로 갱신해야 한다.
- 현재 live image를 expected image로 넣은 `make release-status RELEASE_VERSION=v0.1.0-mvp.1 ...`는 `live_alignment_ready: yes`를 보고하지만 `source_lineage_ready: no`, `manifest_alignment_ready: no`, `local_release_status_ready: no`를 보고한다.
- 이 상태의 주요 blocker는 agent/server image source sha 불일치, expected image source commit 미확인, prod manifest image 불일치다.

## 남은 Release 작업

외부 상태를 바꾸는 작업이므로 사용자 확인 후 수행한다.

1. release tag 이름을 확정한다. 예: `v0.1.0-mvp.1`
2. `make release-preflight RELEASE_VERSION=... RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1`를 수행해 release image tag와 로컬 검증 상태를 확인한다.
3. image tag source sha와 같은 checkout에서 server/agent image를 build/push한다.
4. `make release-image-check AGENT_IMAGE=... SERVER_IMAGE=...`로 push된 release image tag가 registry에서 조회되는지 확인한다.
5. `make release-pin AGENT_IMAGE=... SERVER_IMAGE=...`로 `support/deploy/base`, `support/deploy/overlays/canary`, `support/deploy/overlays/prod`, flat YAML image pin을 release image tag로 갱신한다.
6. `make deploy-verify`를 다시 수행한다.
7. `make release-commit-manifests AGENT_IMAGE=... SERVER_IMAGE=... RELEASE_VERSION=<release-version>`로 release manifest commit을 남긴다. 이 타깃은 `release-pin`이 관리하는 manifest pin 파일만 staging하고, 기대 image pin과 다르거나 그 외 dirty 파일이 있으면 실패한다.
8. canary -> prod 순서로 release image를 배포한다.
9. canary 배포 직후 `make demo-test`, `make demo-overhead`, `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak`를 수행한다.
10. prod 배포 직후 `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak`를 다시 수행한다.
11. `make release-evidence RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...` 결과에 release image, blocker 목록, live image, demo manifest digest pin 상태, canary/prod smoke/soak 결과를 기록한다.
12. `make release-status RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`로 manifest/live image alignment와 image source lineage를 빠르게 재확인한다.
13. `make release-gate RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`로 registry/manifest/live image/source lineage/tag gate를 통과시킨다.
14. Git tag를 생성한다.
