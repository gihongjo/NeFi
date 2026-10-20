#!/usr/bin/env python3
"""Read one agent container's cgroup counters and optional Go memory log sample."""

import argparse
from datetime import datetime, timezone
import json
from pathlib import PurePosixPath
import re
import subprocess
import sys


HOST_ROOT = "/host/sys/fs/cgroup"
CONTAINER = "nefi-agent"
MAX_OUTPUT = 1 << 20
GO_FIELDS = {
    "heap_alloc_bytes", "heap_inuse_bytes", "heap_idle_bytes", "heap_released_bytes",
    "stack_inuse_bytes", "sys_bytes", "next_gc_bytes", "num_gc", "goroutines", "go_limit_bytes",
}


def unsigned(text):
    value = text.strip()
    if not re.fullmatch(r"[0-9]+", value):
        raise ValueError("memory counter must be an unsigned integer")
    number = int(value)
    if number > (1 << 64) - 1:
        raise ValueError("memory counter exceeds uint64")
    return number


def counters(text):
    values = {}
    for line in text.splitlines():
        fields = line.split()
        if len(fields) != 2 or fields[0] in values:
            raise ValueError("invalid or duplicate memory counter")
        values[fields[0]] = unsigned(fields[1])
    if not values:
        raise ValueError("empty memory counter file")
    return values


def agent_identity(pod):
    meta, spec, status = pod["metadata"], pod["spec"], pod["status"]
    if pod.get("kind") != "Pod" or meta.get("labels", {}).get("app") != CONTAINER:
        raise ValueError("target must be a nefi-agent Pod")
    if meta.get("deletionTimestamp") or status.get("phase") != "Running":
        raise ValueError("agent Pod is not a stable Running target")
    container = next(c for c in spec["containers"] if c["name"] == CONTAINER)
    state = next(c for c in status["containerStatuses"] if c["name"] == CONTAINER)
    identifier = state.get("containerID", "")
    if not re.fullmatch(r"(?:containerd|docker|cri-o)://[a-f0-9]{64}", identifier):
        raise ValueError("agent container ID is missing or unsupported")
    if state.get("ready") is not True or not isinstance(state.get("state", {}).get("running"), dict):
        raise ValueError("agent container is not Running and Ready")
    restarts = state.get("restartCount")
    if type(restarts) is not int or restarts < 0:
        raise ValueError("agent restart count is missing or invalid")
    mount = next(m for m in container["volumeMounts"] if m["mountPath"] == HOST_ROOT)
    volume = next(v for v in spec["volumes"] if v["name"] == mount["name"])
    if mount.get("readOnly") is not True or volume.get("hostPath", {}).get("path") != "/sys/fs/cgroup" or mount.get("subPath") or mount.get("subPathExpr"):
        raise ValueError("expected read-only host cgroup mount is not present")
    result = {
        "namespace": meta["namespace"], "pod": meta["name"], "uid": meta["uid"],
        "node": spec["nodeName"], "container_id": identifier, "image": container["image"],
        "restart_count": restarts,
    }
    if any(not isinstance(value, str) or not value for key, value in result.items() if key != "restart_count"):
        raise ValueError("agent Pod identity is incomplete")
    return result


def memory_cgroup(text, identifier):
    entries = []
    for line in text.splitlines():
        fields = line.split(":", 2)
        if len(fields) != 3:
            raise ValueError("invalid process cgroup entry")
        hierarchy, controllers, path = fields
        if "memory" in controllers.split(","):
            entries.append((1, path))
        elif hierarchy == "0" and controllers == "":
            entries.append((2, path))
    legacy = [entry for entry in entries if entry[0] == 1]
    selected = legacy or entries
    if len(selected) != 1:
        raise ValueError("memory cgroup is missing or ambiguous")
    version, path = selected[0]
    if not re.fullmatch(r"/[A-Za-z0-9_./-]+", path) or any(part in ("", ".", "..") for part in path.split("/")[1:]):
        raise ValueError("memory cgroup path is not a supported absolute container path")
    container_id = identifier.split("://", 1)[1]
    leaf = PurePosixPath(path).name
    if leaf not in {container_id, f"cri-containerd-{container_id}.scope", f"docker-{container_id}.scope", f"crio-{container_id}.scope"}:
        raise ValueError("memory cgroup does not identify the selected container; refusing node/Pod totals")
    root = PurePosixPath(HOST_ROOT) / ("memory" if version == 1 else "")
    return version, str(root / path.lstrip("/"))


def go_sample(text):
    latest = None
    for line in text.splitlines():
        if " [memory] heap_alloc_bytes=" not in line:
            continue
        timestamp, _, _ = line.partition(" ")
        try:
            parsed_time = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
            if parsed_time.tzinfo is None:
                continue
            fields = line.split(" [memory] ", 1)[1].split()
            values = {}
            for field in fields:
                name, value = field.split("=", 1)
                if name not in GO_FIELDS or name in values:
                    raise ValueError("invalid memory log fields")
                values[name] = unsigned(value)
            if not {"sys_bytes", "heap_released_bytes", "heap_alloc_bytes", "go_limit_bytes", "goroutines"} <= values.keys():
                continue
            managed = values["sys_bytes"] - values["heap_released_bytes"]
            if managed < 0:
                continue
        except (ValueError, OverflowError):
            continue
        if latest is None or parsed_time > datetime.fromisoformat(latest["sampled_at"]):
            latest = {"sampled_at": parsed_time.isoformat(), "managed_bytes": managed, "reported": values}
    return {"available": latest is not None, "sample": latest}


def collect(kubectl, namespace, name):
    started_at = datetime.now(timezone.utc).isoformat()
    command = [kubectl, "--request-timeout=15s", "-n", namespace]

    def run(*args):
        result = subprocess.run(command + list(args), capture_output=True, text=True, timeout=20)
        if result.returncode != 0:
            # Do not echo kubectl output: auth plugins and logs can contain secrets.
            raise RuntimeError(f"kubectl {args[0]} failed (exit {result.returncode})")
        if len(result.stdout) > MAX_OUTPUT:
            raise ValueError("diagnostic response exceeds size limit")
        return result.stdout

    def pod():
        value = json.loads(run("get", "pod", name, "-o", "json"))
        identity = agent_identity(value)
        if identity["namespace"] != namespace or identity["pod"] != name:
            raise ValueError("API response is not the requested Pod")
        return identity

    def read(path):
        return run("exec", name, "-c", CONTAINER, "--", "cat", path)

    before = pod()
    version, path = memory_cgroup(read("/proc/self/cgroup"), before["container_id"])
    missing = []

    def optional(filename):
        try:
            return unsigned(read(f"{path}/{filename}"))
        except RuntimeError:
            missing.append(filename)
            return None

    if version == 1:
        usage = unsigned(read(f"{path}/memory.usage_in_bytes"))
        limit = unsigned(read(f"{path}/memory.limit_in_bytes"))
        kernel = optional("memory.kmem.usage_in_bytes")
        events = {"failcnt": optional("memory.failcnt")}
        stats = counters(read(f"{path}/memory.stat"))
        stats = {key: stats[key] for key in ("rss", "cache", "mapped_file", "swap", "total_rss", "total_cache") if key in stats}
    else:
        usage = unsigned(read(f"{path}/memory.current"))
        raw_limit = read(f"{path}/memory.max").strip()
        limit = None if raw_limit == "max" else unsigned(raw_limit)
        stats = counters(read(f"{path}/memory.stat"))
        kernel = stats.get("kernel")
        if kernel is None:
            missing.append("memory.stat:kernel")
        stats = {key: stats[key] for key in ("anon", "file", "kernel", "sock", "slab", "pagetables") if key in stats}
        all_events = counters(read(f"{path}/memory.events"))
        events = {key: all_events[key] for key in ("low", "high", "max", "oom", "oom_kill", "oom_group_kill") if key in all_events}
    try:
        runtime = go_sample(run("logs", name, "-c", CONTAINER, "--tail=200", "--since=10m", "--timestamps=true"))
    except RuntimeError:
        runtime = {"available": False, "sample": None}
    if before != pod():
        raise ValueError("agent Pod/container changed during memory snapshot")
    return {
        "schema_version": 1, "kind": "agent_memory_snapshot", "read_only": True, "non_atomic": True,
        "collection_started_at": started_at, "sampled_at": datetime.now(timezone.utc).isoformat(), "identity": before,
        "cgroup": {"version": version, "scope": "container", "current_bytes": usage, "limit_bytes": limit,
                   "limit_scope": "selected_cgroup_file", "events_scope": "hierarchical" if version == 2 else "selected_cgroup_file",
                   "kernel_bytes": kernel, "stats": stats, "events": events, "missing_optional": missing},
        "go_runtime": runtime,
    }


def kubernetes_name(value):
    if len(value) > 253 or not re.fullmatch(r"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?", value):
        raise argparse.ArgumentTypeError("expected a Kubernetes resource name")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--pod", type=kubernetes_name, required=True)
    parser.add_argument("--namespace", type=kubernetes_name, default="nefi")
    parser.add_argument("--kubectl", default="kubectl")
    args = parser.parse_args()
    try:
        result = collect(args.kubectl, args.namespace, args.pod)
    except (ValueError, KeyError, TypeError, AttributeError, StopIteration, OSError, RuntimeError, subprocess.TimeoutExpired):
        print("[agent-memory] FAIL: snapshot unavailable or identity/counter validation failed; no valid snapshot emitted", file=sys.stderr)
        return 1
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main())
