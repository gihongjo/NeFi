# Rollback 절차

이 문서는 MVP 기준 rollback 절차를 고정한다. 운영 rollback은 두 가지 경로를 가진다.

- 긴급 rollback: Kubernetes rollout history의 직전 revision으로 되돌린다.
- 재현 가능한 rollback: 이전 app version Git tag의 release manifest를 다시 적용한다.

## 원칙

- canary에서 실패하면 prod로 확장하지 않는다.
- prod 장애가 발생하면 먼저 영향 범위를 줄이고, 이후 release manifest 기준으로 상태를 맞춘다.
- `latest` tag로 rollback하지 않는다.
- rollback 후에도 `make demo-test`, `make demo-overhead`를 다시 실행한다.

## 1. Canary 단계 중단

canary 검증 중 문제가 있으면 prod apply를 하지 않는다.

```bash
make agent-disable-node NODE=<canary-node>
kubectl -n nefi rollout status daemonset/nefi-agent --timeout=180s
kubectl -n nefi get pod -l app=nefi-agent -o wide
```

확인 기준:

- canary node에서 `nefi-agent` Pod가 제거되거나 더 이상 새로 뜨지 않는다.
- system/CNI namespace restart count가 증가하지 않는다.
- 문제가 gRPC opt-in workload에 한정되어 있으면 해당 workload annotation/label을 제거하고 agent 재스캔 후 확인한다.

## 2. 긴급 Rollout Undo

prod 적용 직후 즉시 되돌려야 하면 Kubernetes revision을 사용한다.

먼저 history와 dry-run을 확인한다.

```bash
make deploy-history
kubectl -n nefi rollout undo --dry-run=server deployment/nefi-server
kubectl -n nefi rollout undo --dry-run=server daemonset/nefi-agent
```

server만 문제가 있으면 server만 되돌린다.

```bash
make rollback-server
```

agent가 system/CNI 영향, 높은 CPU, BPF drop/reserve failure를 만들면 agent를 되돌린다.

```bash
make rollback-agent
```

둘 다 되돌려야 하면 다음 target을 사용한다.

```bash
make rollback
```

주의:

- `rollout undo`는 cluster revision history에 의존한다.
- revision history가 없거나 image pin 기준을 명확히 남겨야 하는 운영 rollback은 다음 절의 release manifest rollback을 사용한다.

## 3. Release Manifest Rollback

재현 가능한 rollback은 이전 app version Git tag를 기준으로 수행한다.

```bash
git fetch --tags
git checkout <previous-app-version>
make deploy-verify
make deploy-diff-prod
make deploy-prod
kubectl -n nefi rollout status deployment/nefi-server --timeout=180s
kubectl -n nefi rollout status daemonset/nefi-agent --timeout=180s
```

`make deploy-diff-prod`에서 기대하는 차이:

- server/agent image가 이전 release manifest의 tag로 돌아간다.
- system/CNI namespace exclude, deny process, gRPC opt-in 정책이 유지된다.
- 의도하지 않은 RBAC, hostPID, hostNetwork, privileged 설정 변경이 없다.

작업 중인 브랜치를 보존해야 하면 별도 worktree 또는 fresh checkout에서 이전 app version을 확인한다.

```bash
git worktree add /tmp/nefi-rollback <previous-app-version>
cd /tmp/nefi-rollback
make deploy-verify
make deploy-diff-prod
make deploy-prod
```

## 4. Rollback 후 검증

```bash
kubectl -n nefi get pod -o wide
kubectl -n nefi get deployment/nefi-server \
  -o jsonpath='{.spec.template.spec.containers[?(@.name=="nefi-server")].image}{"\n"}'
kubectl -n nefi get daemonset/nefi-agent \
  -o jsonpath='{.spec.template.spec.containers[?(@.name=="nefi-agent")].image}{"\n"}'

make demo-test
make demo-overhead
```

가능하면 rollback 후 30분 soak도 수행한다.

```bash
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
```

성공 기준:

- server/agent image가 rollback 대상 app version의 release manifest와 일치한다.
- topology API와 UI에서 application namespace edge가 다시 보인다.
- system/CNI endpoint가 topology에 섞이지 않는다.
- `grpc_uprobe_failed == 0`, `grpc_uprobe_retry_pending == 0`이다.
- drop/reserve-failure delta가 증가하지 않는다.
- `nefi`, `nefi-demo`, `kube-system`, `calico-system`, `tigera-operator` restart count가 증가하지 않는다.

## 5. Rollback 후 기록

rollback이 끝나면 다음 정보를 기록한다.

- rollback한 app version Git tag
- rollback 전 server/agent image
- rollback 후 server/agent image
- rollback 이유
- `make demo-test`, `make demo-overhead`, 필요 시 `make demo-soak` 결과
