#!/usr/bin/env python3
"""Compare steady-state Pod identities and restart counters without Pod spec data."""

import argparse
import json
import sys


def required_name(value, field):
    if not isinstance(value, str) or not value or "/" in value:
        raise ValueError(f"invalid {field}")
    return value


def restart_count(value):
    if type(value) is not int or value < 0:
        raise ValueError("restartCount must be a non-negative integer")
    return value


def snapshot(payload, namespace_filter):
    if not isinstance(payload, dict) or not isinstance(payload.get("items"), list):
        raise ValueError("expected a Kubernetes Pod list")
    namespaces = {ns.strip() for ns in namespace_filter.split(",") if ns.strip()}
    pods = {}
    for item in payload["items"]:
        meta = item["metadata"]
        namespace = required_name(meta.get("namespace"), "namespace")
        if namespaces and namespace not in namespaces:
            continue
        name = required_name(meta.get("name"), "pod name")
        key = f"{namespace}/{name}"
        if key in pods:
            raise ValueError(f"duplicate Pod: {key}")
        status = item.get("status") or {}
        containers = {}
        missing_statuses = []
        for group in ("initContainerStatuses", "containerStatuses"):
            for container in status.get(group) or []:
                container_name = required_name(container.get("name"), "container name")
                container_key = f"{group}/{container_name}"
                if container_key in containers:
                    raise ValueError(f"duplicate container: {key}/{container_name}")
                containers[container_key] = restart_count(container.get("restartCount"))
        for spec_group, status_group in (("initContainers", "initContainerStatuses"), ("containers", "containerStatuses")):
            for container in item.get("spec", {}).get(spec_group) or []:
                name = required_name(container.get("name"), "container name")
                if f"{status_group}/{name}" not in containers:
                    missing_statuses.append(f"{status_group}/{name}")
        pods[key] = {
            "uid": required_name(meta.get("uid"), "Pod UID"),
            "phase": status.get("phase") or "Unknown",
            "deleting": bool(meta.get("deletionTimestamp")),
            "containers": containers,
            "missing_statuses": sorted(missing_statuses),
        }
    return {"schema_version": 1, "pods": pods}


def validate_snapshot(value):
    if not isinstance(value, dict) or type(value.get("schema_version")) is not int or value["schema_version"] != 1:
        raise ValueError("unsupported Pod snapshot schema")
    pods = value.get("pods")
    if not isinstance(pods, dict):
        raise ValueError("snapshot pods must be an object")
    for key, pod in pods.items():
        if not isinstance(key, str) or len(key.split("/")) != 2:
            raise ValueError("invalid Pod key")
        for name in key.split("/"):
            required_name(name, "Pod key")
        required_name(pod.get("uid"), "Pod UID")
        if not isinstance(pod.get("phase"), str) or type(pod.get("deleting")) is not bool:
            raise ValueError(f"invalid Pod state: {key}")
        containers = pod.get("containers")
        if not isinstance(containers, dict):
            raise ValueError(f"invalid containers: {key}")
        if not isinstance(pod.get("missing_statuses"), list):
            raise ValueError(f"invalid missing statuses: {key}")
        for name, count in containers.items():
            if not isinstance(name, str) or len(name.split("/")) != 2:
                raise ValueError(f"invalid container key: {key}")
            group, container_name = name.split("/")
            if group not in {"initContainerStatuses", "containerStatuses"}:
                raise ValueError(f"invalid container group: {key}")
            required_name(container_name, "container name")
            restart_count(count)
    return pods


def compare(before, after):
    before = validate_snapshot(before)
    after = validate_snapshot(after)
    failures = []
    if not before or not after:
        failures.append({"reason": "empty_pod_snapshot"})
    for key in sorted(before.keys() | after.keys()):
        old, new = before.get(key), after.get(key)
        if old is None or new is None:
            failures.append({"pod": key, "reason": "pod_added" if old is None else "pod_removed"})
            continue
        if old["uid"] != new["uid"]:
            failures.append({
                "pod": key, "reason": "pod_replaced", "before": old["uid"], "after": new["uid"],
            })
            continue
        if old["phase"] != new["phase"]:
            failures.append({
                "pod": key, "reason": "pod_phase_changed", "before": old["phase"], "after": new["phase"],
            })
        for phase, pod in (("before", old), ("after", new)):
            if pod["deleting"] or pod["phase"] not in {"Running", "Succeeded"} or not pod["containers"] or pod["missing_statuses"]:
                failures.append({"pod": key, "reason": "pod_not_stable", "snapshot": phase})
        old_containers, new_containers = old["containers"], new["containers"]
        for name in sorted(old_containers.keys() | new_containers.keys()):
            old_count, new_count = old_containers.get(name), new_containers.get(name)
            if old_count == new_count:
                continue
            reason = "container_added" if old_count is None else "container_removed"
            if old_count is not None and new_count is not None:
                reason = "restart_increased" if new_count > old_count else "restart_counter_reset"
            failure = {
                "container": f"{key}/{name}", "reason": reason, "before": old_count, "after": new_count,
            }
            if old_count is not None and new_count is not None:
                failure["delta"] = new_count - old_count
            failures.append(failure)
    return {
        "checked_pods": len(after),
        "checked_containers": sum(len(pod["containers"]) for pod in after.values()),
        "identity_checked": True,
        "failures": failures,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    capture = commands.add_parser("snapshot")
    capture.add_argument("--namespaces", required=True, help="Comma-separated namespaces; empty means all")
    check = commands.add_parser("compare")
    check.add_argument("before")
    check.add_argument("after")
    args = parser.parse_args()
    try:
        if args.command == "snapshot":
            result = snapshot(json.load(sys.stdin), args.namespaces)
        else:
            with open(args.before, encoding="utf-8") as source:
                before = json.load(source)
            with open(args.after, encoding="utf-8") as source:
                after = json.load(source)
            result = compare(before, after)
        print(json.dumps(result, indent=2, sort_keys=True))
        return 1 if result.get("failures") else 0
    except (ValueError, KeyError, TypeError, AttributeError, OSError) as error:
        print(f"[soak-restart] invalid evidence: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
