.PHONY: agent agent-image generate-ebpf agent-deploy agent-deploy-image agent-restart agent-logs agent-clean \
        agent-enable-node agent-disable-node \
        ui ui-dev ui-topology-screenshot ui-topology-screenshot-existing-browser ui-topology-screenshot-serve ui-topology-screenshot-docker \
        server server-image server-deploy server-deploy-image server-logs server-clean \
        proto \
        deploy-verify deploy-diff-canary deploy-diff-prod deploy-canary deploy-prod \
        release-preflight release-image-check release-pin release-commit-manifests release-evidence release-status release-gate \
        deploy-history rollback-server rollback-agent rollback \
        ci-ui-topology ci-ui-audit ci-roadmap ci-security-privacy ci-protocol-docs ci-protocol-gate-check ci-protocol-registry-drift ci-protocol-semantics \
        ci ci-test ci-linux-agent ci-linux-compile ci-arm64-compile ci-generated ci-deploy ci-deploy-policy ci-release-scripts ci-k8s-check-scripts ci-build \
        demo demo-dev demo-preview demo-up demo-test demo-ipv6-loopback-test demo-overhead demo-soak demo-down demo-wait-log demo-latency-schema-check demo-protocol-check demo-protocol-require-enabled demo-protocol-enable demo-protocol-disable demo-protocol-validate demo-protocol-validate-gated protocol-gate-check protocol-overhead-compare \
        demo-sql-up demo-sql-test demo-sql-overhead demo-sql-soak demo-sql-down \
        demo-mysql-live-up demo-mysql-live-test demo-mysql-live-overhead demo-mysql-live-soak demo-mysql-live-down \
        demo-kafka-up demo-kafka-test demo-kafka-overhead demo-kafka-soak demo-kafka-down \
        demo-kafka-live-up demo-kafka-live-test demo-kafka-live-overhead demo-kafka-live-soak demo-kafka-live-down \
        demo-amqp-up demo-amqp-test demo-amqp-overhead demo-amqp-soak demo-amqp-down \
        demo-nats-up demo-nats-test demo-nats-overhead demo-nats-soak demo-nats-down \
        demo-mongo-up demo-mongo-test demo-mongo-overhead demo-mongo-soak demo-mongo-down \
        demo-cassandra-up demo-cassandra-test demo-cassandra-overhead demo-cassandra-soak demo-cassandra-down \
        demo-cassandra-live-up demo-cassandra-live-test demo-cassandra-live-overhead demo-cassandra-live-soak demo-cassandra-live-down \
        demo-openssl-http-up demo-openssl-http-test demo-openssl-http-overhead demo-openssl-http-soak demo-openssl-http-down demo-openssl-http-validate demo-openssl-h2-grpc-test demo-openssl-h2-grpc-validate demo-openssl-h2-grpc-custom-bio-test demo-openssl-h2-grpc-custom-bio-validate demo-openssl-custom-bio-test demo-openssl-custom-bio-validate demo-openssl-redis-up demo-openssl-redis-test demo-openssl-redis-overhead demo-openssl-redis-soak demo-openssl-redis-down demo-openssl-redis-validate demo-openssl-postgres-up demo-openssl-postgres-test demo-openssl-postgres-overhead demo-openssl-postgres-soak demo-openssl-postgres-down demo-openssl-postgres-validate demo-openssl-mysql-up demo-openssl-mysql-test demo-openssl-mysql-overhead demo-openssl-mysql-soak demo-openssl-mysql-down demo-openssl-mysql-validate \
        demo-owner-up demo-owner-test demo-owner-down \
        bcc-test bcc-test-deploy bcc-test-logs bcc-test-clean help

REGISTRY ?= ghcr.io/gihongjo
.PHONY: ci-layout

EBPF_GENERATE_IMAGE ?= nefi-ebpf-generate:local
AGENT_IMAGE ?= $(REGISTRY)/nefi-agent:latest
SERVER_IMAGE ?= $(REGISTRY)/nefi-server:latest
TARGETARCH ?= amd64
KUBECTL ?= kubectl
DOCKER ?= docker
KUBE_NAMESPACE ?= nefi
DEMO_NAMESPACE ?= nefi-demo
OWNER_DEMO_NAMESPACE ?= nefi-owner-demo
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
RUN_SOAK ?= 1
NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT ?= 1
DEMO_WAIT_LOG_ATTEMPTS ?= 60
DEMO_WAIT_LOG_SLEEP_SECONDS ?= 2
DEMO_WAIT_LOG_TAIL ?= 120
AGENT_SCOPE ?= mvp
SERVER_SCOPE ?= mvp
PLAYWRIGHT_BROWSERS_PATH ?= 0
PLAYWRIGHT_IMAGE ?= mcr.microsoft.com/playwright:v1.61.0-noble
NEFI_TOPOLOGY_SCREENSHOT_PORT ?= 18082
NEFI_TOPOLOGY_SCREENSHOT_CHANNEL ?=
NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH ?=
RELEASE_PREFLIGHT_IMAGE_ENV :=
ifneq ($(filter command line environment,$(origin AGENT_IMAGE)),)
RELEASE_PREFLIGHT_IMAGE_ENV += AGENT_IMAGE=$(AGENT_IMAGE)
endif
ifneq ($(filter command line environment,$(origin SERVER_IMAGE)),)
RELEASE_PREFLIGHT_IMAGE_ENV += SERVER_IMAGE=$(SERVER_IMAGE)
endif

## Agent (libbpf/CO-RE)

generate-ebpf:
	EBPF_GENERATE_IMAGE=$(EBPF_GENERATE_IMAGE) support/scripts/ci/generate-ebpf.sh

agent-image:
	support/scripts/release/verify-build-source.sh "$(AGENT_IMAGE)"
	docker buildx build --platform linux/$(TARGETARCH) -f support/Dockerfile.agent -t $(AGENT_IMAGE) --push .

agent:
	$(MAKE) agent-image AGENT_IMAGE=$(AGENT_IMAGE) TARGETARCH=$(TARGETARCH)

agent-deploy: agent
	$(MAKE) agent-deploy-image AGENT_IMAGE=$(AGENT_IMAGE) KUBE_NAMESPACE=$(KUBE_NAMESPACE)

agent-deploy-image:
	@$(KUBECTL) -n $(KUBE_NAMESPACE) get daemonset/nefi-agent >/dev/null || { \
		echo "nefi-agent DaemonSet not found in namespace $(KUBE_NAMESPACE). Run make deploy-canary or make deploy-prod first."; \
		exit 1; \
	}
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
	cd source/ui && npm ci && npm run build

ui-dev:
	cd source/ui && npm run dev

ui-topology-screenshot:
	PLAYWRIGHT_BROWSERS_PATH=$(PLAYWRIGHT_BROWSERS_PATH) npm --prefix source/ui run build
	PLAYWRIGHT_BROWSERS_PATH=$(PLAYWRIGHT_BROWSERS_PATH) npm --prefix source/ui exec playwright install chromium
	PLAYWRIGHT_BROWSERS_PATH=$(PLAYWRIGHT_BROWSERS_PATH) npm --prefix source/ui run test:topology:screenshot

ui-topology-screenshot-existing-browser:
	npm --prefix source/ui run build
	NEFI_TOPOLOGY_SCREENSHOT_CHANNEL="$(NEFI_TOPOLOGY_SCREENSHOT_CHANNEL)" NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH="$(NEFI_TOPOLOGY_SCREENSHOT_EXECUTABLE_PATH)" npm --prefix source/ui run test:topology:screenshot

ui-topology-screenshot-serve:
	npm --prefix source/ui run build
	NEFI_TOPOLOGY_SCREENSHOT_SERVE_ONLY=1 NEFI_TOPOLOGY_SCREENSHOT_PORT=$(NEFI_TOPOLOGY_SCREENSHOT_PORT) npm --prefix source/ui run test:topology:screenshot

ui-topology-screenshot-docker:
	$(DOCKER) run --rm \
	  -v "$(CURDIR):/work" \
	  -v nefi-ui-node-modules:/work/source/ui/node_modules \
	  -w /work \
	  -e CI=1 \
	  -e PLAYWRIGHT_BROWSERS_PATH=/ms-playwright \
	  $(PLAYWRIGHT_IMAGE) \
	  bash -lc 'npm --prefix source/ui ci && npm --prefix source/ui run build && npm --prefix source/ui exec playwright install chromium && npm --prefix source/ui run test:topology:screenshot'

## Server

server-image:
	support/scripts/release/verify-build-source.sh "$(SERVER_IMAGE)"
	$(MAKE) ui
	docker buildx build --platform linux/$(TARGETARCH) -f support/Dockerfile.server -t $(SERVER_IMAGE) --push .

server: server-image

server-deploy: server
	$(MAKE) server-deploy-image SERVER_IMAGE=$(SERVER_IMAGE) KUBE_NAMESPACE=$(KUBE_NAMESPACE)

server-deploy-image:
	@$(KUBECTL) -n $(KUBE_NAMESPACE) get deployment/nefi-server >/dev/null || { \
		echo "nefi-server Deployment not found in namespace $(KUBE_NAMESPACE). Run make deploy-canary or make deploy-prod first."; \
		exit 1; \
	}
	$(KUBECTL) -n $(KUBE_NAMESPACE) set image deployment/nefi-server nefi-server=$(SERVER_IMAGE)
	$(KUBECTL) -n $(KUBE_NAMESPACE) rollout status deployment/nefi-server --timeout=180s

server-logs:
	kubectl logs -n nefi -l app=nefi-server -f

server-clean:
	kubectl delete deployment nefi-server -n nefi --ignore-not-found

## Proto (macOS 로컬에서 실행, protoc + protoc-gen-go + protoc-gen-go-grpc 필요)

proto:
	protoc \
	  --proto_path=source/proto \
	  --go_out=source/gen/go \
	  --go_opt=paths=source_relative \
	  --go-grpc_out=source/gen/go \
	  --go-grpc_opt=paths=source_relative \
	  nefi/v1/events.proto nefi/v1/collector.proto

## CI / Reproducibility

ci-layout:
	PYTHONDONTWRITEBYTECODE=1 python3 support/scripts/ci/test-repository-layout.py

.PHONY: ci-lifecycle-probe
ci-lifecycle-probe:
	bash support/scripts/ci/test-lifecycle-probe.sh

deploy-verify:
	KUBECTL=$(KUBECTL) support/scripts/ci/verify-deploy.sh

deploy-diff-canary:
	@$(KUBECTL) diff -k support/deploy/overlays/canary; rc=$$?; if [ $$rc -gt 1 ]; then exit $$rc; fi; exit 0

deploy-diff-prod:
	@$(KUBECTL) diff -k support/deploy/overlays/prod; rc=$$?; if [ $$rc -gt 1 ]; then exit $$rc; fi; exit 0

deploy-canary:
	$(KUBECTL) apply -k support/deploy/overlays/canary

deploy-prod:
	$(KUBECTL) apply -k support/deploy/overlays/prod

release-preflight:
	KUBECTL=$(KUBECTL) REGISTRY=$(REGISTRY) TARGETARCH=$(TARGETARCH) GIT_REMOTE=$(GIT_REMOTE) \
	  RELEASE_VERSION=$(RELEASE_VERSION) RELEASE_ALLOW_DIRTY=$(RELEASE_ALLOW_DIRTY) \
	  CHECK_REMOTE_TAGS=$(PREFLIGHT_CHECK_REMOTE_TAGS) REMOTE_TAG_CHECK_TIMEOUT_SECONDS=$(REMOTE_TAG_CHECK_TIMEOUT_SECONDS) \
	  RUN_CHECKS=$(RUN_CHECKS) RUN_SLOW_CHECKS=$(RUN_SLOW_CHECKS) RUN_IMAGE_BUILD=$(RUN_IMAGE_BUILD) \
	  AGENT_SCOPE=$(AGENT_SCOPE) SERVER_SCOPE=$(SERVER_SCOPE)$(if $(strip $(RELEASE_PREFLIGHT_IMAGE_ENV)), $(strip $(RELEASE_PREFLIGHT_IMAGE_ENV)),) \
	  support/scripts/release/preflight.sh

release-pin:
	KUBECTL=$(KUBECTL) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) support/scripts/release/update-image-pins.sh

release-commit-manifests:
	KUBECTL=$(KUBECTL) RELEASE_VERSION=$(RELEASE_VERSION) \
	  $(if $(filter command line environment,$(origin AGENT_IMAGE)),AGENT_IMAGE=$(AGENT_IMAGE),) \
	  $(if $(filter command line environment,$(origin SERVER_IMAGE)),SERVER_IMAGE=$(SERVER_IMAGE),) \
	  support/scripts/release/commit-manifests.sh

release-image-check:
	DOCKER=$(DOCKER) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) support/scripts/release/verify-images.sh

release-evidence:
	@KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) \
	  RELEASE_VERSION=$(RELEASE_VERSION) \
	  $(if $(filter command line environment,$(origin AGENT_IMAGE)),AGENT_IMAGE=$(AGENT_IMAGE),) \
	  $(if $(filter command line environment,$(origin SERVER_IMAGE)),SERVER_IMAGE=$(SERVER_IMAGE),) \
	  support/scripts/release/collect-evidence.sh

release-status:
	@KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE) RELEASE_VERSION=$(RELEASE_VERSION) \
	  $(if $(filter command line environment,$(origin AGENT_IMAGE)),AGENT_IMAGE=$(AGENT_IMAGE),) \
	  $(if $(filter command line environment,$(origin SERVER_IMAGE)),SERVER_IMAGE=$(SERVER_IMAGE),) \
	  support/scripts/release/status.sh

release-gate:
	KUBECTL=$(KUBECTL) DOCKER=$(DOCKER) KUBE_NAMESPACE=$(KUBE_NAMESPACE) GIT_REMOTE=$(GIT_REMOTE) \
	  CHECK_REMOTE_TAGS=$(RELEASE_GATE_CHECK_REMOTE_TAGS) RELEASE_VERSION=$(RELEASE_VERSION) \
	  REMOTE_TAG_CHECK_TIMEOUT_SECONDS=$(REMOTE_TAG_CHECK_TIMEOUT_SECONDS) \
	  AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) \
	  support/scripts/release/verify-gate.sh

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
	support/scripts/ci/test-go.sh

ci-linux-agent:
	support/scripts/ci/test-linux-agent.sh

ci-linux-compile:
	support/scripts/ci/test-linux-compile.sh

ci-arm64-compile:
	support/scripts/ci/test-arm64-compile.sh

ci-generated:
	support/scripts/ci/verify-generated-ebpf.sh

ci-deploy:
	KUBECTL=$(KUBECTL) support/scripts/ci/verify-deploy.sh

ci-deploy-policy:
	KUBECTL=$(KUBECTL) support/scripts/ci/test-deploy-verifier.sh

ci-release-scripts:
	KUBECTL=$(KUBECTL) support/scripts/ci/test-release-scripts.sh

ci-k8s-check-scripts:
	support/scripts/ci/test-k8s-check-scripts.sh

ci-roadmap:
	support/scripts/ci/test-improvement-roadmap.sh

ci-security-privacy:
	support/scripts/ci/test-security-privacy.sh

ci-protocol-docs:
	support/scripts/ci/test-protocol-docs.sh

ci-protocol-gate-check:
	support/scripts/ci/test-protocol-gate-check.sh

ci-protocol-registry-drift:
	support/scripts/ci/test-protocol-registry-drift.sh

ci-protocol-semantics:
	support/scripts/ci/test-protocol-semantics.sh

ci-ui-topology:
	support/scripts/ci/test-ui-topology.sh

ci-ui-audit:
	npm --prefix source/ui audit --audit-level=moderate

ci-build:
	support/scripts/ci/build-images.sh

ci: ci-layout ci-lifecycle-probe ci-test ci-linux-agent ci-linux-compile ci-generated ci-deploy ci-deploy-policy ci-release-scripts ci-k8s-check-scripts ci-roadmap ci-security-privacy ci-protocol-docs ci-protocol-semantics ci-ui-topology ci-ui-audit ci-build

## BCC Test

bcc-test:
	docker build -f support/Dockerfile.bcc-test -t $(REGISTRY)/nefi-bcc-test:latest .

bcc-test-deploy: bcc-test
	docker push $(REGISTRY)/nefi-bcc-test:latest
	-kubectl delete pod bcc-test -n nefi --ignore-not-found
	kubectl create namespace nefi --dry-run=client -o yaml | kubectl apply -f -
	kubectl apply -f support/deploy/bcc-test-pod.yaml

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
	$(KUBECTL) apply -f support/deploy/demo-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/catalog --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/payments --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/redis --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/http-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/dns-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/redis-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/external-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/node-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/grpcbin --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/grpc-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/redis-monitor --timeout=180s

demo-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-smoke-test.sh

demo-ipv6-loopback-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-ipv6-loopback-smoke.sh

demo-overhead:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=base support/scripts/k8s-overhead-check.sh

demo-soak:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SOAK_OVERHEAD_PROTOCOL=base support/scripts/k8s-soak-test.sh

demo-down:
	$(KUBECTL) delete -f support/deploy/demo-workloads.yaml --ignore-not-found

demo-wait-log:
	@test -n "$(DEPLOYMENT)" || { echo "DEPLOYMENT is required"; exit 1; }
	@test -n "$(LOG_PATTERN)" || { echo "LOG_PATTERN is required"; exit 1; }
	@echo "waiting for $(if $(LABEL),$(LABEL),$(DEPLOYMENT)) traffic confirmation"
	@ok=0; \
	for _ in $$(seq 1 $(DEMO_WAIT_LOG_ATTEMPTS)); do \
		if $(KUBECTL) -n $(DEMO_NAMESPACE) logs deployment/$(DEPLOYMENT) --tail=$(DEMO_WAIT_LOG_TAIL) 2>/dev/null | grep -Fq -- "$(LOG_PATTERN)"; then \
			ok=1; \
			break; \
		fi; \
		sleep $(DEMO_WAIT_LOG_SLEEP_SECONDS); \
	done; \
	if [ "$$ok" != "1" ]; then \
		$(KUBECTL) -n $(DEMO_NAMESPACE) logs deployment/$(DEPLOYMENT) --tail=$(DEMO_WAIT_LOG_TAIL) || true; \
		exit 1; \
	fi

demo-protocol-check:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) PROTOCOL=$(PROTOCOL) support/scripts/k8s-demo-protocol-toggle.sh check

demo-protocol-require-enabled:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) PROTOCOL=$(PROTOCOL) support/scripts/k8s-demo-protocol-toggle.sh require-enabled

demo-protocol-enable:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) PROTOCOL=$(PROTOCOL) support/scripts/k8s-demo-protocol-toggle.sh enable

demo-protocol-disable:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) PROTOCOL=$(PROTOCOL) support/scripts/k8s-demo-protocol-toggle.sh disable

demo-latency-schema-check:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-latency-schema-check.sh

demo-protocol-validate:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) PROTOCOL=$(PROTOCOL) RUN_SOAK=$(RUN_SOAK) support/scripts/k8s-demo-protocol-validate.sh

demo-protocol-validate-gated:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) PROTOCOL=$(PROTOCOL) RUN_SOAK=$(RUN_SOAK) LOG="$(LOG)" NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT="$(NEFI_PROTOCOL_GATE_SCHEMA_PREFLIGHT)" NEFI_PROTOCOL_GATE_STALE_PREFLIGHT="$(NEFI_PROTOCOL_GATE_STALE_PREFLIGHT)" NEFI_PROTOCOL_GATE_STALE_ATTEMPTS="$(NEFI_PROTOCOL_GATE_STALE_ATTEMPTS)" NEFI_PROTOCOL_GATE_STALE_DELAY_SECONDS="$(NEFI_PROTOCOL_GATE_STALE_DELAY_SECONDS)" NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS="$(NEFI_PROTOCOL_GATE_SMOKE_WINDOW_SECONDS)" NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES="$(NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES)" NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB="$(NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB)" NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES="$(NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES)" NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB="$(NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB)" support/scripts/k8s-demo-protocol-gated-validate.sh

protocol-gate-check:
	@test -n "$(PROTOCOL)" || { echo "PROTOCOL is required"; exit 1; }
	@test -n "$(LOG)" || { echo "LOG is required; capture demo-protocol-validate output with tee and pass LOG=<file>"; exit 1; }
	python3 support/scripts/protocol-gate-check.py --protocol "$(PROTOCOL)" --log "$(LOG)" --require-soak --require-resource-thresholds

protocol-overhead-compare:
	@test -n "$(BASELINE_LOG)" || { echo "BASELINE_LOG is required"; exit 1; }
	@test -n "$(CANDIDATE_LOG)" || { echo "CANDIDATE_LOG is required"; exit 1; }
	@test -n "$(PROTOCOL)" || { echo "PROTOCOL is required"; exit 1; }
	python3 support/scripts/protocol-overhead-compare.py --baseline "$(BASELINE_LOG)" --candidate "$(CANDIDATE_LOG)" --candidate-protocol "$(PROTOCOL)" $(if $(MAX_AGENT_CPU_DELTA_MILLICORES),--max-agent-cpu-delta-millicores "$(MAX_AGENT_CPU_DELTA_MILLICORES)",) $(if $(MAX_AGENT_MEMORY_DELTA_MIB),--max-agent-memory-delta-mib "$(MAX_AGENT_MEMORY_DELTA_MIB)",) $(if $(MAX_SERVER_CPU_DELTA_MILLICORES),--max-server-cpu-delta-millicores "$(MAX_SERVER_CPU_DELTA_MILLICORES)",) $(if $(MAX_SERVER_MEMORY_DELTA_MIB),--max-server-memory-delta-mib "$(MAX_SERVER_MEMORY_DELTA_MIB)",)

demo-sql-up:
	$(KUBECTL) apply -f support/deploy/demo-sql-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/postgres --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/postgres-trafficgen --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/mysql --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/mysql-trafficgen --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=postgres-trafficgen LOG_PATTERN="postgres trafficgen query count=" LABEL=PostgreSQL KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=mysql-trafficgen LOG_PATTERN="mysql trafficgen query count=" LABEL=MySQL KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-sql-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=sql KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_SQL=1 support/scripts/k8s-smoke-test.sh

demo-sql-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=sql KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=sql support/scripts/k8s-overhead-check.sh

demo-sql-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=sql KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_SQL=1 NEFI_SOAK_OVERHEAD_PROTOCOL=sql support/scripts/k8s-soak-test.sh

demo-sql-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment postgres postgres-trafficgen mysql mysql-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service postgres mysql --ignore-not-found

demo-mysql-live-up:
	$(KUBECTL) apply -f support/deploy/demo-mysql-live-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/mysql-live --timeout=420s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/mysql-live-trafficgen --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=mysql-live-trafficgen LOG_PATTERN="mysql live trafficgen query count=" LABEL="MySQL live" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE) DEMO_WAIT_LOG_ATTEMPTS=120

demo-mysql-live-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=sql KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_WAIT_SECONDS=$${NEFI_SMOKE_WAIT_SECONDS:-180} NEFI_SMOKE_EXPECT_SQL=1 NEFI_SMOKE_EXPECT_POSTGRES=0 NEFI_SMOKE_EXPECT_MYSQL=1 NEFI_SMOKE_MYSQL_SRC=$(DEMO_NAMESPACE)/mysql-live-trafficgen NEFI_SMOKE_MYSQL_DST_CONTAINS=mysql-live support/scripts/k8s-smoke-test.sh

demo-mysql-live-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=sql KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=mysql-live support/scripts/k8s-overhead-check.sh

demo-mysql-live-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=sql KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SOAK_SMOKE_WAIT_SECONDS=$${NEFI_SOAK_SMOKE_WAIT_SECONDS:-180} NEFI_SMOKE_EXPECT_SQL=1 NEFI_SMOKE_EXPECT_POSTGRES=0 NEFI_SMOKE_EXPECT_MYSQL=1 NEFI_SMOKE_MYSQL_SRC=$(DEMO_NAMESPACE)/mysql-live-trafficgen NEFI_SMOKE_MYSQL_DST_CONTAINS=mysql-live NEFI_SOAK_OVERHEAD_PROTOCOL=mysql-live support/scripts/k8s-soak-test.sh

demo-mysql-live-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment mysql-live mysql-live-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service mysql-live --ignore-not-found

demo-kafka-up:
	$(KUBECTL) apply -f support/deploy/demo-kafka-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/kafka --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/kafka-trafficgen --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=kafka-trafficgen LOG_PATTERN="kafka trafficgen request count=" LABEL=Kafka KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-kafka-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=kafka KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_KAFKA=1 support/scripts/k8s-smoke-test.sh

demo-kafka-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=kafka KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=kafka support/scripts/k8s-overhead-check.sh

demo-kafka-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=kafka KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_KAFKA=1 NEFI_SOAK_OVERHEAD_PROTOCOL=kafka support/scripts/k8s-soak-test.sh

demo-kafka-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment kafka kafka-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service kafka --ignore-not-found

demo-kafka-live-up:
	$(KUBECTL) apply -f support/deploy/demo-kafka-live-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/kafka-live --timeout=420s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/kafka-live-trafficgen --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=kafka-live-trafficgen LOG_PATTERN="kafka live trafficgen request count=" LABEL="Kafka live" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE) DEMO_WAIT_LOG_ATTEMPTS=120

demo-kafka-live-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=kafka KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_WAIT_SECONDS=$${NEFI_SMOKE_WAIT_SECONDS:-180} NEFI_SMOKE_EXPECT_KAFKA=1 NEFI_SMOKE_KAFKA_SRC=$(DEMO_NAMESPACE)/kafka-live-trafficgen NEFI_SMOKE_KAFKA_DST_CONTAINS=kafka-live support/scripts/k8s-smoke-test.sh

demo-kafka-live-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=kafka KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=kafka-live support/scripts/k8s-overhead-check.sh

demo-kafka-live-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=kafka KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SOAK_SMOKE_WAIT_SECONDS=$${NEFI_SOAK_SMOKE_WAIT_SECONDS:-180} NEFI_SMOKE_EXPECT_KAFKA=1 NEFI_SMOKE_KAFKA_SRC=$(DEMO_NAMESPACE)/kafka-live-trafficgen NEFI_SMOKE_KAFKA_DST_CONTAINS=kafka-live NEFI_SOAK_OVERHEAD_PROTOCOL=kafka-live support/scripts/k8s-soak-test.sh

demo-kafka-live-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment kafka-live kafka-live-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service kafka-live --ignore-not-found

demo-amqp-up:
	$(KUBECTL) apply -f support/deploy/demo-amqp-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/rabbitmq --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/amqp-trafficgen --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=amqp-trafficgen LOG_PATTERN="amqp trafficgen published count=" LABEL=AMQP KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE) DEMO_WAIT_LOG_TAIL=80

demo-amqp-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=amqp KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_AMQP=1 support/scripts/k8s-smoke-test.sh

demo-amqp-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=amqp KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=amqp support/scripts/k8s-overhead-check.sh

demo-amqp-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=amqp KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_AMQP=1 NEFI_SOAK_OVERHEAD_PROTOCOL=amqp support/scripts/k8s-soak-test.sh

demo-amqp-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment rabbitmq amqp-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service rabbitmq --ignore-not-found

demo-nats-up:
	$(KUBECTL) apply -f support/deploy/demo-nats-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/nats --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/nats-trafficgen --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=nats-trafficgen LOG_PATTERN="nats trafficgen request count=" LABEL=NATS KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-nats-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=nats KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_NATS=1 support/scripts/k8s-smoke-test.sh

demo-nats-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=nats KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=nats support/scripts/k8s-overhead-check.sh

demo-nats-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=nats KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_NATS=1 NEFI_SOAK_OVERHEAD_PROTOCOL=nats support/scripts/k8s-soak-test.sh

demo-nats-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment nats nats-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service nats --ignore-not-found

demo-mongo-up:
	$(KUBECTL) apply -f support/deploy/demo-mongo-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/mongodb --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/mongodb-trafficgen --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=mongodb-trafficgen LOG_PATTERN="mongodb trafficgen command count=" LABEL=MongoDB KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-mongo-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=mongo KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_MONGO=1 support/scripts/k8s-smoke-test.sh

demo-mongo-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=mongo KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=mongo support/scripts/k8s-overhead-check.sh

demo-mongo-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=mongo KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_MONGO=1 NEFI_SOAK_OVERHEAD_PROTOCOL=mongo support/scripts/k8s-soak-test.sh

demo-mongo-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment mongodb mongodb-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service mongodb --ignore-not-found

demo-cassandra-up:
	$(KUBECTL) apply -f support/deploy/demo-cassandra-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/cassandra-sink --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/cassandra-trafficgen --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=cassandra-trafficgen LOG_PATTERN="cassandra trafficgen frame count=" LABEL="Cassandra CQL" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-cassandra-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=cassandra KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_CASSANDRA=1 support/scripts/k8s-smoke-test.sh

demo-cassandra-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=cassandra KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=cassandra support/scripts/k8s-overhead-check.sh

demo-cassandra-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=cassandra KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_EXPECT_CASSANDRA=1 NEFI_SOAK_OVERHEAD_PROTOCOL=cassandra support/scripts/k8s-soak-test.sh

demo-cassandra-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment cassandra-sink cassandra-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service cassandra-sink --ignore-not-found

demo-cassandra-live-up:
	$(KUBECTL) apply -f support/deploy/demo-cassandra-live-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/cassandra-live --timeout=600s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/cassandra-live-trafficgen --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=cassandra-live-trafficgen LOG_PATTERN="cassandra live trafficgen query count=" LABEL="Cassandra live" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE) DEMO_WAIT_LOG_ATTEMPTS=120

demo-cassandra-live-test:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=cassandra KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SMOKE_WAIT_SECONDS=$${NEFI_SMOKE_WAIT_SECONDS:-180} NEFI_SMOKE_EXPECT_CASSANDRA=1 NEFI_SMOKE_CASSANDRA_SRC=$(DEMO_NAMESPACE)/cassandra-live-trafficgen NEFI_SMOKE_CASSANDRA_DST_CONTAINS=cassandra-live support/scripts/k8s-smoke-test.sh

demo-cassandra-live-overhead:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=cassandra KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=cassandra-live support/scripts/k8s-overhead-check.sh

demo-cassandra-live-soak:
	$(MAKE) demo-protocol-require-enabled PROTOCOL=cassandra KUBECTL=$(KUBECTL) KUBE_NAMESPACE=$(KUBE_NAMESPACE)
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_SOAK_SMOKE_WAIT_SECONDS=$${NEFI_SOAK_SMOKE_WAIT_SECONDS:-180} NEFI_SMOKE_EXPECT_CASSANDRA=1 NEFI_SMOKE_CASSANDRA_SRC=$(DEMO_NAMESPACE)/cassandra-live-trafficgen NEFI_SMOKE_CASSANDRA_DST_CONTAINS=cassandra-live NEFI_SOAK_OVERHEAD_PROTOCOL=cassandra-live support/scripts/k8s-soak-test.sh

demo-cassandra-live-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment cassandra-live cassandra-live-trafficgen --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service cassandra-live --ignore-not-found

demo-openssl-http-up:
	KUBECTL="$(KUBECTL)" bash support/scripts/ensure-demo-tls.sh http
	$(KUBECTL) apply -f support/deploy/demo-openssl-http-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-http-target --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-http-control --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-http-client --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-http-control-client --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-http-client LOG_PATTERN="openssl target traffic count=" LABEL="OpenSSL target" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-http-control-client LOG_PATTERN="openssl control traffic count=" LABEL="OpenSSL control" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-http-client LOG_PATTERN="openssl h2 target traffic count=" LABEL="OpenSSL HTTP/2 target" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-http-control-client LOG_PATTERN="openssl h2 control traffic count=" LABEL="OpenSSL HTTP/2 control" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-openssl-http-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-http-smoke.sh

demo-openssl-http-overhead:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-http NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 support/scripts/k8s-overhead-check.sh

demo-openssl-http-soak:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-http NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 NEFI_OVERHEAD_DURATION_SECONDS=$${NEFI_OPENSSL_HTTP_SOAK_DURATION_SECONDS:-60} support/scripts/k8s-overhead-check.sh
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-http-smoke.sh

demo-openssl-http-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment openssl-http-target openssl-http-control openssl-http-client openssl-http-control-client --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service openssl-http-target openssl-http-control --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete configmap openssl-http-nginx --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete secret openssl-http-tls --ignore-not-found

demo-openssl-http-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) support/scripts/k8s-demo-openssl-http-validate.sh

demo-openssl-h2-grpc-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_OPENSSL_HTTP_EXPECT_GRPC=1 support/scripts/k8s-openssl-http-smoke.sh

demo-openssl-h2-grpc-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) NEFI_OPENSSL_HTTP_EXPECT_GRPC=1 NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-h2-grpc support/scripts/k8s-demo-openssl-http-validate.sh

demo-openssl-h2-grpc-custom-bio-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_OPENSSL_HTTP_CAPTURE_SIDE=client NEFI_OPENSSL_HTTP_EXPECT_GRPC=1 support/scripts/k8s-openssl-http-smoke.sh

demo-openssl-h2-grpc-custom-bio-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) NEFI_OPENSSL_HTTP_CAPTURE_SIDE=client NEFI_OPENSSL_HTTP_EXPECT_GRPC=1 NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-h2-grpc-custom-bio support/scripts/k8s-demo-openssl-http-validate.sh

demo-openssl-custom-bio-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) NEFI_OPENSSL_HTTP_CAPTURE_SIDE=client support/scripts/k8s-openssl-http-smoke.sh

demo-openssl-custom-bio-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) NEFI_OPENSSL_HTTP_CAPTURE_SIDE=client support/scripts/k8s-demo-openssl-http-validate.sh

demo-openssl-redis-up:
	KUBECTL="$(KUBECTL)" bash support/scripts/ensure-demo-tls.sh redis
	$(KUBECTL) apply -f support/deploy/demo-openssl-redis-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-redis-target --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-redis-control --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-redis-client --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-redis-control-client --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-redis-client LOG_PATTERN="openssl redis target traffic count=" LABEL="OpenSSL Redis target" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-redis-control-client LOG_PATTERN="openssl redis control traffic count=" LABEL="OpenSSL Redis control" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-openssl-redis-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-redis-smoke.sh

demo-openssl-redis-overhead:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-redis NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 support/scripts/k8s-overhead-check.sh

demo-openssl-redis-soak:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-redis NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 NEFI_OVERHEAD_DURATION_SECONDS=$${NEFI_OPENSSL_REDIS_SOAK_DURATION_SECONDS:-60} support/scripts/k8s-overhead-check.sh
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-redis-smoke.sh

demo-openssl-redis-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment openssl-redis-target openssl-redis-control openssl-redis-client openssl-redis-control-client --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) wait --for=delete pod -l 'app in (openssl-redis-target,openssl-redis-control,openssl-redis-client,openssl-redis-control-client)' --timeout=120s
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service openssl-redis-target openssl-redis-control --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete secret openssl-redis-tls --ignore-not-found

demo-openssl-redis-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) NEFI_OPENSSL_HTTP_TARGET=$(DEMO_NAMESPACE)/openssl-redis-target NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-redis NEFI_OPENSSL_DEMO_UP_TARGET=demo-openssl-redis-up NEFI_OPENSSL_DEMO_DOWN_TARGET=demo-openssl-redis-down NEFI_OPENSSL_SMOKE_SCRIPT=support/scripts/k8s-openssl-redis-smoke.sh support/scripts/k8s-demo-openssl-http-validate.sh

demo-openssl-postgres-up:
	KUBECTL="$(KUBECTL)" bash support/scripts/ensure-demo-tls.sh postgres
	$(KUBECTL) apply -f support/deploy/demo-openssl-postgres-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-postgres-target --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-postgres-control --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-postgres-client --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-postgres-control-client --timeout=180s
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-postgres-client LOG_PATTERN="openssl postgres target traffic count=" LABEL="OpenSSL PostgreSQL target" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-postgres-control-client LOG_PATTERN="openssl postgres control traffic count=" LABEL="OpenSSL PostgreSQL control" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-openssl-postgres-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-postgres-smoke.sh

demo-openssl-postgres-overhead:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-postgres NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 support/scripts/k8s-overhead-check.sh

demo-openssl-postgres-soak:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-postgres NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 NEFI_OVERHEAD_DURATION_SECONDS=$${NEFI_OPENSSL_POSTGRES_SOAK_DURATION_SECONDS:-60} support/scripts/k8s-overhead-check.sh
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-postgres-smoke.sh

demo-openssl-postgres-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment openssl-postgres-target openssl-postgres-control openssl-postgres-client openssl-postgres-control-client --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) wait --for=delete pod -l 'app in (openssl-postgres-target,openssl-postgres-control,openssl-postgres-client,openssl-postgres-control-client)' --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service openssl-postgres-target openssl-postgres-control --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete secret openssl-postgres-tls --ignore-not-found

demo-openssl-postgres-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) NEFI_OPENSSL_HTTP_TARGET=$(DEMO_NAMESPACE)/openssl-postgres-target NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-postgres NEFI_OPENSSL_DEMO_UP_TARGET=demo-openssl-postgres-up NEFI_OPENSSL_DEMO_DOWN_TARGET=demo-openssl-postgres-down NEFI_OPENSSL_SMOKE_SCRIPT=support/scripts/k8s-openssl-postgres-smoke.sh support/scripts/k8s-demo-openssl-http-validate.sh

demo-openssl-mysql-up:
	$(KUBECTL) apply -f support/deploy/demo-openssl-mysql-workloads.yaml
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-mysql-target --timeout=420s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-mysql-control --timeout=420s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-mysql-client --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-mysql-control-client --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-mysql-client LOG_PATTERN="openssl mysql target traffic count=" LABEL="OpenSSL MySQL target" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-mysql-control-client LOG_PATTERN="openssl mysql control traffic count=" LABEL="OpenSSL MySQL control" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-openssl-mysql-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-mysql-smoke.sh

demo-openssl-mysql-overhead:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-mysql NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 support/scripts/k8s-overhead-check.sh

demo-openssl-mysql-soak:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) NEFI_OVERHEAD_PROTOCOL=openssl-mysql NEFI_OVERHEAD_EXPECT_CONNECTED_AGENTS=1 NEFI_OVERHEAD_DURATION_SECONDS=$${NEFI_OPENSSL_MYSQL_SOAK_DURATION_SECONDS:-60} support/scripts/k8s-overhead-check.sh
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) support/scripts/k8s-openssl-mysql-smoke.sh

demo-openssl-mysql-down:
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete deployment openssl-mysql-target openssl-mysql-control openssl-mysql-client openssl-mysql-control-client --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) wait --for=delete pod -l 'app in (openssl-mysql-target,openssl-mysql-control,openssl-mysql-client,openssl-mysql-control-client)' --timeout=180s
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete service openssl-mysql-target openssl-mysql-control --ignore-not-found
	$(KUBECTL) -n $(DEMO_NAMESPACE) delete configmap openssl-mysql-init --ignore-not-found

.PHONY: demo-openssl-mysql-reconnect
demo-openssl-mysql-reconnect:
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout restart deployment/openssl-mysql-client deployment/openssl-mysql-control-client
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-mysql-client --timeout=240s
	$(KUBECTL) -n $(DEMO_NAMESPACE) rollout status deployment/openssl-mysql-control-client --timeout=240s
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-mysql-client LOG_PATTERN="openssl mysql target traffic count=" LABEL="OpenSSL MySQL target" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)
	$(MAKE) demo-wait-log DEPLOYMENT=openssl-mysql-control-client LOG_PATTERN="openssl mysql control traffic count=" LABEL="OpenSSL MySQL control" KUBECTL=$(KUBECTL) DEMO_NAMESPACE=$(DEMO_NAMESPACE)

demo-openssl-mysql-validate:
	KUBECTL=$(KUBECTL) MAKE_BIN=$${MAKE_BIN:-make} NEFI_NAMESPACE=$(KUBE_NAMESPACE) DEMO_NAMESPACE=$(DEMO_NAMESPACE) AGENT_IMAGE=$(AGENT_IMAGE) SERVER_IMAGE=$(SERVER_IMAGE) RUN_SOAK=$(RUN_SOAK) NEFI_OPENSSL_HTTP_TARGET=$(DEMO_NAMESPACE)/openssl-mysql-target NEFI_OPENSSL_HTTP_OVERHEAD_PROTOCOL=openssl-mysql NEFI_OPENSSL_DEMO_UP_TARGET=demo-openssl-mysql-up NEFI_OPENSSL_DEMO_DOWN_TARGET=demo-openssl-mysql-down NEFI_OPENSSL_SMOKE_SCRIPT=support/scripts/k8s-openssl-mysql-smoke.sh NEFI_OPENSSL_RECONNECT_TARGET=demo-openssl-mysql-reconnect support/scripts/k8s-demo-openssl-http-validate.sh

demo-owner-up:
	$(KUBECTL) apply -f support/deploy/demo-owner-workloads.yaml
	$(KUBECTL) -n $(OWNER_DEMO_NAMESPACE) rollout status deployment/owner-target --timeout=180s
	$(KUBECTL) -n $(OWNER_DEMO_NAMESPACE) rollout status deployment/owner-deploy --timeout=180s
	$(KUBECTL) -n $(OWNER_DEMO_NAMESPACE) rollout status statefulset/owner-stateful --timeout=180s
	$(KUBECTL) -n $(OWNER_DEMO_NAMESPACE) rollout status daemonset/owner-daemon --timeout=180s
	@for label in owner-job owner-standalone owner-shortjob; do \
		echo "waiting for pod app=$$label in $(OWNER_DEMO_NAMESPACE)"; \
		ok=0; \
		for _ in $$(seq 1 60); do \
			if $(KUBECTL) -n $(OWNER_DEMO_NAMESPACE) wait --for=condition=Ready pod -l app=$$label --timeout=5s >/dev/null 2>&1; then \
				ok=1; \
				break; \
			fi; \
			sleep 1; \
		done; \
		if [ "$$ok" != "1" ]; then \
			$(KUBECTL) -n $(OWNER_DEMO_NAMESPACE) get pods -l app=$$label; \
			exit 1; \
		fi; \
	done

demo-owner-test:
	KUBECTL=$(KUBECTL) NEFI_NAMESPACE=$(KUBE_NAMESPACE) OWNER_DEMO_NAMESPACE=$(OWNER_DEMO_NAMESPACE) support/scripts/k8s-owner-smoke-test.sh

demo-owner-down:
	$(KUBECTL) delete -f support/deploy/demo-owner-workloads.yaml --ignore-not-found

## Help

help:
	@echo "Layout: source/ (product), support/ (operations and documentation); make ci-layout checks paths"
	@echo "nefi - eBPF Network Tracing"
	@echo ""
	@echo "Agent (libbpf/CO-RE):"
	@echo "  make generate-ebpf               Regenerate bpf2go files in a Linux Docker toolchain"
	@echo "  make agent-image                 Build and push agent image (AGENT_IMAGE=..., TARGETARCH=amd64)"
	@echo "  make agent                       Build agent image"
	@echo "  make agent-deploy                Build, push, and roll out agent image to an existing DaemonSet"
	@echo "  make agent-deploy-image          Roll out existing AGENT_IMAGE without changing canary/prod scope"
	@echo "  make agent-restart               Restart the agent DaemonSet after ConfigMap-only setting changes"
	@echo "  make agent-logs                  Follow logs from all agent pods"
	@echo "  make agent-clean                 Delete DaemonSet"
	@echo "  make agent-enable-node NODE=X    Deploy agent to node X"
	@echo "  make agent-disable-node NODE=X   Remove agent from node X"
	@echo ""
	@echo "UI (Svelte + Vite):"
	@echo "  make ui                          Build UI (npm ci + npm run build → source/web/dist/)"
	@echo "  make ui-dev                      Start Vite dev server (localhost:5173)"
	@echo "  make ui-topology-screenshot      Run mock topology screenshot review (installs workspace-local Chromium by default)"
	@echo "  make ui-topology-screenshot-existing-browser Run screenshot review with an existing Chromium browser"
	@echo "  make ui-topology-screenshot-serve Serve mock topology screenshot review URL for a local browser"
	@echo "  make ui-topology-screenshot-docker Run screenshot review in a Linux Playwright container"
	@echo ""
	@echo "Server:"
	@echo "  make server-image                Build and push server image (SERVER_IMAGE=..., TARGETARCH=amd64)"
	@echo "  make server                      Build UI then server Docker image"
	@echo "  make server-deploy               Build, push, and roll out server image to an existing Deployment"
	@echo "  make server-deploy-image         Roll out existing SERVER_IMAGE without reapplying manifests"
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
	@echo "  make ci-test                     Run go test ./source/... with isolated Go build cache"
	@echo "  make ci-linux-agent              Run Linux agent/package tests in Docker"
	@echo "  make ci-linux-compile            Compile Linux amd64/arm64 agent/package tests without executing target binaries"
	@echo "  make ci-arm64-compile            Compatibility alias for Linux arm64 compile-only checks"
	@echo "  make ci-generated                Regenerate eBPF artifacts and check diff"
	@echo "  make ci-deploy                   Verify Kubernetes manifest reproducibility"
	@echo "  make ci-deploy-policy            Test deploy safety policy verifier regressions"
	@echo "  make ci-release-scripts          Test release helper scripts with a fake cluster"
	@echo "  make ci-k8s-check-scripts        Test Kubernetes check script validation without a cluster"
	@echo "  make ci-roadmap                  Validate improvement roadmap structure and independent axes"
	@echo "  make ci-security-privacy         Validate payload-free and redacted diagnostic exposure"
	@echo "  make ci-protocol-docs            Validate optional protocol roadmap/user guide/troubleshooting consistency"
	@echo "  make ci-protocol-gate-check      Validate optional protocol promotion evidence gates"
	@echo "  make ci-protocol-registry-drift  Validate Go/UI protocol registry drift"
	@echo "  make ci-protocol-semantics       Validate protocol registry and host-safe semantic paths"
	@echo "  make ci-ui-topology              Validate topology UI edge semantics and production build"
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
	@echo "  make demo-ipv6-loopback-test     Verify native IPv6 remote_addr and loopback HTTP topology on one canary node"
	@echo "  make demo-overhead               Check agent drop/reserve-failure deltas"
	@echo "  make demo-soak                   Run topology smoke, overhead, and restart soak checks"
	@echo "  make demo-down                   Delete demo workloads"
	@echo "  make demo-protocol-check PROTOCOL=kafka     Check live agent manifest consumes optional protocol flag"
	@echo "  make demo-protocol-require-enabled PROTOCOL=kafka  Check live optional protocol flag is enabled"
	@echo "  make demo-protocol-enable PROTOCOL=kafka    Enable optional protocol semantic flag and restart agent"
	@echo "  make demo-protocol-disable PROTOCOL=kafka   Disable optional protocol semantic flag and restart agent"
	@echo "  make demo-latency-schema-check              Check live server edge latency schema before gated protocol validation"
	@echo "  make demo-protocol-validate PROTOCOL=kafka RUN_SOAK=0  Run enable/up/test/overhead/optional soak/down/disable"
	@echo "  make demo-protocol-validate-gated PROTOCOL=kafka RUN_SOAK=1 LOG=/tmp/nefi-kafka.log  Run validate, capture soak/cleanup evidence, and gate-check"
	@echo "  make protocol-gate-check PROTOCOL=kafka LOG=/tmp/nefi-kafka.log  Validate captured smoke/overhead/soak/resource-sample/cleanup evidence"
	@echo "  make protocol-overhead-compare BASELINE_LOG=/tmp/nefi-base.log CANDIDATE_LOG=/tmp/nefi-kafka.log PROTOCOL=kafka  Compare base vs protocol overhead summaries"
	@echo "  make demo-sql-up                 Apply optional PostgreSQL/MySQL protocol demo workloads"
	@echo "  make demo-sql-test               Smoke-test base demo plus PostgreSQL/MySQL; requires demo-up and enable_sql_semantic=true"
	@echo "  make demo-sql-overhead           Check overhead after PostgreSQL/MySQL protocol demo traffic"
	@echo "  make demo-sql-soak               Run soak with PostgreSQL/MySQL smoke expectations"
	@echo "  make demo-sql-down               Delete optional PostgreSQL/MySQL protocol demo workloads"
	@echo "  make demo-mysql-live-up          Apply optional live MySQL server/client protocol demo workloads"
	@echo "  make demo-mysql-live-test        Smoke-test base demo plus live MySQL; requires demo-up and enable_sql_semantic=true"
	@echo "  make demo-mysql-live-overhead    Check overhead after live MySQL traffic"
	@echo "  make demo-mysql-live-soak        Run soak with live MySQL smoke expectations"
	@echo "  make demo-mysql-live-down        Delete optional live MySQL protocol demo workloads"
	@echo "  make demo-kafka-up               Apply optional Kafka protocol demo workloads"
	@echo "  make demo-kafka-test             Smoke-test base demo plus Kafka Produce/FETCH; requires demo-up and enable_kafka_semantic=true"
	@echo "  make demo-kafka-overhead         Check overhead after Kafka protocol demo traffic"
	@echo "  make demo-kafka-soak             Run soak with Kafka smoke expectations"
	@echo "  make demo-kafka-down             Delete optional Kafka protocol demo workloads"
	@echo "  make demo-kafka-live-up          Apply optional Redpanda Kafka broker/client protocol demo workloads"
	@echo "  make demo-kafka-live-test        Smoke-test base demo plus live Kafka; requires demo-up and enable_kafka_semantic=true"
	@echo "  make demo-kafka-live-overhead    Check overhead after live Kafka traffic"
	@echo "  make demo-kafka-live-soak        Run soak with live Kafka smoke expectations"
	@echo "  make demo-kafka-live-down        Delete optional live Kafka protocol demo workloads"
	@echo "  make demo-amqp-up                Apply optional AMQP protocol demo workloads"
	@echo "  make demo-amqp-test              Smoke-test base demo plus AMQP; requires demo-up and enable_amqp_semantic=true"
	@echo "  make demo-amqp-overhead          Check overhead after AMQP protocol demo traffic"
	@echo "  make demo-amqp-soak              Run soak with AMQP smoke expectations"
	@echo "  make demo-amqp-down              Delete optional AMQP protocol demo workloads"
	@echo "  make demo-nats-up                Apply optional NATS protocol demo workloads"
	@echo "  make demo-nats-test              Smoke-test base demo plus NATS; requires demo-up and enable_nats_semantic=true"
	@echo "  make demo-nats-overhead          Check overhead after NATS protocol demo traffic"
	@echo "  make demo-nats-soak              Run soak with NATS smoke expectations"
	@echo "  make demo-nats-down              Delete optional NATS protocol demo workloads"
	@echo "  make demo-mongo-up               Apply optional MongoDB protocol demo workloads"
	@echo "  make demo-mongo-test             Smoke-test base demo plus MongoDB; requires demo-up and enable_mongo_semantic=true"
	@echo "  make demo-mongo-overhead         Check overhead after MongoDB protocol demo traffic"
	@echo "  make demo-mongo-soak             Run soak with MongoDB smoke expectations"
	@echo "  make demo-mongo-down             Delete optional MongoDB protocol demo workloads"
	@echo "  make demo-cassandra-up           Apply optional Cassandra CQL protocol demo workloads"
	@echo "  make demo-cassandra-test         Smoke-test base demo plus Cassandra CQL; requires demo-up and enable_cassandra_semantic=true"
	@echo "  make demo-cassandra-overhead     Check overhead after Cassandra CQL protocol demo traffic"
	@echo "  make demo-cassandra-soak         Run soak with Cassandra CQL smoke expectations"
	@echo "  make demo-cassandra-down         Delete optional Cassandra CQL protocol demo workloads"
	@echo "  make demo-cassandra-live-up      Apply optional live Cassandra server/client protocol demo workloads"
	@echo "  make demo-cassandra-live-test    Smoke-test base demo plus live Cassandra CQL; requires demo-up and enable_cassandra_semantic=true"
	@echo "  make demo-cassandra-live-overhead  Check overhead after live Cassandra CQL traffic"
	@echo "  make demo-cassandra-live-soak    Run soak with live Cassandra CQL smoke expectations"
	@echo "  make demo-cassandra-live-down    Delete optional live Cassandra CQL protocol demo workloads"
	@echo "  make demo-openssl-http-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run one-node OpenSSL HTTP baseline, smoke, overhead, soak, and rollback"
	@echo "  make demo-openssl-http-up        Apply target/control HTTPS workloads to the labelled canary node"
	@echo "  make demo-openssl-http-test      Verify TLS PID isolation and HTTP metadata-only topology"
	@echo "  make demo-openssl-http-overhead  Check TLS canary drop/reserve/resource budget"
	@echo "  make demo-openssl-http-soak      Run a 60s TLS overhead interval and repeat smoke validation"
	@echo "  make demo-openssl-http-down      Delete only OpenSSL HTTP demo resources"
	@echo "  make demo-openssl-h2-grpc-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run one-node OpenSSL HTTP/2 gRPC semantic, overhead, soak, and rollback gate"
	@echo "  make demo-openssl-h2-grpc-custom-bio-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run the HTTP/2 gRPC gate on the OpenSSL custom-BIO client path"
	@echo "  make demo-openssl-custom-bio-test  Verify curl custom-BIO client capture after demo deployment"
	@echo "  make demo-openssl-custom-bio-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run the full one-node custom-BIO client gate"
	@echo "  make demo-openssl-redis-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run one-node Redis-over-TLS metadata, isolation, overhead, soak, and rollback gate"
	@echo "  make demo-openssl-redis-up       Apply target/control Redis TLS workloads to the labelled canary node"
	@echo "  make demo-openssl-redis-test     Verify Redis TLS metadata-only topology and target isolation"
	@echo "  make demo-openssl-redis-down     Delete only Redis TLS demo resources"
	@echo "  make demo-openssl-postgres-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run one-node PostgreSQL-over-TLS metadata, isolation, overhead, soak, and rollback gate"
	@echo "  make demo-openssl-postgres-up    Apply target/control PostgreSQL TLS workloads to the labelled canary node"
	@echo "  make demo-openssl-postgres-test  Verify PostgreSQL TLS metadata-only topology and target isolation"
	@echo "  make demo-openssl-postgres-down  Delete only PostgreSQL TLS demo resources"
	@echo "  make demo-openssl-mysql-validate AGENT_IMAGE=... SERVER_IMAGE=...  Run one-node MySQL-over-TLS metadata, isolation, overhead, soak, and rollback gate"
	@echo "  make demo-openssl-mysql-up       Apply target/control MySQL TLS workloads to the labelled canary node"
	@echo "  make demo-openssl-mysql-test     Verify MySQL TLS metadata-only topology and target isolation"
	@echo "  make demo-openssl-mysql-down     Delete only MySQL TLS demo resources"
	@echo "  make demo-owner-up               Apply ownerReference validation workloads"
	@echo "  make demo-owner-test             Smoke-test ownerReference workload kind/name topology"
	@echo "  make demo-owner-down             Delete ownerReference validation workloads"
	@echo ""
	@echo "BCC Test:"
	@echo "  make bcc-test         Build BCC test image"
	@echo "  make bcc-test-deploy  Build, push, and deploy test pod"
	@echo "  make bcc-test-logs    Follow test pod logs"
	@echo "  make bcc-test-clean   Delete test pod"
