# 배포 설정

이 문서는 MVP 기준 배포 설정 노출 방식을 설명한다. 기본 설치 경로는 Kustomize overlay이며, canary와 prod overlay별로 설정을 조정한다.

## 설정 파일

agent 설정:

- `deploy/overlays/canary/agent-config-patch.yaml`
- `deploy/overlays/prod/agent-config-patch.yaml`

agent/server resource:

- `deploy/overlays/canary/agent-resources-patch.yaml`
- `deploy/overlays/canary/server-resources-patch.yaml`
- `deploy/overlays/prod/agent-resources-patch.yaml`
- `deploy/overlays/prod/server-resources-patch.yaml`

`deploy/base/agent-daemonset.yaml`과 `deploy/agent-daemonset.yaml`은 compatibility 기본값을 가진다. MVP 운영 배포에서는 overlay patch를 기준으로 설정한다.

## Namespace 제외

`exclude_namespaces`는 tracing에서 제외할 namespace 목록이다.

```yaml
data:
  exclude_namespaces: kube-system,kube-public,kube-node-lease,nefi,calico-system,tigera-operator
```

원칙:

- `kube-system`, `kube-public`, `kube-node-lease`, `nefi`는 기본 제외를 유지한다.
- CNI namespace인 `calico-system`, `tigera-operator`는 기본 제외를 유지한다.
- 모든 application namespace topology를 보려면 trace scope를 넓히는 것이 아니라 system/CNI exclude만 유지한 채 기본 `all-app-namespaces`를 사용한다.

## gRPC Uprobe Allowlist

`enable_grpc_uprobe`는 gRPC uprobe 기능 자체를 켜거나 끈다.

```yaml
data:
  enable_grpc_uprobe: "true"
```

`grpc_uprobe_targets`는 명시 workload allowlist다.

```yaml
data:
  grpc_uprobe_targets: ""
```

빈 값이면 `nefi.io/grpc-uprobe=true|enabled` annotation/label이 있는 workload만 opt-in 된다. 명시 target을 추가하려면 comma-separated `namespace/workload` 형식을 사용한다.

```yaml
data:
  grpc_uprobe_targets: nefi-demo/grpcbin,payments/api
```

주의:

- system/CNI namespace를 target으로 넣지 않는다.
- target을 넓힌 뒤에는 `make demo-overhead` 또는 운영 equivalent로 `grpc_uprobe_failed`, `grpc_uprobe_retry_pending`, `bpf_grpc_ringbuf_reserve_failed`를 확인한다.
- `enable_grpc_uprobe: "false"`로 바꾸면 gRPC method/status/latency 수집은 중단되고 TCP edge만 남는다.

## Resource 설정

agent/server resource 기본값:

```yaml
resources:
  requests:
    cpu: 50m
    memory: 64Mi
  limits:
    cpu: 500m
    memory: 256Mi
```

조정 위치:

- canary agent: `deploy/overlays/canary/agent-resources-patch.yaml`
- canary server: `deploy/overlays/canary/server-resources-patch.yaml`
- prod agent: `deploy/overlays/prod/agent-resources-patch.yaml`
- prod server: `deploy/overlays/prod/server-resources-patch.yaml`

원칙:

- canary에서 먼저 resource 변경을 검증한다.
- CPU limit을 낮추면 event processing 지연과 drop이 늘 수 있다.
- memory limit을 낮추면 ring buffer read loop, sender queue, Kubernetes resolver cache가 압박을 받을 수 있다.
- resource 변경 후 `make demo-overhead`와 가능하면 `make demo-soak`를 수행한다.

## 적용 절차

설정 변경 후 manifest 검증과 canary 검증을 먼저 수행한다.

```bash
make deploy-verify
make deploy-diff-canary
make deploy-canary
```

ConfigMap 값만 바꾼 경우 agent pod가 자동 재시작되지 않을 수 있다. 이때 명시적으로 재시작한다.

```bash
make agent-restart
```

검증:

```bash
make demo-test
make demo-overhead
```

prod 확장은 canary 기준을 통과한 뒤 수행한다.

```bash
make deploy-diff-prod
make deploy-prod
```
