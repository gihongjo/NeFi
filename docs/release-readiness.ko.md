# MVP Release Readiness

이 문서는 MVP release cut 직전의 검증 결과와 남은 blocker를 기록한다.

## 기준

- 검증 시각: 2026-06-11T16:08:17Z
- branch: `fix/observability-hardening`
- 검증 commit: `a54564a8c5cc66dcd0144086c61fdb38140ac013`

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
- `make demo-test`
- `make demo-overhead`
- `NEFI_SOAK_DURATION_SECONDS=60 make demo-soak`

참고:

- `scripts/ci/verify-generated-ebpf.sh` 실행 중 `grpc_trace.c` loop unroll 관련 clang warning이 출력되지만, generated artifact diff 검증은 통과했다.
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

## 남은 Release 작업

외부 상태를 바꾸는 작업이므로 사용자 확인 후 수행한다.

1. release tag 이름을 확정한다. 예: `v0.1.0-mvp.1`
2. current commit 기준 server/agent image를 build/push한다.
3. `deploy/base`, `deploy/overlays/canary`, `deploy/overlays/prod`, flat YAML image pin을 release image tag로 갱신한다.
4. `make deploy-verify`를 다시 수행한다.
5. canary -> prod 순서로 release image를 배포한다.
6. `make demo-test`, `make demo-overhead`, `NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak`를 수행한다.
7. Git tag를 생성한다.
