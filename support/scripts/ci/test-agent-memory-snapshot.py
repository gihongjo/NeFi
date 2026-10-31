#!/usr/bin/env python3
"""Read-only memory diagnostics must identify the container and retain no raw logs."""

import importlib.util
import io
import json
from pathlib import Path
import subprocess
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("memory_snapshot", ROOT / "support/scripts/k8s-agent-memory-snapshot.py")
MEMORY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MEMORY)
CID = "a" * 64
CGROUP = f"/kubepods.slice/pod-example/cri-containerd-{CID}.scope"
LOG = "2026-10-20T01:00:00.000Z 2026/10/20 01:00:00 [memory] heap_alloc_bytes=4096 sys_bytes=16384 heap_released_bytes=2048 go_limit_bytes=187904780 goroutines=20\n"


def pod():
    return {
        "kind": "Pod", "metadata": {"name": "nefi-agent-example", "namespace": "nefi", "uid": "pod-uid", "labels": {"app": "nefi-agent"}},
        "spec": {"nodeName": "node-1", "containers": [{"name": "nefi-agent", "image": "agent:source",
            "volumeMounts": [{"name": "cgroup", "mountPath": MEMORY.HOST_ROOT, "readOnly": True}]}],
            "volumes": [{"name": "cgroup", "hostPath": {"path": "/sys/fs/cgroup"}}]},
        "status": {"phase": "Running", "containerStatuses": [{"name": "nefi-agent", "containerID": "containerd://"+CID,
            "restartCount": 0, "ready": True, "state": {"running": {}}}]},
    }


def fake_api(version=1, *, after=None, missing=(), logs=LOG, overrides=None):
    commands = []
    gets = 0

    def run(command, **kwargs):
        nonlocal gets
        commands.append(command)
        args = command[4:]
        if args[0] == "get":
            gets += 1
            data = json.dumps(after if gets == 2 and after is not None else pod())
        elif args[0] == "logs":
            data = logs
        elif args[0] == "exec" and args[4:6] == ["--", "cat"]:
            path = args[6]
            if path == "/proc/self/cgroup":
                data = f"5:memory:{CGROUP}\n0::/unified\n" if version == 1 else f"0::{CGROUP}\n"
            else:
                directory = MEMORY.HOST_ROOT + ("/memory" if version == 1 else "") + CGROUP + "/"
                if not path.startswith(directory):
                    raise AssertionError("unexpected or unbound cgroup read")
                filename = path[len(directory):]
                if filename in missing:
                    return subprocess.CompletedProcess(command, 1, "", "private-auth-error")
                data = {
                    "memory.usage_in_bytes": "96129024\n", "memory.limit_in_bytes": "268435456\n",
                    "memory.kmem.usage_in_bytes": "84385792\n", "memory.failcnt": "0\n",
                    "memory.stat": "rss 11497472\ncache 0\nanon 11497472\nfile 0\nkernel 84385792\nprivate_key 1\n",
                    "memory.current": "96129024\n", "memory.max": "max\n",
                    "memory.events": "low 0\nhigh 0\nmax 2\noom 0\noom_kill 0\nprivate_key 1\n",
                }[filename]
                data = (overrides or {}).get(filename, data)
        else:
            raise AssertionError("non-read-only or unexpected kubectl command")
        return subprocess.CompletedProcess(command, 0, data, "")
    return run, commands


class MemorySnapshotTest(unittest.TestCase):
    def test_container_bound_paths_and_hybrid_preference(self):
        version, path = MEMORY.memory_cgroup(f"0::/\n5:cpu,memory:{CGROUP}\n", "containerd://"+CID)
        self.assertEqual(version, 1)
        self.assertEqual(path, MEMORY.HOST_ROOT+"/memory"+CGROUP)
        for leaf in (CID, f"docker-{CID}.scope", f"crio-{CID}.scope", f"cri-containerd-{CID}.scope"):
            version, path = MEMORY.memory_cgroup(f"0::/kubepods/{leaf}\n", "containerd://"+CID)
            self.assertEqual(version, 2)
            self.assertTrue(path.endswith("/"+leaf))

    def test_root_relative_wrong_container_and_ambiguous_paths_rejected(self):
        for text in ("0::/\n", "0::relative\n", f"0::/../{CID}\n", f"0::/./{CID}\n", f"0:://{CID}\n",
                     f"0::/kubepods/{'b'*64}\n", "0::/kubepods/pod-uid\n", "invalid\n",
                     f"5:memory:{CGROUP}\n6:memory:{CGROUP}\n", f"0::{CGROUP} (deleted)\n"):
            with self.subTest(text=text), self.assertRaises(ValueError):
                MEMORY.memory_cgroup(text, "containerd://"+CID)

    def test_v1_snapshot_preserves_kernel_charge_and_does_not_derive_non_go(self):
        run, commands = fake_api()
        with patch.object(MEMORY.subprocess, "run", run):
            result = MEMORY.collect("kubectl", "nefi", "nefi-agent-example")
        self.assertTrue(result["non_atomic"])
        self.assertEqual(result["cgroup"]["kernel_bytes"], 84385792)
        self.assertEqual(result["cgroup"]["current_bytes"], 96129024)
        self.assertEqual(result["cgroup"]["limit_bytes"], 268435456)
        self.assertEqual(result["go_runtime"]["sample"]["managed_bytes"], 14336)
        self.assertNotIn("private", json.dumps(result))
        self.assertTrue(all(command[4] in {"get", "logs", "exec"} for command in commands))
        self.assertEqual(sum(command[4] == "get" for command in commands), 2)

    def test_v2_max_and_events_are_not_treated_as_zero_or_bpf_only(self):
        run, _ = fake_api(2)
        with patch.object(MEMORY.subprocess, "run", run):
            result = MEMORY.collect("kubectl", "nefi", "nefi-agent-example")
        self.assertIsNone(result["cgroup"]["limit_bytes"])
        self.assertEqual(result["cgroup"]["events"]["max"], 2)
        self.assertEqual(result["cgroup"]["kernel_bytes"], 84385792)
        self.assertNotIn("private_key", result["cgroup"]["events"])

    def test_v2_missing_kernel_is_unknown_and_malformed_counters_fail(self):
        run, _ = fake_api(2, overrides={"memory.stat": "anon 4096\nfile 1024\n"})
        with patch.object(MEMORY.subprocess, "run", run):
            result = MEMORY.collect("kubectl", "nefi", "nefi-agent-example")
        self.assertIsNone(result["cgroup"]["kernel_bytes"])
        self.assertIn("memory.stat:kernel", result["cgroup"]["missing_optional"])
        for version, filename in ((1, "memory.usage_in_bytes"), (1, "memory.kmem.usage_in_bytes"), (2, "memory.current"), (2, "memory.max"), (2, "memory.events")):
            run, _ = fake_api(version, overrides={filename: "invalid"})
            with self.subTest(filename=filename), patch.object(MEMORY.subprocess, "run", run), self.assertRaises(ValueError):
                MEMORY.collect("kubectl", "nefi", "nefi-agent-example")

    def test_missing_optional_and_old_binary_logs_are_explicitly_unknown(self):
        run, _ = fake_api(missing={"memory.kmem.usage_in_bytes", "memory.failcnt"}, logs="old binary without Go memory logs\n")
        with patch.object(MEMORY.subprocess, "run", run):
            result = MEMORY.collect("kubectl", "nefi", "nefi-agent-example")
        self.assertIsNone(result["cgroup"]["kernel_bytes"])
        self.assertIsNone(result["cgroup"]["events"]["failcnt"])
        self.assertEqual(len(result["cgroup"]["missing_optional"]), 2)
        self.assertEqual(result["go_runtime"], {"available": False, "sample": None})
        self.assertNotIn("private-auth-error", json.dumps(result))

    def test_pod_replacement_restart_or_image_change_rejected(self):
        for field in ("uid", "restart", "container", "image", "ready"):
            after = pod()
            if field == "uid":
                after["metadata"]["uid"] = "new-uid"
            elif field == "image":
                after["spec"]["containers"][0]["image"] = "agent:other"
            else:
                state = after["status"]["containerStatuses"][0]
                state.update({"restartCount": 1} if field == "restart" else {"ready": False} if field == "ready" else {"containerID": "containerd://"+"b"*64})
            run, _ = fake_api(after=after)
            with self.subTest(field=field), patch.object(MEMORY.subprocess, "run", run), self.assertRaises(ValueError):
                MEMORY.collect("kubectl", "nefi", "nefi-agent-example")

    def test_wrong_target_and_unsafe_mount_rejected(self):
        for change in ("label", "uid", "mount", "writable", "subpath", "terminating"):
            value = pod()
            if change == "label":
                value["metadata"]["labels"]["app"] = "calico-node"
            elif change == "uid":
                value["metadata"]["uid"] = ""
            elif change == "mount":
                value["spec"]["volumes"][0]["hostPath"]["path"] = "/"
            elif change == "writable":
                value["spec"]["containers"][0]["volumeMounts"][0]["readOnly"] = False
            elif change == "subpath":
                value["spec"]["containers"][0]["volumeMounts"][0]["subPath"] = "other"
            else:
                value["metadata"]["deletionTimestamp"] = "2026-10-20T01:00:00Z"
            with self.subTest(change=change), self.assertRaises(ValueError):
                MEMORY.agent_identity(value)

    def test_invalid_counters_never_become_zero(self):
        for value in ("", "-1", "NaN", "1.5", "one", "1\n2", str(1 << 64)):
            with self.subTest(value=value), self.assertRaises(ValueError):
                MEMORY.unsigned(value)
        for value in ("", "rss -1", "rss 1\nrss 2", "rss", "rss 1 extra"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                MEMORY.counters(value)

    def test_go_sample_uses_timestamp_and_only_known_numeric_fields(self):
        older = LOG.replace("01:00:00.000Z", "00:00:00.000Z").replace("sys_bytes=16384", "sys_bytes=8192")
        result = MEMORY.go_sample(LOG+older+"private-payload\n")
        self.assertEqual(result["sample"]["managed_bytes"], 14336)
        for invalid in (LOG.replace("sys_bytes=16384", "sys_bytes=1"), LOG.replace("sys_bytes=16384", "sys_bytes=NaN"),
                        LOG.replace("goroutines=20", "private=20"), LOG.replace("2026-10-20T01:00:00.000Z", "bad-timestamp")):
            with self.subTest(invalid=invalid):
                self.assertFalse(MEMORY.go_sample(invalid)["available"])

    def test_api_failure_timeout_and_excess_output_fail_closed(self):
        for response in (subprocess.CompletedProcess([], 1, "", "private-auth-error"),
                         subprocess.TimeoutExpired(["kubectl"], 20),
                         subprocess.CompletedProcess([], 0, "x"*(MEMORY.MAX_OUTPUT+1), "")):
            with self.subTest(response=type(response).__name__):
                options = {"side_effect": response} if isinstance(response, Exception) else {"return_value": response}
                with patch.object(MEMORY.subprocess, "run", **options), self.assertRaises((ValueError, RuntimeError, subprocess.TimeoutExpired)):
                    MEMORY.collect("kubectl", "nefi", "nefi-agent-example")

    def test_cli_failure_never_emits_snapshot_or_private_kubectl_output(self):
        failed = subprocess.CompletedProcess([], 1, "private-payload", "private-auth-error")
        out, err = io.StringIO(), io.StringIO()
        with patch.object(MEMORY.sys, "argv", ["snapshot", "--pod", "nefi-agent-example"]), \
             patch.object(MEMORY.subprocess, "run", return_value=failed), \
             patch.object(MEMORY.sys, "stdout", out), patch.object(MEMORY.sys, "stderr", err):
            self.assertEqual(MEMORY.main(), 1)
        self.assertEqual(out.getvalue(), "")
        self.assertIn("FAIL", err.getvalue())
        self.assertNotIn("private-", err.getvalue())


if __name__ == "__main__":
    unittest.main()
