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
  if ! rendered="$("$kubectl" kustomize deploy/overlays/prod 2>/dev/null)"; then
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
