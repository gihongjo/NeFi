.PHONY: agent agent-image generate-ebpf agent-deploy agent-deploy-image agent-restart agent-logs agent-clean \
        agent-enable-node agent-disable-node \
        ui ui-dev \
        server server-image server-deploy server-deploy-image server-logs server-clean \
        proto \
        deploy-verify deploy-diff-canary deploy-diff-prod deploy-canary deploy-prod \
        release-preflight release-image-check release-pin release-commit-manifests release-evidence release-status release-gate \
        deploy-history rollback-server rollback-agent rollback \
        ci-ui-audit \
        ci ci-test ci-linux-agent ci-arm64-compile ci-generated ci-deploy ci-deploy-policy ci-release-scripts ci-k8s-check-scripts ci-build \
        demo demo-dev demo-preview demo-up demo-test demo-overhead demo-soak demo-down \
        bcc-test bcc-test-deploy bcc-test-logs bcc-test-clean help

REGISTRY ?= ghcr.io/gihongjo
EBPF_GENERATE_IMAGE ?= nefi-ebpf-generate:local
AGENT_IMAGE ?= $(REGISTRY)/nefi-agent:latest
SERVER_IMAGE ?= $(REGISTRY)/nefi-server:latest
TARGETARCH ?= amd64
KUBECTL ?= kubectl
DOCKER ?= docker
KUBE_NAMESPACE ?= nefi
DEMO_NAMESPACE ?= nefi-demo
DEPLOY_OVERLAY ?= canary
RELEASE_VERSION ?=
RELEASE_ALLOW_DIRTY ?= 0
GIT_REMOTE ?= origin
PREFLIGHT_CHECK_REMOTE_TAGS ?= 0
RELEASE_GATE_CHECK_REMOTE_TAGS ?= 1
REMOTE_TAG_CHECK_TIMEOUT_SECONDS ?= 15
RUN_CHECKS ?= 1
RUN_SLOW_CHECKS ?= 0
RUN_IMAGE_BUILD ?= 0
AGENT_SCOPE ?= mvp
SERVER_SCOPE ?= mvp
RELEASE_PREFLIGHT_IMAGE_ENV :=
ifneq ($(filter command line environment,$(origin AGENT_IMAGE)),)
RELEASE_PREFLIGHT_IMAGE_ENV += AGENT_IMAGE=$(AGENT_IMAGE)
endif
ifneq ($(filter command line environment,$(origin SERVER_IMAGE)),)
RELEASE_PREFLIGHT_IMAGE_ENV += SERVER_IMAGE=$(SERVER_IMAGE)
endif

## Agent (libbpf/CO-RE)

generate-ebpf:
	EBPF_GENERATE_IMAGE=$(EBPF_GENERATE_IMAGE) scripts/ci/generate-ebpf.sh

agent-image:
	scripts/release/verify-build-source.sh "$(AGENT_IMAGE)"
	docker buildx build --platform linux/$(TARGETARCH) -f Dockerfile.agent -t $(AGENT_IMAGE) --push .

agent:
	$(MAKE) agent-image AGENT_IMAGE=$(AGENT_IMAGE) TARGETARCH=$(TARGETARCH)

agent-deploy: agent
	$(MAKE) agent-deploy-image AGENT_IMAGE=$(AGENT_IMAGE) KUBE_NAMESPACE=$(KUBE_NAMESPACE)

agent-deploy-image:
	$(KUBECTL) create namespace $(KUBE_NAMESPACE) --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) apply -f deploy/agent-daemonset.yaml
	$(KUBECTL) -n $(KUBE_NAMESPACE) set image daemonset/nefi-agent nefi-agent=$(AGENT_IMAGE)
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout status daemonset/nefi-agent --timeout=180s

agent-restart:
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout restart daemonset/nefi-agent
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout status daemonset/nefi-agent --timeout=180s

agent-logs:
	$(KUBECTL) logs -n $(KUBE_NAMESPACE) -l app=nefi-agent -f --max-log-requests=20

agent-clean:
	$(KUBECTL) delete daemonset nefi-agent -n $(KUBE_NAMESPACE) --ignore-not-found

## Node targeting — label a node to enable/disable the agent on it
## Usage: make agent-enable-node NODE=worker1

agent-enable-node:
	$(KUBECTL) label node $(NODE) nefi-agent=enabled --overwrite

agent-disable-node:
	$(KUBECTL) label node $(NODE) nefi-agent-

## UI (Svelte + Vite)

ui:
	cd ui && npm ci && npm run build

ui-dev:
	cd ui && npm run dev

## Server

server-image:
	scripts/release/verify-build-source.sh "$(SERVER_IMAGE)"
	$(MAKE) ui
	docker buildx build --platform linux/$(TARGETARCH) -f Dockerfile.server -t $(SERVER_IMAGE) --push .

server: server-image

server-deploy: server
	$(MAKE) server-deploy-image SERVER_IMAGE=$(SERVER_IMAGE) KUBE_NAMESPACE=$(KUBE_NAMESPACE)

server-deploy-image:
	$(KUBECTL) create namespace $(KUBE_NAMESPACE) --dry-run=client -o yaml | $(KUBECTL) apply -f -
	$(KUBECTL) apply -f deploy/server-deployment.yaml
	$(KUBECTL) -n $(KUBE_NAMESPACE) set image deployment/nefi-server nefi-server=$(SERVER_IMAGE)
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout status deployment/nefi-server --timeout=180s

server-logs:
	kubectl logs -n nefi -l app=nefi-server -f

server-clean:
	kubectl delete deployment nefi-server -n nefi --ignore-not-found

## Proto (macOS 로컬에서 실행, protoc + protoc-gen-go + protoc-gen-go-grpc 필요)

proto:
	protoc \
	  --proto_path=proto \
	  --go_out=gen/go \
	  --go_opt=paths=source_relative \
	  --go-grpc_out=gen/go \
	  --go-grpc_opt=paths=source_relative \
	  nefi/v1/events.proto nefi/v1/collector.proto

## CI / Reproducibility

deploy-verify:
	KUBECTL=$(KUBECTL) scripts/ci/verify-deploy.sh

deploy-diff-canary:
	@$(KUBECTL) diff -k deploy/overlays/canary; rc=$$?; if [ $$rc -gt 1 ]; then exit $$rc; fi; exit 0

deploy-diff-prod:
	@$(KUBECTL) diff -k deploy/overlays/prod; rc=$$?; if [ $$rc -gt 1 ]; then exit $$rc; fi; exit 0

deploy-canary:
	$(KUBECTL) apply -k deploy/overlays/canary

deploy-prod:
	$(KUBECTL) apply -k deploy/overlays/prod

release-preflight:
	KUBECTL=$(KUBECTL) REGISTRY=$(REGISTRY) TARGETARCH=$(TARGETARCH) GIT_REMOTE=$(GIT_REMOTE) \
	  RELEASE_VERSION=$(RELEASE_VERSION) RELEASE_ALLOW_DIRTY=$(RELEASE_ALLOW_DIRTY) \
	  CHECK_REMOTE_TAGS=$(PREFLIGHT_CHECK_REMOTE_TAGS) REMOTE_TAG_CHECK_TIMEOUT_SECONDS=$(REMOTE_TAG_CHECK_TIMEOUT_SECONDS) \
	  RUN_CHECKS=$(RUN_CHECKS) RUN_SLOW_CHECKS=$(RUN_SLOW_CHECKS) RUN_IMAGE_BUILD=$(RUN_IMAGE_BUILD) \
	  AGENT_SCOPE=$(AGENT_SCOPE) SERVER_SCOPE=$(SERVER_SCOPE)$(if $(strip $(RELEASE_PREFLIGHT_IMAGE_ENV)), $(strip $(RELEASE_PREFLIGHT_IMAGE_ENV)),) \
	  scripts/release/preflight.sh

release-pin:
	KUBECTL=$(KUBECTL) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) scripts/release/update-image-pins.sh

release-commit-manifests:
	KUBECTL=$(KUBECTL) RELEASE_VERSION=$(RELEASE_VERSION) \
	  $(if $(filter command line environment,$(origin AGENT_IMAGE)),AGENT_IMAGE=$(AGENT_IMAGE),) \
	  $(if $(filter command line environment,$(origin SERVER_IMAGE)),SERVER_IMAGE=$(SERVER_IMAGE),) \
	  scripts/release/commit-manifests.sh

release-image-check:
	DOCKER=$(DOCKER) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) scripts/release/verify-images.sh

release-evidence:
	@KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) \
	  RELEASE_VERSION=$(RELEASE_VERSION) \
	  $(if $(filter command line environment,$(origin AGENT_IMAGE)),AGENT_IMAGE=$(AGENT_IMAGE),) \
	  $(if $(filter command line environment,$(origin SERVER_IMAGE)),SERVER_IMAGE=$(SERVER_IMAGE),) \
	  scripts/release/collect-evidence.sh

release-status:
	@KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE) RELEASE_VERSION=$(RELEASE_VERSION) \
	  $(if $(filter command line environment,$(origin AGENT_IMAGE)),AGENT_IMAGE=$(AGENT_IMAGE),) \
	  $(if $(filter command line environment,$(origin SERVER_IMAGE)),SERVER_IMAGE=$(SERVER_IMAGE),) \
	  scripts/release/status.sh

release-gate:
	KUBECTL=$(KUBECTL) DOCKER=$(DOCKER) KUBE_NAMESPACE=$(KUBE_NAMESPACE) GIT_REMOTE=$(GIT_REMOTE) \
	  CHECK_REMOTE_TAGS=$(RELEASE_GATE_CHECK_REMOTE_TAGS) RELEASE_VERSION=$(RELEASE_VERSION) \
	  REMOTE_TAG_CHECK_TIMEOUT_SECONDS=$(REMOTE_TAG_CHECK_TIMEOUT_SECONDS) \
	  AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) \
	  scripts/release/verify-gate.sh

deploy-history:
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout history deployment/nefi-server
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout history daemonset/nefi-agent

rollback-server:
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout undo deployment/nefi-server
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout status deployment/nefi-server --timeout=180s

rollback-agent:
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout undo daemonset/nefi-agent
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout status daemonset/nefi-agent --timeout=180s

rollback:
	$(MAKE) rollback-server KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	$(MAKE) rollback-agent KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)

ci-test:
	scripts/ci/test-go.sh

ci-linux-agent:
	scripts/ci/test-linux-agent.sh

ci-arm64-compile:
	scripts/ci/test-arm64-compile.sh

ci-generated:
	scripts/ci/verify-generated-ebpf.sh

ci-deploy:
	KUBECTL=$(KUBECTL) scripts/ci/verify-deploy.sh

ci-deploy-policy:
	KUBECTL=$(KUBECTL) scripts/ci/test-deploy-verifier.sh

ci-release-scripts:
	KUBECTL=$(KUBECTL) scripts/ci/test-release-scripts.sh

ci-k8s-check-scripts:
	scripts/ci/test-k8s-check-scripts.sh

ci-ui-audit:
	npm --prefix ui audit --audit-level=moderate

ci-build:
	scripts/ci/build-images.sh

ci: ci-test ci-linux-agent ci-arm64-compile ci-generated ci-deploy ci-deploy-policy ci-release-scripts ci-k8s-check-scripts ci-ui-audit ci-build

## BCC Test

bcc-test:
	docker build -f Dockerfile.bcc-test -t $(REGISTRY)/nefi-bcc-test:latest .

bcc-test-deploy: bcc-test
	docker push $(REGISTRY)/nefi-bcc-test:latest
	-kubectl delete pod bcc-test -n nefi --ignore-not-found
	kubectl create namespace nefi --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f deploy/bcc-test-pod.yaml

bcc-test-logs:
	kubectl logs -n nefi bcc-test -f

bcc-test-clean:
	kubectl delete pod bcc-test -n nefi --ignore-not-found

## Demo (정적 랜딩 페이지 + mock 데모)

demo:
	cd ../nefi-demo && npm install && npm run build

demo-dev:
	cd ../nefi-demo && npm run dev

demo-preview:
	cd ../nefi-demo && npm run preview

## Demo workloads (Kubernetes)

demo-up:
	$(KUBECTL) apply -f deploy/demo-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/catalog --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/payments --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/redis --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/http-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/redis-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/external-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/node-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/grpcbin --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/grpc-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/redis-monitor --timeout=180s

demo-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) scripts/k8s-smoke-test.sh

demo-overhead:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) scripts/k8s-overhead-check.sh

demo-soak:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) scripts/k8s-soak-test.sh

demo-down:
	$(KUBECTL) delete -f deploy/demo-workloads.yaml --ignore-not-found

## Help

help:
	@echo "nefi - eBPF Network Tracing"
	@echo ""
	@echo "Agent (libbpf/CO-RE):"
	@echo "  make generate-ebpf               Regenerate bpf2go files in a Linux Docker toolchain"
	@echo "  make agent-image                 Build and push agent image (AGENT_IMAGE=..., TARGETARCH=amd64)"
	@echo "  make agent                       Build agent image"
	@echo "  make agent-deploy                Build, push, and deploy DaemonSet"
	@echo "  make agent-deploy-image          Deploy existing AGENT_IMAGE to the DaemonSet"
	@echo "  make agent-restart               Restart the agent DaemonSet after ConfigMap-only setting changes"
	@echo "  make agent-logs                  Follow logs from all agent pods"
	@echo "  make agent-clean                 Delete DaemonSet"
	@echo "  make agent-enable-node NODE=X    Deploy agent to node X"
	@echo "  make agent-disable-node NODE=X   Remove agent from node X"
	@echo ""
	@echo "UI (Svelte + Vite):"
	@echo "  make ui                          Build UI (npm ci + npm run build → web/dist/)"
	@echo "  make ui-dev                      Start Vite dev server (localhost:5173)"
	@echo ""
	@echo "Server:"
	@echo "  make server-image                Build and push server image (SERVER_IMAGE=..., TARGETARCH=amd64)"
	@echo "  make server                      Build UI then server Docker image"
	@echo "  make server-deploy               Build, push, and deploy Deployment"
	@echo "  make server-deploy-image         Deploy existing SERVER_IMAGE to the Deployment"
	@echo "  make server-logs                 Follow server logs"
	@echo "  make server-clean                Delete Deployment"
	@echo ""
	@echo "Proto:"
	@echo "  make proto                       Regenerate Go code from .proto files"
	@echo ""
	@echo "CI / Reproducibility:"
	@echo "  make deploy-verify               Render and dry-run Kubernetes manifests"
	@echo "  make deploy-diff-canary          Show live diff for canary overlay without failing on differences"
	@echo "  make deploy-diff-prod            Show live diff for prod overlay without failing on differences"
	@echo "  make deploy-canary               Apply canary overlay (nodes labelled nefi-agent=enabled)"
	@echo "  make deploy-prod                 Apply prod overlay (all schedulable Linux worker nodes)"
	@echo "  make release-preflight           Check local release readiness (RELEASE_VERSION=v0.1.0-mvp.1)"
	@echo "  make release-image-check         Verify pushed release images exist (AGENT_IMAGE=..., SERVER_IMAGE=...)"
	@echo "  make release-pin                 Update manifest image pins (AGENT_IMAGE=..., SERVER_IMAGE=...)"
	@echo "  make release-commit-manifests    Verify and commit only release manifest pin files"
	@echo "  make release-evidence            Print Markdown release evidence (RELEASE_VERSION=...)"
	@echo "  make release-status              Print read-only release readiness summary"
	@echo "  make release-gate                Verify registry, manifest, and live images before Git tag"
	@echo "  make deploy-history              Show server and agent rollout history"
	@echo "  make rollback-server             Undo nefi-server Deployment to the previous revision"
	@echo "  make rollback-agent              Undo nefi-agent DaemonSet to the previous revision"
	@echo "  make rollback                    Undo both server and agent to previous revisions"
	@echo "  make ci-test                     Run go test ./..."
	@echo "  make ci-linux-agent              Run Linux agent/package tests in Docker"
	@echo "  make ci-arm64-compile            Compile Linux arm64 agent/package tests"
	@echo "  make ci-generated                Regenerate eBPF artifacts and check diff"
	@echo "  make ci-deploy                   Verify Kubernetes manifest reproducibility"
	@echo "  make ci-deploy-policy            Test deploy safety policy verifier regressions"
	@echo "  make ci-release-scripts          Test release helper scripts with a fake cluster"
	@echo "  make ci-k8s-check-scripts        Test Kubernetes check script validation without a cluster"
	@echo "  make ci-ui-audit                 Run npm audit for UI dependencies"
	@echo "  make ci-build                    Build agent/server images locally without pushing"
	@echo "  make ci                          Run all non-Kubernetes CI checks"
	@echo ""
	@echo "Demo (정적 랜딩):"
	@echo "  make demo                        Build demo (demo-dist/)"
	@echo "  make demo-dev                    Start demo dev server (localhost:5174)"
	@echo "  make demo-preview                Preview demo build"
	@echo ""
	@echo "Demo workloads (Kubernetes):"
	@echo "  make demo-up                     Apply demo workloads and wait for rollout"
	@echo "  make demo-test                   Smoke-test events/topology through the server API"
	@echo "  make demo-overhead               Check agent drop/reserve-failure deltas"
	@echo "  make demo-soak                   Run topology smoke, overhead, and restart soak checks"
	@echo "  make demo-down                   Delete demo workloads"
	@echo ""
	@echo "BCC Test:"
	@echo "  make bcc-test         Build BCC test image"
	@echo "  make bcc-test-deploy  Build, push, and deploy test pod"
	@echo "  make bcc-test-logs    Follow test pod logs"
	@echo "  make bcc-test-clean   Delete test pod"
