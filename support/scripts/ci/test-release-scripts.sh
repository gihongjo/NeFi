#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

REAL_KUBECTL="$(command -v "${KUBECTL:-kubectl}" || true)"
[[ -n "$REAL_KUBECTL" ]] || {
  echo "[ci] kubectl is required for release script tests" >&2
  exit 1
}

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

repo_dir="$tmp_dir/repo"
fakebin="$tmp_dir/bin"
origin_dir="$tmp_dir/origin.git"
mkdir -p "$repo_dir" "$fakebin"

while IFS= read -r -d '' file; do
  [[ -e "$ROOT_DIR/$file" ]] || continue
  mkdir -p "$repo_dir/$(dirname "$file")"
  cp -p "$ROOT_DIR/$file" "$repo_dir/$file"
done < <(git ls-files -z --cached --others --exclude-standard)

(
  cd "$repo_dir"
  git init -q
  git config user.email nefi-ci@example.invalid
  git config user.name "nefi ci"
  git add .
  git commit -qm baseline
)

git init -q --bare "$origin_dir"
(
  cd "$repo_dir"
  git remote add origin "$origin_dir"
  git push -q origin HEAD:refs/heads/main
  git tag v0.1.0-mvp.1000
  git push -q origin refs/tags/v0.1.0-mvp.1000
  git tag -d v0.1.0-mvp.1000 >/dev/null
)

cat >"$fakebin/kubectl" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$1" == "kustomize" ]]; then
  exec "$REAL_KUBECTL" "$@"
fi

if [[ "$1" == "apply" ]]; then
  exit 0
fi

if [[ "$1" == "-n" ]]; then
  ns="$2"
  shift 2
  case "$1" in
    rollout)
      kind="$3"
      name="${kind#*/}"
      echo "${kind%%/*} \"${name}\" successfully rolled out"
      exit 0
      ;;
    get)
      resource="$2"
      if [[ "$resource" == "deployment/nefi-server" && "${3:-}" == "daemonset/nefi-agent" ]]; then
        printf 'NAME READY UP-TO-DATE AVAILABLE AGE CONTAINERS IMAGES SELECTOR\n'
        printf 'nefi-server 1/1 1 1 1m nefi-server %s app=nefi-server\n' "${FAKE_SERVER_IMAGE}"
        printf 'nefi-agent 1 1 1 1 1 1m nefi-agent %s app=nefi-agent\n' "${FAKE_AGENT_IMAGE}"
        exit 0
      fi
      case "$resource" in
        deployment/nefi-server)
          if [[ "${*:3}" == *jsonpath* ]]; then
            printf '%s\n' "${FAKE_SERVER_IMAGE}"
          else
            printf 'NAME READY UP-TO-DATE AVAILABLE AGE CONTAINERS IMAGES SELECTOR\n'
            printf 'nefi-server 1/1 1 1 1m nefi-server %s app=nefi-server\n' "${FAKE_SERVER_IMAGE}"
          fi
          exit 0
          ;;
        daemonset/nefi-agent)
          if [[ "${*:3}" == *jsonpath* ]]; then
            printf '%s\n' "${FAKE_AGENT_IMAGE}"
          else
            printf 'NAME DESIRED CURRENT READY UP-TO-DATE AVAILABLE NODE SELECTOR AGE CONTAINERS IMAGES SELECTOR\n'
            printf 'nefi-agent 1 1 1 1 1 <none> 1m nefi-agent %s app=nefi-agent\n' "${FAKE_AGENT_IMAGE}"
          fi
          exit 0
          ;;
        pods)
          printf 'NAME READY STATUS RESTARTS AGE IP NODE\n'
          if [[ "$ns" == "${FAKE_NEFI_NAMESPACE:-nefi}" ]]; then
            printf 'nefi-agent-test 1/1 Running 0 1m 10.0.0.10 node-a\n'
          else
            printf 'demo-test 1/1 Running 0 1m 10.0.0.20 node-a\n'
          fi
          exit 0
          ;;
      esac
      ;;
  esac
fi

echo "fake kubectl: unsupported command: $*" >&2
exit 1
SH
chmod +x "$fakebin/kubectl"

cat >"$fakebin/docker" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

if [[ "$1" == "buildx" && "${2:-}" == "imagetools" && "${3:-}" == "inspect" ]]; then
  image="${4:-}"
  [[ -n "$image" ]] || exit 2
  if [[ "$image" == *"missing"* ]]; then
    echo "image not found: ${image}" >&2
    exit 1
  fi
  echo "Name: ${image}"
  exit 0
fi

echo "fake docker: unsupported command: $*" >&2
exit 1
SH
chmod +x "$fakebin/docker"

export PATH="$fakebin:$PATH"
export REAL_KUBECTL
export FAKE_NEFI_NAMESPACE="nefi"

cd "$repo_dir"

image_source_short_sha="$(git rev-parse --short=7 HEAD)"
agent_image="ghcr.io/gihongjo/nefi-agent:release-test-${image_source_short_sha}"
server_image="ghcr.io/gihongjo/nefi-server:release-test-${image_source_short_sha}"
support/scripts/release/verify-build-source.sh "$agent_image"
support/scripts/release/verify-build-source.sh "$server_image"
AGENT_IMAGE="$agent_image" SERVER_IMAGE="$server_image" support/scripts/release/update-image-pins.sh >"$tmp_dir/release-test-pin.out"
AGENT_IMAGE="$agent_image" SERVER_IMAGE="$server_image" RELEASE_VERSION=v0.1.0-mvp.999 support/scripts/release/commit-manifests.sh >"$tmp_dir/release-test-commit.out"
export FAKE_AGENT_IMAGE="$agent_image"
export FAKE_SERVER_IMAGE="$server_image"

echo "[ci] release image build rejects checkout/source mismatch"
if support/scripts/release/verify-build-source.sh "$agent_image" >"$tmp_dir/build-source-mismatch.out" 2>&1; then
  echo "[ci] expected release build source check to reject source mismatch" >&2
  exit 1
fi
grep -Fq "does not match current checkout" "$tmp_dir/build-source-mismatch.out"

echo "[ci] release preflight dry path"
preflight_out="$tmp_dir/preflight.out"
make release-preflight \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  RUN_CHECKS=0 \
  RUN_SLOW_CHECKS=0 \
  RUN_IMAGE_BUILD=0 \
  >"$preflight_out"
grep -Fq 'make release-image-check AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}"' "$preflight_out"
grep -Fq 'make release-status RELEASE_VERSION="${RELEASE_VERSION}"' "$preflight_out"
grep -Fq 'make release-gate RELEASE_VERSION="${RELEASE_VERSION}"' "$preflight_out"
grep -Fq 'make release-commit-manifests AGENT_IMAGE="${AGENT_IMAGE}" SERVER_IMAGE="${SERVER_IMAGE}" RELEASE_VERSION="${RELEASE_VERSION}"' "$preflight_out"
grep -Fq '# Canary rollout and validation' "$preflight_out"
grep -Fq '# Prod rollout and validation' "$preflight_out"
grep -Fq '# Evidence, gate, and tag' "$preflight_out"
grep -Fq 'git tag "${RELEASE_VERSION}"' "$preflight_out"
if grep -Fq 'AGENT_SCOPE=mvp SERVER_SCOPE=mvp  \' "$preflight_out"; then
  echo "[ci] expected release-preflight command output to avoid duplicate optional-env spaces" >&2
  exit 1
fi

preflight_explicit_images_out="$tmp_dir/preflight-explicit-images.out"
make release-preflight \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  RUN_CHECKS=0 \
  RUN_SLOW_CHECKS=0 \
  RUN_IMAGE_BUILD=0 \
  >"$preflight_explicit_images_out"
grep -Fq "AGENT_SCOPE=mvp SERVER_SCOPE=mvp AGENT_IMAGE=${agent_image} SERVER_IMAGE=${server_image} \\" "$preflight_explicit_images_out"
if grep -Fq "SERVER_SCOPE=mvp  AGENT_IMAGE=" "$preflight_explicit_images_out"; then
  echo "[ci] expected explicit-image release-preflight output to avoid duplicate optional-env spaces" >&2
  exit 1
fi

echo "[ci] release preflight rejects remote tag collision"
if make release-preflight \
  RELEASE_VERSION=v0.1.0-mvp.1000 \
  PREFLIGHT_CHECK_REMOTE_TAGS=1 \
  RUN_CHECKS=0 \
  RUN_SLOW_CHECKS=0 \
  RUN_IMAGE_BUILD=0 \
  >"$tmp_dir/preflight-remote-tag.out" 2>&1; then
  echo "[ci] expected release-preflight to reject remote tag collision" >&2
  exit 1
fi
grep -Fq "remote git tag already exists on origin: v0.1.0-mvp.1000" "$tmp_dir/preflight-remote-tag.out"

echo "[ci] release image check pass"
make release-image-check \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/release-image-check-pass.out"

echo "[ci] release image check rejects missing image"
if make release-image-check \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="ghcr.io/gihongjo/nefi-server:missing" \
  >"$tmp_dir/image-check-missing.out" 2>&1; then
  echo "[ci] expected release-image-check to reject missing server image" >&2
  exit 1
fi
grep -Fq "image not available in registry" "$tmp_dir/image-check-missing.out"

echo "[ci] release image check rejects latest"
if make release-image-check \
  AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:latest \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/image-check-latest.out" 2>&1; then
  echo "[ci] expected release-image-check to reject latest agent image" >&2
  exit 1
fi
grep -Fq "must not use latest" "$tmp_dir/image-check-latest.out"

echo "[ci] release tag check times out stalled remote lookup"
slowgit="$tmp_dir/slowgit"
mkdir -p "$slowgit"
cat >"$slowgit/git" <<'SH'
#!/usr/bin/env bash
set -euo pipefail

case "$1" in
  remote)
    if [[ "${2:-}" == "get-url" ]]; then
      echo "git@github.com:example/slow.git"
      exit 0
    fi
    ;;
  rev-parse)
    exit 1
    ;;
  ls-remote)
    printf '%s\n' "${4:-}" >> "${SLOW_GIT_LOG:?}"
    sleep 10 &
    child="$!"
    trap 'kill "$child" 2>/dev/null || true; exit 143' TERM INT
    wait "$child"
    exit 1
    ;;
esac

echo "fake slow git: unsupported command: $*" >&2
exit 1
SH
chmod +x "$slowgit/git"

if PATH="$slowgit:$PATH" \
  SLOW_GIT_LOG="$tmp_dir/slowgit-targets.out" \
  CHECK_REMOTE_TAGS=1 \
  RELEASE_VERSION=v0.1.0-mvp.1001 \
  REMOTE_TAG_CHECK_TIMEOUT_SECONDS=1 \
  support/scripts/release/check-tag-available.sh \
  >"$tmp_dir/tag-check-timeout.out" 2>&1; then
  echo "[ci] expected release tag check to reject stalled remote lookup" >&2
  exit 1
fi
grep -Fq "remote tag check timed out after 1s" "$tmp_dir/tag-check-timeout.out"
grep -Fq "https://github.com/example/slow.git" "$tmp_dir/slowgit-targets.out"

echo "[ci] release evidence output"
evidence_out="$tmp_dir/evidence.out"
make release-evidence RELEASE_VERSION=v0.1.0-mvp.999 >"$evidence_out"
grep -Fq "worktree_state: clean" "$evidence_out"
grep -Fq "release_manifest_commit:" "$evidence_out"
grep -Fq "agent/server source sha match:" "$evidence_out"
grep -Fq "image source is release ancestor: yes" "$evidence_out"
grep -Fq "post image source changes release only: yes" "$evidence_out"
grep -Fq "source_lineage_ready: yes" "$evidence_out"
grep -Fq "manifest_alignment_ready: yes" "$evidence_out"
grep -Fq "live_alignment_ready: yes" "$evidence_out"
grep -Fq "## Release Blockers" "$evidence_out"
awk '
  /^## Release Blockers$/ { in_section = 1; next }
  /^## / && in_section { exit }
  in_section && $0 == "none" { found = 1 }
  END { exit found ? 0 : 1 }
' "$evidence_out"
grep -Fq "prod agent matches expected: yes" "$evidence_out"
grep -Fq "prod server matches expected: yes" "$evidence_out"
grep -Fq "live server matches expected: yes" "$evidence_out"
grep -Fq "## Demo Manifest Images" "$evidence_out"
grep -Fq "images_digest_pinned: yes" "$evidence_out"
grep -Fq "docker.io/moul/grpcbin@sha256:" "$evidence_out"
grep -Fq "ghcr.io/bojand/ghz@sha256:" "$evidence_out"
grep -Fq "## Demo Manifest Unpinned Images" "$evidence_out"
awk '
  /^## Demo Manifest Unpinned Images$/ { in_section = 1; next }
  /^## / && in_section { exit }
  in_section && $0 == "none" { found = 1 }
  END { exit found ? 0 : 1 }
' "$evidence_out"
grep -Fq "make release-preflight RELEASE_VERSION=v0.1.0-mvp.999 AGENT_IMAGE=${agent_image} SERVER_IMAGE=${server_image} RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1" "$evidence_out"
grep -Fq "make agent-image AGENT_IMAGE=${agent_image} TARGETARCH=amd64" "$evidence_out"
grep -Fq "make server-image SERVER_IMAGE=${server_image} TARGETARCH=amd64" "$evidence_out"
grep -Fq "make release-image-check" "$evidence_out"
grep -Fq "make release-pin AGENT_IMAGE=${agent_image} SERVER_IMAGE=${server_image}" "$evidence_out"
grep -Fq "make release-commit-manifests AGENT_IMAGE=${agent_image} SERVER_IMAGE=${server_image} RELEASE_VERSION=v0.1.0-mvp.999" "$evidence_out"
grep -Fq "make deploy-diff-canary" "$evidence_out"
grep -Fq "make deploy-canary" "$evidence_out"
grep -Fq "make deploy-diff-prod" "$evidence_out"
grep -Fq "make deploy-prod" "$evidence_out"
grep -Fq "canary demo-soak:" "$evidence_out"
grep -Fq "prod demo-soak:" "$evidence_out"
grep -Fq "make release-status RELEASE_VERSION=v0.1.0-mvp.999" "$evidence_out"
grep -Fq "make release-gate RELEASE_VERSION=v0.1.0-mvp.999" "$evidence_out"

echo "[ci] release status output"
status_out="$tmp_dir/status.out"
make release-status RELEASE_VERSION=v0.1.0-mvp.999 >"$status_out"
grep -Fq "worktree_state: clean" "$status_out"
grep -Fq "release_manifest_commit:" "$status_out"
grep -Fq "expected_agent_image_source_sha:" "$status_out"
grep -Fq "expected_image_source_is_release_ancestor: yes" "$status_out"
grep -Fq "post_image_source_changes_release_only: yes" "$status_out"
grep -Fq "source_lineage_ready: yes" "$status_out"
grep -Fq "manifest_alignment_ready: yes" "$status_out"
grep -Fq "live_alignment_ready: yes" "$status_out"
grep -Fq "local_release_status_ready: yes" "$status_out"
grep -Fq "release_gate_check: not_run" "$status_out"
grep -Fq "live_server_matches_expected: yes" "$status_out"
grep -Fq "external_state_steps_after_approval:" "$status_out"
grep -Fq "make release-preflight RELEASE_VERSION=v0.1.0-mvp.999 AGENT_IMAGE=${agent_image} SERVER_IMAGE=${server_image} RUN_SLOW_CHECKS=1 RUN_IMAGE_BUILD=1 PREFLIGHT_CHECK_REMOTE_TAGS=1" "$status_out"
grep -Fq "make agent-image" "$status_out"
grep -Fq "make release-pin" "$status_out"
grep -Fq "make deploy-verify" "$status_out"
grep -Fq "make release-commit-manifests AGENT_IMAGE=${agent_image} SERVER_IMAGE=${server_image} RELEASE_VERSION=v0.1.0-mvp.999" "$status_out"
grep -Fq "canary rollout and validation" "$status_out"
grep -Fq "make deploy-canary" "$status_out"
grep -Fq "prod rollout and validation" "$status_out"
grep -Fq "make deploy-prod" "$status_out"
grep -Fq "evidence, gate, and tag" "$status_out"
grep -Fq "make release-evidence" "$status_out"
grep -Fq "make release-status RELEASE_VERSION=v0.1.0-mvp.999" "$status_out"
grep -Fq "make release-gate RELEASE_VERSION=v0.1.0-mvp.999" "$status_out"
grep -Fq "git tag v0.1.0-mvp.999" "$status_out"

echo "[ci] release gate pass"
make release-gate \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/release-gate-pass.out"

echo "[ci] release gate rejects remote tag collision"
if make release-gate \
  RELEASE_VERSION=v0.1.0-mvp.1000 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/gate-remote-tag.out" 2>&1; then
  echo "[ci] expected release-gate to reject remote tag collision" >&2
  exit 1
fi
grep -Fq "remote git tag already exists on origin: v0.1.0-mvp.1000" "$tmp_dir/gate-remote-tag.out"

echo "[ci] release gate rejects missing registry image"
if make release-gate \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="ghcr.io/gihongjo/nefi-server:missing-${image_source_short_sha}" \
  >"$tmp_dir/gate-missing-image.out" 2>&1; then
  echo "[ci] expected release-gate to reject missing server image" >&2
  exit 1
fi
grep -Fq "image not available in registry" "$tmp_dir/gate-missing-image.out"

echo "[ci] release gate rejects live image mismatch"
export FAKE_SERVER_IMAGE="ghcr.io/gihongjo/nefi-server:mismatch"
if make release-gate \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/gate-mismatch.out" 2>&1; then
  echo "[ci] expected release-gate to reject live server mismatch" >&2
  exit 1
fi
grep -Fq "live server image mismatch" "$tmp_dir/gate-mismatch.out"
export FAKE_SERVER_IMAGE="$server_image"

echo "[ci] release helpers reject latest"
if make release-gate \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:latest \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/gate-latest.out" 2>&1; then
  echo "[ci] expected release-gate to reject latest agent image" >&2
  exit 1
fi
grep -Fq "must not use latest" "$tmp_dir/gate-latest.out"

if AGENT_IMAGE=ghcr.io/gihongjo/nefi-agent:latest \
  SERVER_IMAGE="$server_image" \
  support/scripts/release/update-image-pins.sh >"$tmp_dir/pin-latest.out" 2>&1; then
  echo "[ci] expected release-pin to reject latest agent image" >&2
  exit 1
fi
grep -Fq "must not use latest" "$tmp_dir/pin-latest.out"

echo "[ci] release pin idempotent path"
AGENT_IMAGE="$agent_image" SERVER_IMAGE="$server_image" support/scripts/release/update-image-pins.sh >"$tmp_dir/release-pin.out"
git diff --quiet -- support/deploy
AGENT_IMAGE="$agent_image" SERVER_IMAGE="$server_image" RELEASE_VERSION=v0.1.0-mvp.999 support/scripts/release/commit-manifests.sh >"$tmp_dir/release-commit-noop.out"
grep -Fq "no release manifest changes to commit" "$tmp_dir/release-commit-noop.out"

echo "[ci] release manifest commit rejects expected image mismatch"
mismatch_tmp_dir="$tmp_dir/release-commit-mismatch-tmp"
mkdir -p "$mismatch_tmp_dir"
if AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="ghcr.io/gihongjo/nefi-server:mismatch-${image_source_short_sha}" \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  TMPDIR="$mismatch_tmp_dir" \
  support/scripts/release/commit-manifests.sh >"$tmp_dir/release-commit-image-mismatch.out" 2>&1; then
  echo "[ci] expected release manifest commit to reject image mismatch" >&2
  exit 1
fi
grep -Fq "release manifest pins do not match expected images" "$tmp_dir/release-commit-image-mismatch.out"
if find "$mismatch_tmp_dir" -type f | grep -q .; then
  echo "[ci] expected release manifest commit to clean temporary files after mismatch" >&2
  exit 1
fi

echo "[ci] release manifest commit rejects invalid release version"
if RELEASE_VERSION=not-a-release support/scripts/release/commit-manifests.sh >"$tmp_dir/release-commit-invalid-version.out" 2>&1; then
  echo "[ci] expected release manifest commit to reject invalid release version" >&2
  exit 1
fi
grep -Fq "RELEASE_VERSION must match vX.Y.Z-mvp.N" "$tmp_dir/release-commit-invalid-version.out"

echo "[ci] release manifest commit rejects unexpected dirty files"
printf '\nrelease manifest commit guard test\n' >> support/docs/release-versioning.ko.md
if RELEASE_VERSION=v0.1.0-mvp.999 support/scripts/release/commit-manifests.sh >"$tmp_dir/release-commit-unexpected.out" 2>&1; then
  echo "[ci] expected release manifest commit to reject unexpected dirty files" >&2
  exit 1
fi
grep -Fq "unexpected dirty files outside release manifest set" "$tmp_dir/release-commit-unexpected.out"
git checkout -- support/docs/release-versioning.ko.md

echo "[ci] release gate rejects non-release changes after image source"
printf '\nrelease source mismatch test\n' >> README.md
git add README.md
git commit -qm "change non-release file after image source"

if make release-preflight \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  RUN_CHECKS=0 \
  RUN_SLOW_CHECKS=0 \
  RUN_IMAGE_BUILD=0 \
  >"$tmp_dir/preflight-source-mismatch.out" 2>&1; then
  echo "[ci] expected release-preflight to reject non-release changes after image source" >&2
  exit 1
fi
grep -Fq "non-release files changed after image source commit" "$tmp_dir/preflight-source-mismatch.out"

if make release-gate \
  RELEASE_VERSION=v0.1.0-mvp.999 \
  AGENT_IMAGE="$agent_image" \
  SERVER_IMAGE="$server_image" \
  >"$tmp_dir/gate-source-mismatch.out" 2>&1; then
  echo "[ci] expected release-gate to reject non-release changes after image source" >&2
  exit 1
fi
grep -Fq "non-release files changed after image source commit" "$tmp_dir/gate-source-mismatch.out"

status_source_mismatch_out="$tmp_dir/status-source-mismatch.out"
make release-status RELEASE_VERSION=v0.1.0-mvp.999 >"$status_source_mismatch_out"
grep -Fq "post_image_source_changes_release_only: no" "$status_source_mismatch_out"
grep -Fq "source_lineage_ready: no" "$status_source_mismatch_out"
grep -Fq "manifest_alignment_ready: yes" "$status_source_mismatch_out"
grep -Fq "live_alignment_ready: yes" "$status_source_mismatch_out"
grep -Fq "local_release_status_ready: no" "$status_source_mismatch_out"
grep -Fq "non-release files changed after the expected image source commit" "$status_source_mismatch_out"
grep -Fq "non_release_changes_after_image_source:" "$status_source_mismatch_out"
grep -Fq -- "- README.md" "$status_source_mismatch_out"

echo "[ci] release scripts PASS"
