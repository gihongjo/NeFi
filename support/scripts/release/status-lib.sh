#!/usr/bin/env bash

release_worktree_state() {
  if ! git diff --quiet || ! git diff --cached --quiet || [[ -n "$(git status --short)" ]]; then
    echo "dirty"
    return 0
  fi
  echo "clean"
}

release_extract_rendered_image() {
  local kubectl="$1"
  local component="$2"
  local rendered

  if ! command -v "$kubectl" >/dev/null 2>&1; then
    return 0
  fi
  if ! rendered="$("$kubectl" kustomize support/deploy/overlays/prod 2>/dev/null)"; then
    return 0
  fi

  awk -v component="$component" '
    $1 == "image:" {
      image = $2
      sub(/^.*\//, "", image)
      if (image ~ ("^" component ":")) {
        print $2
        exit
      }
    }
  ' <<<"$rendered"
}

release_live_deployment_image() {
  local kubectl="$1"
  local namespace="$2"
  local deployment="$3"
  local container="$4"

  if ! command -v "$kubectl" >/dev/null 2>&1; then
    return 0
  fi
  "$kubectl" -n "$namespace" get "deployment/${deployment}" \
    -o "jsonpath={.spec.template.spec.containers[?(@.name==\"${container}\")].image}{\"\\n\"}" 2>/dev/null || true
}

release_live_daemonset_image() {
  local kubectl="$1"
  local namespace="$2"
  local daemonset="$3"
  local container="$4"

  if ! command -v "$kubectl" >/dev/null 2>&1; then
    return 0
  fi
  "$kubectl" -n "$namespace" get "daemonset/${daemonset}" \
    -o "jsonpath={.spec.template.spec.containers[?(@.name==\"${container}\")].image}{\"\\n\"}" 2>/dev/null || true
}

release_match_state() {
  local expected="$1"
  local actual="$2"

  if [[ -z "$expected" || -z "$actual" ]]; then
    echo "unknown"
    return 0
  fi
  if [[ "$expected" == "$actual" ]]; then
    echo "yes"
    return 0
  fi
  echo "no"
}

release_image_source_sha() {
  local image="$1"
  local tag

  [[ -n "$image" ]] || return 0
  [[ "$image" != *@* ]] || return 0
  tag="${image##*:}"
  if [[ "$tag" =~ -([0-9a-f]{7,40})$ ]]; then
    echo "${BASH_REMATCH[1]}"
  fi
}

release_git_commit_for_sha() {
  local sha="$1"

  [[ -n "$sha" ]] || return 0
  git rev-parse --verify --quiet "${sha}^{commit}" 2>/dev/null || true
}

release_ancestor_state() {
  local ancestor="$1"
  local descendant="$2"

  if [[ -z "$ancestor" || -z "$descendant" ]]; then
    echo "unknown"
    return 0
  fi
  if git merge-base --is-ancestor "$ancestor" "$descendant"; then
    echo "yes"
    return 0
  fi
  echo "no"
}

release_is_release_only_path() {
  local path="$1"

  case "$path" in
    support/deploy/*|support/docs/release-*.md|support/docs/release-*.ko.md)
      return 0
      ;;
  esac
  return 1
}

release_non_release_changes_since() {
  local source_commit="$1"
  local target_commit="$2"
  local path

  [[ -n "$source_commit" && -n "$target_commit" ]] || return 0
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    if ! release_is_release_only_path "$path"; then
      printf '%s\n' "$path"
    fi
  done < <(git diff --name-only "${source_commit}..${target_commit}")
}

release_require_image_source_lineage() {
  local agent_image="$1"
  local server_image="$2"
  local target_commit="$3"
  local log_prefix="${4:-release-lineage}"
  local agent_source_sha
  local server_source_sha
  local image_source_commit
  local non_release_changes

  agent_source_sha="$(release_image_source_sha "$agent_image")"
  server_source_sha="$(release_image_source_sha "$server_image")"

  if [[ -z "$agent_source_sha" ]]; then
    echo "[${log_prefix}] agent image source sha is missing: ${agent_image}" >&2
    return 1
  fi
  if [[ -z "$server_source_sha" ]]; then
    echo "[${log_prefix}] server image source sha is missing: ${server_image}" >&2
    return 1
  fi
  if [[ "$agent_source_sha" != "$server_source_sha" ]]; then
    echo "[${log_prefix}] agent/server image source sha differ: agent=${agent_source_sha}, server=${server_source_sha}" >&2
    return 1
  fi

  image_source_commit="$(release_git_commit_for_sha "$agent_source_sha")"
  if [[ -z "$image_source_commit" ]]; then
    echo "[${log_prefix}] image source sha does not resolve to a git commit: ${agent_source_sha}" >&2
    return 1
  fi
  if ! git merge-base --is-ancestor "$image_source_commit" "$target_commit"; then
    echo "[${log_prefix}] image source commit is not an ancestor of the release manifest commit: ${agent_source_sha}" >&2
    return 1
  fi

  non_release_changes="$(release_non_release_changes_since "$image_source_commit" "$target_commit")"
  if [[ -n "$non_release_changes" ]]; then
    echo "[${log_prefix}] non-release files changed after image source commit ${agent_source_sha}: ${non_release_changes//$'\n'/, }" >&2
    return 1
  fi

  echo "$image_source_commit"
}

release_only_changes_state() {
  local source_commit="$1"
  local target_commit="$2"
  local non_release

  if [[ -z "$source_commit" || -z "$target_commit" ]]; then
    echo "unknown"
    return 0
  fi
  non_release="$(release_non_release_changes_since "$source_commit" "$target_commit")"
  if [[ -n "$non_release" ]]; then
    echo "no"
    return 0
  fi
  echo "yes"
}

release_source_lineage_ready() {
  local agent_source_sha="$1"
  local server_source_sha="$2"
  local image_source_sha_match="$3"
  local image_source_commit="$4"
  local image_source_is_release_ancestor="$5"
  local post_image_source_changes_release_only="$6"

  if [[ -n "$agent_source_sha" && -n "$server_source_sha" &&
        "$image_source_sha_match" == "yes" &&
        -n "$image_source_commit" &&
        "$image_source_is_release_ancestor" == "yes" &&
        "$post_image_source_changes_release_only" == "yes" ]]; then
    echo "yes"
    return 0
  fi
  echo "no"
}

release_pair_alignment_ready() {
  local first_match="$1"
  local second_match="$2"

  if [[ "$first_match" == "yes" && "$second_match" == "yes" ]]; then
    echo "yes"
    return 0
  fi
  echo "no"
}

release_readiness_blockers() {
  local release_version="$1"
  local worktree_state="$2"
  local expected_agent_image="$3"
  local expected_server_image="$4"
  local agent_image_source_sha="$5"
  local server_image_source_sha="$6"
  local image_source_sha_match="$7"
  local image_source_commit="$8"
  local image_source_is_release_ancestor="$9"
  local post_image_source_changes_release_only="${10}"
  local manifest_agent_match="${11}"
  local manifest_server_match="${12}"
  local live_agent_match="${13}"
  local live_server_match="${14}"

  [[ -n "$release_version" ]] || printf '%s\n' "release_version is missing"
  [[ "$worktree_state" == "clean" ]] || printf '%s\n' "worktree is dirty"
  [[ -n "$expected_agent_image" ]] || printf '%s\n' "expected agent image is missing"
  [[ -n "$expected_server_image" ]] || printf '%s\n' "expected server image is missing"
  [[ -n "$agent_image_source_sha" ]] || printf '%s\n' "expected agent image source sha is missing"
  [[ -n "$server_image_source_sha" ]] || printf '%s\n' "expected server image source sha is missing"
  [[ "$image_source_sha_match" == "yes" ]] || printf '%s\n' "agent/server image source sha differ"
  [[ -n "$image_source_commit" ]] || printf '%s\n' "expected image source sha does not resolve to a git commit"
  [[ "$image_source_is_release_ancestor" == "yes" ]] || printf '%s\n' "expected image source commit is not an ancestor of the release manifest commit"
  [[ "$post_image_source_changes_release_only" == "yes" ]] || printf '%s\n' "non-release files changed after the expected image source commit"
  [[ "$manifest_agent_match" == "yes" ]] || printf '%s\n' "prod manifest agent image does not match expected image"
  [[ "$manifest_server_match" == "yes" ]] || printf '%s\n' "prod manifest server image does not match expected image"
  [[ "$live_agent_match" == "yes" ]] || printf '%s\n' "live agent image does not match expected image"
  [[ "$live_server_match" == "yes" ]] || printf '%s\n' "live server image does not match expected image"
}
