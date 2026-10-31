#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

LOG_PREFIX="${LOG_PREFIX:-release-tag-check}"
GIT_REMOTE="${GIT_REMOTE:-origin}"
CHECK_REMOTE_TAGS="${CHECK_REMOTE_TAGS:-1}"
REMOTE_TAG_CHECK_TIMEOUT_SECONDS="${REMOTE_TAG_CHECK_TIMEOUT_SECONDS:-15}"
RELEASE_VERSION="${RELEASE_VERSION:-}"

fail() {
  echo "[${LOG_PREFIX}] $*" >&2
  exit 1
}

info() {
  echo "[${LOG_PREFIX}] $*"
}

require_bool() {
  local name="$1"
  local value="$2"
  case "$value" in
    0|1) ;;
    *) fail "${name} must be 0 or 1, got: ${value}" ;;
  esac
}

require_positive_int() {
  local name="$1"
  local value="$2"
  [[ "$value" =~ ^[1-9][0-9]*$ ]] || fail "${name} must be a positive integer, got: ${value}"
}

run_git_ls_remote_tag() {
  local remote_url="$1"
  local target="$2"
  local output_file timeout_file pid watcher rc

  output_file="$(mktemp)"
  timeout_file="$(mktemp)"
  rm -f "$timeout_file"

  (
    if [[ -z "${GIT_SSH_COMMAND:-}" && ( "$remote_url" == git@* || "$remote_url" == ssh://* ) ]]; then
      GIT_TERMINAL_PROMPT=0 \
      GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=10 -o NumberOfPasswordPrompts=0" \
        git ls-remote --tags --exit-code "$target" "refs/tags/${RELEASE_VERSION}"
    else
      GIT_TERMINAL_PROMPT=0 \
        git ls-remote --tags --exit-code "$target" "refs/tags/${RELEASE_VERSION}"
    fi
  ) >"$output_file" 2>&1 &
  pid=$!

  (
    sleep "$REMOTE_TAG_CHECK_TIMEOUT_SECONDS"
    if kill -0 "$pid" 2>/dev/null; then
      printf 'timeout\n' >"$timeout_file"
      if command -v pkill >/dev/null 2>&1; then
        pkill -TERM -P "$pid" 2>/dev/null || true
      fi
      kill -TERM "$pid" 2>/dev/null || true
      sleep 1
      if command -v pkill >/dev/null 2>&1; then
        pkill -KILL -P "$pid" 2>/dev/null || true
      fi
      kill -KILL "$pid" 2>/dev/null || true
    fi
  ) >/dev/null 2>&1 &
  watcher=$!

  set +e
  wait "$pid" 2>/dev/null
  rc=$?
  set -e

  if command -v pkill >/dev/null 2>&1; then
    pkill -TERM -P "$watcher" 2>/dev/null || true
  fi
  kill "$watcher" 2>/dev/null || true
  wait "$watcher" 2>/dev/null || true

  if [[ -s "$timeout_file" ]]; then
    sed '/^Terminated: [0-9][0-9]*$/d' "$output_file"
    echo "remote tag check timed out after ${REMOTE_TAG_CHECK_TIMEOUT_SECONDS}s" >&2
    rc=124
  else
    cat "$output_file"
  fi

  rm -f "$output_file" "$timeout_file"
  return "$rc"
}

github_https_url_for_remote() {
  local remote_url="$1"
  case "$remote_url" in
    git@github.com:*)
      printf 'https://github.com/%s\n' "${remote_url#git@github.com:}"
      ;;
    ssh://git@github.com/*)
      printf 'https://github.com/%s\n' "${remote_url#ssh://git@github.com/}"
      ;;
    *)
      return 1
      ;;
  esac
}

require_remote_tag_absent() {
  if [[ "$CHECK_REMOTE_TAGS" == "0" ]]; then
    info "skipping remote tag check because CHECK_REMOTE_TAGS=0"
    return 0
  fi

  local remote_url tag_target output rc
  remote_url="$(git remote get-url "$GIT_REMOTE" 2>/dev/null)" || fail "git remote not found for tag check: ${GIT_REMOTE}"
  tag_target="$GIT_REMOTE"
  if tag_target="$(github_https_url_for_remote "$remote_url")"; then
    remote_url="$tag_target"
  else
    tag_target="$GIT_REMOTE"
  fi

  set +e
  output="$(run_git_ls_remote_tag "$remote_url" "$tag_target" 2>&1)"
  rc=$?
  set -e

  case "$rc" in
    0) fail "remote git tag already exists on ${GIT_REMOTE}: ${RELEASE_VERSION}" ;;
    2) return 0 ;;
    124) fail "$output" ;;
    *) fail "failed to check remote git tag on ${GIT_REMOTE}: ${output}" ;;
  esac
}

require_release_version() {
  [[ -n "$RELEASE_VERSION" ]] || fail "RELEASE_VERSION is required, for example v0.1.0-mvp.1"
  [[ "$RELEASE_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+-mvp\.[0-9]+$ ]] || \
    fail "RELEASE_VERSION must match vX.Y.Z-mvp.N, got: ${RELEASE_VERSION}"
  if git rev-parse -q --verify "refs/tags/${RELEASE_VERSION}" >/dev/null; then
    fail "git tag already exists: ${RELEASE_VERSION}"
  fi
  require_remote_tag_absent
}

require_bool "CHECK_REMOTE_TAGS" "$CHECK_REMOTE_TAGS"
require_positive_int "REMOTE_TAG_CHECK_TIMEOUT_SECONDS" "$REMOTE_TAG_CHECK_TIMEOUT_SECONDS"
require_release_version
