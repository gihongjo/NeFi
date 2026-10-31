#!/usr/bin/env python3
"""Fail closed when an effective DaemonSet patch broadens a one-node canary."""

import argparse
import json
from pathlib import Path
import sys


def validate_scope(patch, effective, container_name, node_name, pods=None):
    if not node_name or effective.get("kind") != "DaemonSet":
        raise ValueError("expected one selected node and a DaemonSet response")
    requested = patch["spec"]["template"]["spec"]
    actual = effective["spec"]["template"]["spec"]
    selector = requested.get("nodeSelector")
    if not isinstance(selector, dict) or selector.get("nefi-agent") != "enabled" or "$patch" in selector:
        raise ValueError("canary patch must explicitly select nefi-agent=enabled without map directives")
    if actual.get("nodeSelector") != selector:
        raise ValueError("effective nodeSelector differs from the requested canary scope")
    expected = next(c for c in requested["containers"] if c["name"] == container_name)
    container = next(c for c in actual["containers"] if c["name"] == container_name)
    for field in ("image", "args"):
        if field in expected and container.get(field) != expected[field]:
            raise ValueError(f"effective agent {field} differs from the requested patch")
    if pods is None:
        return

    status = effective["status"]
    if status.get("observedGeneration") != effective["metadata"]["generation"]:
        raise ValueError("DaemonSet status does not reflect its current generation")
    for field in ("desiredNumberScheduled", "currentNumberScheduled", "updatedNumberScheduled", "numberReady"):
        if type(status.get(field)) is not int or status[field] != 1:
            raise ValueError(f"canary requires {field}=1")
    if status.get("numberMisscheduled", 0) != 0:
        raise ValueError("DaemonSet has misscheduled Pods")
    if not isinstance(pods.get("items"), list):
        raise ValueError("expected a Kubernetes Pod list")
    for pod in pods["items"]:
        if pod.get("spec", {}).get("nodeName") != node_name and any(
            c.get("name") == container_name and c.get("image") == expected["image"]
            for c in pod.get("spec", {}).get("containers", [])
        ):
            raise ValueError("candidate agent image is also present outside the canary node")
    active = [pod for pod in pods["items"] if not pod.get("metadata", {}).get("deletionTimestamp")]
    if len(active) != 1:
        raise ValueError(f"expected exactly one non-terminating agent Pod, got {len(active)}")
    pod = active[0]
    if pod["spec"].get("nodeName") != node_name:
        raise ValueError("agent Pod is not on the selected canary node")
    if not any(
        owner.get("kind") == "DaemonSet" and owner.get("uid") == effective["metadata"]["uid"]
        and owner.get("controller") is True
        for owner in pod["metadata"].get("ownerReferences", [])
    ):
        raise ValueError("agent Pod is not controlled by the expected DaemonSet")
    pod_container = next(c for c in pod["spec"]["containers"] if c["name"] == container_name)
    if pod_container["image"] != expected["image"]:
        raise ValueError("agent Pod does not use the requested image")
    pod_status = pod.get("status") or {}
    if pod_status.get("phase") != "Running" or not any(
        condition.get("type") == "Ready" and condition.get("status") == "True"
        for condition in pod_status.get("conditions", [])
    ):
        raise ValueError("agent Pod is not Running and Ready")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--patch", required=True)
    parser.add_argument("--effective", required=True)
    parser.add_argument("--container", required=True)
    parser.add_argument("--node", required=True)
    parser.add_argument("--pods")
    args = parser.parse_args()
    try:
        patch = json.loads(Path(args.patch).read_text())
        effective = json.loads(Path(args.effective).read_text())
        pods = json.loads(Path(args.pods).read_text()) if args.pods else None
        if args.pods and not isinstance(pods, dict):
            raise ValueError("rollout evidence must contain a Pod list")
        validate_scope(patch, effective, args.container, args.node, pods)
    except (ValueError, KeyError, TypeError, AttributeError, StopIteration, OSError) as error:
        print(f"[canary-scope] FAIL: {error}", file=sys.stderr)
        return 1
    print(f"[canary-scope] PASS: {'rollout' if args.pods else 'server dry-run'} scope node={args.node}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
