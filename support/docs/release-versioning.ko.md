# Release Versioning

이 문서는 MVP 기준 image tag, app version, git commit 매핑 규칙을 고정한다.

## 용어

- component image: `nefi-agent`, `nefi-server` 각각의 container image.
- source commit: component image를 빌드한 git commit.
- release manifest commit: `support/deploy/base`, `support/deploy/overlays/*`, compatibility flat YAML이 특정 image tag 쌍을 가리키도록 갱신된 git commit.
- app version: release manifest commit에 붙는 Git tag.

## Source of Truth

- 배포 가능한 app version의 기준은 image registry의 `latest`가 아니라 release manifest commit이다.
- `support/deploy/overlays/prod/kustomization.yaml`의 image tag 쌍이 prod release의 기준이다.
- `support/deploy/overlays/canary/kustomization.yaml`, `support/deploy/base/*.yaml`, `support/deploy/*.yaml`은 component별로 prod overlay와 같은 image tag를 가리켜야 한다.
- `support/scripts/ci/verify-deploy.sh`는 prod overlay render에서 기대 image를 읽고, base/canary/prod render가 같은 image pin을 갖는지 확인한다.
- `support/scripts/ci/verify-deploy.sh`는 canary/prod에 `latest` tag가 들어가면 실패한다.
- `support/deploy/demo-workloads.yaml`의 demo image는 release 검증 재현성을 위해 digest pin이어야 하며, `support/scripts/ci/verify-deploy.sh`는 tag-only demo image를 거부한다.

## Image Tag 규칙

component image tag는 다음 형식을 사용한다.

```text
<scope>-<utc_timestamp>-<source_short_sha>
```

예:

```text
grpc-attach-telemetry-20260611220500-0d90bfe
topology-summary-20260611231800-309efee
```

규칙:

- `utc_timestamp`는 `date -u +%Y%m%d%H%M%S` 형식이다.
- `source_short_sha`는 `git rev-parse --short=7 HEAD` 결과다.
- 같은 commit에서 server와 agent를 함께 자르는 release라면 두 image tag는 같은 `source_short_sha`를 가져야 한다.
- MVP release에서는 server/agent image tag의 source sha가 같아야 한다. release manifest commit은 그 image source commit의 descendant여야 하며, image source commit 이후 변경은 release manifest 또는 release 문서에 한정한다.
- `latest`는 로컬 개발 편의용으로만 쓰고 canary/prod manifest에는 넣지 않는다.

source commit과 release manifest commit은 다를 수 있다. 일반적인 release cut에서는 먼저 source commit에서 component image를 build/push하고, 그 다음 manifest pin과 evidence를 갱신해 별도의 release manifest commit을 만든다. Git tag는 release manifest commit에 붙이고, image tag 끝의 `source_short_sha`로 어떤 source commit에서 component image가 만들어졌는지 추적한다.

## App Version 규칙

app version은 release manifest commit에 붙는 Git tag다.

권장 형식:

```text
v0.1.0-mvp.<n>
```

예:

```bash
git tag v0.1.0-mvp.1
git show v0.1.0-mvp.1
```

Git tag는 다음 조건을 만족한 뒤 생성한다.

- server/agent image가 registry에 push되어 있다.
- `make release-image-check AGENT_IMAGE=... SERVER_IMAGE=...`가 통과한다.
- manifest image pin이 해당 image tag를 가리킨다.
- `make deploy-verify`가 통과한다.
- canary -> prod 검증이 통과한다.
- `make release-evidence RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...` 결과에 blocker 목록, live image, demo manifest digest pin 상태, canary smoke/overhead/soak 결과, prod soak 결과가 기록되어 있다.
- `make release-gate RELEASE_VERSION=... AGENT_IMAGE=... SERVER_IMAGE=...`가 통과한다.

## Build 명령

release cut 직전에는 먼저 local preflight를 수행한다. 이 명령은 image push, cluster 배포, Git tag 생성을 하지 않고 release version 형식, 로컬 tag 충돌, clean worktree, 로컬 검증, release image tag 산출만 확인한다. 원격 tag 충돌 확인은 빠른 로컬 리허설에서는 기본 비활성화되고, tag 직전 `release-gate`에서 기본 활성화된다.

```bash
make release-preflight RELEASE_VERSION=v0.1.0-mvp.1
```

느린 Docker/Linux 검증과 local image build까지 포함하려면 다음처럼 실행한다.

```bash
make release-preflight RELEASE_VERSION=v0.1.0-mvp.1 RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1
```

이미 build할 release image tag가 정해진 뒤 release manifest/docs commit 위에서 다시 확인할 때는 candidate가 흔들리지 않도록 image를 명시한다. 이 경우 preflight는 image source commit이 release manifest commit의 ancestor이고, 그 이후 변경이 release manifest 또는 release 문서에 한정되는지도 확인한다.

```bash
make release-preflight \
  RELEASE_VERSION="${RELEASE_VERSION}" \
  AGENT_IMAGE="${AGENT_IMAGE}" \
  SERVER_IMAGE="${SERVER_IMAGE}" \
  RUN_SLOW_CHECKS=1 \
  RUN_IMAGE_BUILD=1
```

```bash
COMMIT="$(git rev-parse --short=7 HEAD)"
STAMP="$(date -u +%Y%m%d%H%M%S)"

AGENT_IMAGE="ghcr.io/gihongjo/nefi-agent:<agent-scope>-${STAMP}-${COMMIT}"
SERVER_IMAGE="ghcr.io/gihongjo/nefi-server:<server-scope>-${STAMP}-${COMMIT}"

make agent-image AGENT_IMAGE="${AGENT_IMAGE}" TARGETARCH=amd64
make server-image SERVER_IMAGE="${SERVER_IMAGE}" TARGETARCH=amd64
make release-image-check AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}"
```

`agent-image`와 `server-image`는 image tag 끝의 source sha가 현재 checkout commit과 일치하는지 확인한다. release manifest/docs commit 위에서 이전 source sha tag를 다시 build/push하려 하면 실패하므로, image push는 해당 source commit checkout에서 수행하거나 현재 checkout에 맞는 새 tag를 산출해야 한다.

`release-image-check`는 push된 tag가 registry에서 조회되는지만 확인하며, cluster 배포나 manifest 변경은 수행하지 않는다.

기존 image를 배포할 때는 build 없이 image만 rollout한다.

```bash
make agent-deploy-image AGENT_IMAGE="${AGENT_IMAGE}"
make server-deploy-image SERVER_IMAGE="${SERVER_IMAGE}"
```

이 두 target은 이미 적용된 live DaemonSet/Deployment의 image만 바꾼다. manifest를
다시 적용하거나 canary/prod agent 범위를 전환하지 않으므로, 최초 배포와 범위
전환은 `make deploy-canary` 또는 `make deploy-prod`로 수행한다.

## Manifest 갱신

새 release를 만들 때 다음 위치의 image pin을 component별로 같은 값으로 갱신한다.

- `support/deploy/base/agent-daemonset.yaml`
- `support/deploy/base/server-deployment.yaml`
- `support/deploy/agent-daemonset.yaml`
- `support/deploy/server-deployment.yaml`
- `support/deploy/overlays/canary/kustomization.yaml`
- `support/deploy/overlays/prod/kustomization.yaml`

갱신 후 반드시 검증한다.

```bash
make release-pin AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}"
make deploy-verify
make release-commit-manifests AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}" RELEASE_VERSION="${RELEASE_VERSION}"
```

`release-pin`은 manifest 파일을 수정하므로, `release-gate` 전에는 이 변경이 commit되어 있어야 한다. `release-commit-manifests`는 `release-pin`이 관리하는 manifest pin 파일만 staging하고, 기대 image pin과 다르거나 그 외 dirty 파일이 있으면 실패한다. `release-gate`는 dirty worktree를 거부한다.

## Runtime 확인

실제 cluster에 배포된 image tag는 다음 명령으로 확인한다.

```bash
kubectl -n nefi get deployment/nefi-server \
  -o jsonpath='{.spec.template.spec.containers[?(@.name=="nefi-server")].image}{"\n"}'

kubectl -n nefi get daemonset/nefi-agent \
  -o jsonpath='{.spec.template.spec.containers[?(@.name=="nefi-agent")].image}{"\n"}'
```

두 값은 배포한 release manifest commit의 image pin과 일치해야 한다.

release tag 생성 전에는 같은 정보를 Markdown evidence로 남긴다.

```bash
make release-evidence RELEASE_VERSION="${RELEASE_VERSION}" AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}"
```

`AGENT_IMAGE`와 `SERVER_IMAGE`를 생략하면 expected image는 prod overlay의 manifest pin으로 채워진다.
evidence에는 `Release Blockers`, `Demo Manifest Images`, `Demo Manifest Unpinned Images`, `Required Verification Commands`, `Verification Results` 섹션이 포함된다. 정상 release 직전에는 blocker가 `none`이어야 하며, demo manifest의 unpinned image도 `none`이어야 한다. `Verification Results`에는 canary 배포 직후의 smoke/overhead/soak와 prod 배포 직후의 soak 결과를 구분해서 기록한다.

간단한 read-only 상태 요약은 다음 명령으로 확인한다. 이 명령은 cluster 배포, registry push, Git tag 생성을 하지 않고 manifest pin, live image, 기대 image의 일치 여부와 image tag에서 추출한 component source sha를 출력한다. 또한 image source commit이 release manifest commit의 ancestor인지, 그 이후 변경이 release manifest 또는 release 문서에 한정되는지 확인한다. registry image 존재, 원격 tag, rollout 상태는 여전히 `release-gate`에서 최종 확인한다.

```bash
make release-status RELEASE_VERSION="${RELEASE_VERSION}" AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}"
```

Git tag 직전에는 registry image 존재 여부, manifest pin, live cluster image가 release image와 일치하는지 gate를 통과시킨다. `release-gate`는 server/agent image source sha가 다르거나, image source commit 이후 일반 코드가 변경된 경우 실패한다.

```bash
make release-gate RELEASE_VERSION="${RELEASE_VERSION}" AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}"
```

`release-preflight`는 빠른 로컬 리허설을 위해 원격 tag 조회를 기본 비활성화한다. preflight에서도 원격 tag 충돌을 확인하려면 `PREFLIGHT_CHECK_REMOTE_TAGS=1`을 지정한다. `release-gate`는 기본적으로 `origin`의 동일 release tag 존재 여부를 확인하며, 원격 조회 timeout은 15초다. GitHub SSH remote는 tag 조회 시 읽기 전용 HTTPS URL로 자동 전환한다. 필요하면 `REMOTE_TAG_CHECK_TIMEOUT_SECONDS=30`처럼 조정한다.
