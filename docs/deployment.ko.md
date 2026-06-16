# 배포 절차

이 문서는 MVP 기준 배포 경로를 고정한다. 기본 설치 경로는 Kustomize overlay이며, canary 1대 노드에서 검증한 뒤 prod overlay로 전체 schedulable Linux worker node에 확장한다.

## 원칙

- system/CNI namespace와 핵심 프로세스 제외 정책을 유지한다.
- gRPC uprobe는 opt-in workload에만 붙인다.
- live diff를 먼저 보고, 의도한 image tag와 node selector 변화인지 확인한 뒤 apply한다.
- canary 검증에서 event drop, BPF ringbuf reserve failure, gRPC attach failure/retry, system/CNI restart 증가가 있으면 prod로 확장하지 않는다.
- API/UI/WebSocket을 port-forward 밖으로 노출하기 전에는 [security-privacy.ko.md](security-privacy.ko.md)의 접근 경로와 민감정보 노출 기준을 확인한다.
- agent write 경로는 `nefi-collector` Service `9090`으로 분리한다. ingress나 port-forward 대상은 기본적으로 HTTP/API/UI용 `nefi-server` Service `8080`만 사용한다.

## 1. 사전 확인

```bash
kubectl config current-context
kubectl get nodes -o wide
kubectl get nodes -L nefi-agent,kubernetes.io/os
make deploy-verify
```

확인 기준:

- `make deploy-verify`가 base, canary, prod render와 client dry-run을 모두 통과한다.
- `make deploy-verify`가 system/CNI namespace 제외, 핵심 프로세스 deny, gRPC uprobe opt-in 정책도 통과한다.
- `make deploy-verify`가 `nefi-server` Service는 `8080`만, `nefi-collector` Service는 `9090`만 노출하는지 확인한다.
- canary 대상은 Linux worker node 1대로 시작한다.
- overlay image tag가 배포하려는 release tag와 일치한다.

## 2. Canary 배포

```bash
make agent-enable-node NODE=<canary-node>
make deploy-diff-canary
make deploy-canary
kubectl -n nefi rollout status deployment/nefi-server --timeout=180s
kubectl -n nefi rollout status daemonset/nefi-agent --timeout=180s
kubectl -n nefi get pod -l app=nefi-agent -o wide
```

`make deploy-diff-canary` 출력에서 기대하는 차이는 다음 범위여야 한다.

- `nefi-agent` DaemonSet에 `nodeSelector: nefi-agent: enabled`가 적용된다.
- server/agent image가 배포하려는 tag로 변경된다.
- 그 외 securityContext, hostPID, hostNetwork, namespace exclude, gRPC allowlist 정책이 의도 없이 바뀌지 않는다.
- `nefi-collector` Service가 `ClusterIP`로 유지되고, agent `--server-addr`가 `nefi-collector.nefi.svc.cluster.local:9090`를 가리킨다.

검증된 새 image만 교체할 때는 `make server-deploy-image`와 `make agent-deploy-image`를
사용할 수 있다. 이 target들은 현재 canary 범위를 유지하고 image만 rollout하므로,
canary/prod 범위 변경이 필요하면 반드시 `make deploy-diff-*`와 `make deploy-*`를
사용한다.

## 3. Canary 검증

```bash
make demo-test
make demo-overhead
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
```

빠른 로컬 검증에서는 soak 시간을 줄일 수 있다.

```bash
NEFI_SOAK_DURATION_SECONDS=60 make demo-soak
```

prod 확장 조건:

- `make demo-test`가 HTTP semantic edge, gRPC semantic edge, TCP-only edge, Service backend edge, node/external endpoint edge를 모두 통과한다.
- `make demo-overhead`에서 agent 연결 수가 기대값과 일치하고 drop/reserve-failure delta가 0이다.
- `make demo-soak`가 soak 전후 topology smoke, overhead delta, restart delta를 모두 통과한다.
- `grpc_uprobe_failed == 0`, `grpc_uprobe_retry_pending == 0`이다.
- canary 동안 `nefi`, `nefi-demo`, `kube-system`, `calico-system`, `tigera-operator` container restart count가 증가하지 않는다.
- topology UI 또는 `/api/v1/topology`에서 application namespace edge가 보이고 system/CNI endpoint가 섞이지 않는다.

## 4. Prod 확장

```bash
make deploy-diff-prod
make deploy-prod
kubectl -n nefi rollout status deployment/nefi-server --timeout=180s
kubectl -n nefi rollout status daemonset/nefi-agent --timeout=180s
kubectl -n nefi get pod -l app=nefi-agent -o wide
```

`make deploy-diff-prod` 출력에서 기대하는 차이는 다음 범위여야 한다.

- canary용 `nodeSelector: nefi-agent: enabled`가 제거된다.
- server/agent image가 검증된 tag로 유지된다.
- system/CNI 제외와 gRPC opt-in 정책이 유지된다.

prod 확장 이후 image만 교체하는 경우에도 `make agent-deploy-image`는 prod의
nodeSelector 제거 상태를 보존해야 한다. agent가 다시 1개 노드로 줄어들면
`kubectl -n nefi get daemonset nefi-agent -o wide`로 nodeSelector를 확인하고,
`make deploy-prod`로 prod 범위를 복구한다.

prod 적용 후 다시 실행한다.

```bash
make demo-test
make demo-overhead
```

운영 승격 직후에는 가능하면 30분 soak를 한 번 더 수행한다.

```bash
NEFI_SOAK_DURATION_SECONDS=1800 make demo-soak
```

## 5. 중단 기준

아래 조건 중 하나라도 발생하면 prod 확장을 중단한다.

- Calico, CoreDNS, kube-system component restart count가 증가한다.
- `grpc_uprobe_failed` 또는 `grpc_uprobe_retry_pending`이 지속된다.
- `bpf_main_ringbuf_reserve_failed`, `bpf_grpc_ringbuf_reserve_failed`, sender/server drop delta가 증가한다.
- topology에 system/CNI namespace endpoint가 표시된다.
- node/external endpoint가 workload로 잘못 분류된다.
- canary agent CPU/memory가 node별 기준치를 초과한다.

canary 중단 시에는 prod apply를 하지 않고 canary label을 제거한다.

```bash
make agent-disable-node NODE=<canary-node>
kubectl -n nefi rollout status daemonset/nefi-agent --timeout=180s
```

정식 rollback 절차는 [rollback.ko.md](rollback.ko.md), image tag 고정 규칙은 [release-versioning.ko.md](release-versioning.ko.md)를 따른다.
