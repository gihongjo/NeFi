#!/usr/bin/env python3
"""Regression tests for Pod replacement and restart evidence in soak runs."""

import copy
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
HELPER = ROOT / "support/scripts/soak-restart-check.py"
SPEC = importlib.util.spec_from_file_location("soak_restart_check", HELPER)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


def pod(namespace="nefi", name="agent", uid="uid-1", count=0):
    return {
        "metadata": {"namespace": namespace, "name": name, "uid": uid},
        "spec": {"containers": [{"name": "agent", "env": [{"value": "private-fixture-value"}]}]},
        "status": {
            "phase": "Running",
            "containerStatuses": [{"name": "agent", "restartCount": count}],
        },
    }


def pods(*items):
    return {"items": list(items)}


class RestartCheckTest(unittest.TestCase):
    def reasons(self, before, after):
        result = CHECK.compare(CHECK.snapshot(before, ""), CHECK.snapshot(after, ""))
        return {failure["reason"] for failure in result["failures"]}

    def test_unchanged_pods_and_historical_restarts_pass(self):
        payload = pods(pod(count=4))
        snapshot = CHECK.snapshot(payload, "nefi")
        result = CHECK.compare(snapshot, snapshot)
        self.assertEqual(result, {
            "checked_pods": 1, "checked_containers": 1, "identity_checked": True, "failures": [],
        })
        self.assertNotIn("private-fixture-value", json.dumps(snapshot))

    def test_namespace_filter_and_empty_filter(self):
        payload = pods(pod(), pod(namespace="ingress-nginx"))
        self.assertEqual(len(CHECK.snapshot(payload, " nefi, kube-system ")["pods"]), 1)
        self.assertEqual(len(CHECK.snapshot(payload, "")["pods"]), 2)
        self.assertIn("empty_pod_snapshot", self.reasons(pods(), pods()))

    def test_same_name_new_uid_does_not_hide_a_restart(self):
        self.assertEqual(self.reasons(pods(pod(count=5)), pods(pod(uid="uid-2"))), {"pod_replaced"})

    def test_rollout_addition_and_deletion_are_not_stable(self):
        self.assertEqual(self.reasons(pods(pod()), pods(pod(name="agent-new"))), {"pod_added", "pod_removed"})
        self.assertIn("pod_removed", self.reasons(pods(pod()), pods()))
        self.assertIn("pod_added", self.reasons(pods(), pods(pod())))

    def test_restart_increase_and_counter_reset_fail(self):
        for before, after, reason in ((0, 1, "restart_increased"), (5, 0, "restart_counter_reset")):
            with self.subTest(reason=reason):
                self.assertEqual(self.reasons(pods(pod(count=before)), pods(pod(count=after))), {reason})

    def test_init_restarts_and_container_status_changes_fail(self):
        before = pod()
        before["status"]["initContainerStatuses"] = [{"name": "init", "restartCount": 0}]
        after = copy.deepcopy(before)
        after["status"]["initContainerStatuses"][0]["restartCount"] = 1
        self.assertEqual(self.reasons(pods(before), pods(after)), {"restart_increased"})
        after = copy.deepcopy(before)
        after["status"]["containerStatuses"] = [{"name": "sidecar", "restartCount": 0}]
        reasons = self.reasons(pods(before), pods(after))
        self.assertTrue({"container_removed", "container_added", "pod_not_stable"} <= reasons)

    def test_missing_status_is_not_counted_as_zero(self):
        payload = pod()
        payload["spec"]["containers"].append({"name": "not-reported"})
        self.assertEqual(self.reasons(pods(payload), pods(payload)), {"pod_not_stable"})
        payload["status"]["containerStatuses"] = []
        self.assertEqual(self.reasons(pods(payload), pods(payload)), {"pod_not_stable"})

    def test_unhealthy_and_terminating_pods_fail(self):
        for phase in ("Pending", "Failed", "Unknown"):
            with self.subTest(phase=phase):
                after = pod()
                after["status"]["phase"] = phase
                self.assertIn("pod_not_stable", self.reasons(pods(pod()), pods(after)))
        after = pod()
        after["metadata"]["deletionTimestamp"] = "2026-10-19T11:40:15Z"
        self.assertEqual(self.reasons(pods(pod()), pods(after)), {"pod_not_stable"})

    def test_malformed_input_fails_closed(self):
        for count in (None, True, -1, "0", 0.5):
            with self.subTest(count=count), self.assertRaises(ValueError):
                CHECK.snapshot(pods(pod(count=count)), "")
        for payload in ({}, {"items": {}}, pods(pod(), pod())):
            with self.subTest(payload=payload), self.assertRaises(ValueError):
                CHECK.snapshot(payload, "")
        payload = pod()
        del payload["metadata"]["uid"]
        with self.assertRaises(ValueError):
            CHECK.snapshot(pods(payload), "")
        with self.assertRaises(ValueError):
            CHECK.compare({"old-flat-key": 0}, {"old-flat-key": 0})

    def test_cli_invalid_evidence_is_not_a_passing_report(self):
        invalid = subprocess.run(
            ["python3", "-B", str(HELPER), "snapshot", "--namespaces", ""],
            input='{"items": [{}]}', text=True, capture_output=True, timeout=10,
        )
        self.assertEqual(invalid.returncode, 2)
        self.assertEqual(invalid.stdout, "")
        self.assertIn("invalid evidence", invalid.stderr)
        with tempfile.TemporaryDirectory() as directory:
            stale = Path(directory) / "stale.json"
            stale.write_text('{"old-flat-key": 0}', encoding="utf-8")
            result = subprocess.run(
                ["python3", "-B", str(HELPER), "compare", str(stale), str(stale)],
                text=True, capture_output=True, timeout=10,
            )
            self.assertEqual(result.returncode, 2)
            self.assertEqual(result.stdout, "")
            self.assertIn("unsupported Pod snapshot schema", result.stderr)


class SoakShellTest(unittest.TestCase):
    def run_soak(self, before, after, namespaces=None, kubectl_failure=False):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "support/scripts").mkdir(parents=True)
            for name in ("k8s-soak-test.sh", "soak-restart-check.py"):
                shutil.copyfile(ROOT / "support/scripts" / name, root / "support/scripts" / name)
            overhead = root / "support/scripts/k8s-overhead-check.sh"
            overhead.write_text("#!/bin/sh\nprintf '[overhead] test stub PASS\\n'\n", encoding="utf-8")
            overhead.chmod(0o700)
            (root / "before.json").write_text(json.dumps(before), encoding="utf-8")
            (root / "after.json").write_text(json.dumps(after), encoding="utf-8")
            kubectl = root / "kubectl"
            kubectl.write_text('''#!/usr/bin/env python3
import os
from pathlib import Path
import sys
if sys.argv[1:] == ["get", "pods", "-A", "-o", "json"]:
    counter = Path("counter")
    snapshot = "after.json" if counter.exists() else "before.json"
    counter.touch()
    print(Path(snapshot).read_text())
    sys.exit(1 if os.environ.get("FAIL_KUBECTL") == "1" else 0)
if sys.argv[1:3] == ["get", "namespace"]:
    sys.exit(1)
raise SystemExit("unexpected kubectl command: " + repr(sys.argv))
''', encoding="utf-8")
            kubectl.chmod(0o700)
            env = dict(os.environ)
            env.pop("NEFI_SOAK_RESTART_NAMESPACES", None)
            env.update({
                "KUBECTL": str(kubectl), "NEFI_SOAK_DURATION_SECONDS": "1", "NEFI_SOAK_RUN_SMOKE": "0",
                "NEFI_SOAK_OVERHEAD_PROTOCOL": "mysql-live", "NEFI_SOAK_MAX_DROP_DELTA": "2",
                "NEFI_SOAK_SMOKE_WAIT_SECONDS": "19", "NEFI_SMOKE_EXPECT_MYSQL": "1",
                "NEFI_SMOKE_EXPECT_POSTGRES": "0", "NEFI_SMOKE_MYSQL_SRC": "nefi-demo/mysql-client",
                "NEFI_SMOKE_MYSQL_DST_CONTAINS": "mysql-target", "NEFI_SMOKE_CASSANDRA_SRC": "cql-client",
                "NEFI_SMOKE_CASSANDRA_DST_CONTAINS": "cql-target",
                "NEFI_OVERHEAD_MAX_AGENT_CPU_MILLICORES": "250", "NEFI_OVERHEAD_MAX_AGENT_MEMORY_MIB": "256",
                "NEFI_OVERHEAD_MAX_SERVER_CPU_MILLICORES": "500", "NEFI_OVERHEAD_MAX_SERVER_MEMORY_MIB": "512",
                "FAIL_KUBECTL": "1" if kubectl_failure else "0",
            })
            if namespaces is not None:
                env["NEFI_SOAK_RESTART_NAMESPACES"] = namespaces
            return subprocess.run(
                ["bash", "support/scripts/k8s-soak-test.sh"], cwd=root, env=env, text=True,
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=15,
            )

    def summary(self, result):
        self.assertIn("[soak] summary\n", result.stdout)
        return json.JSONDecoder().raw_decode(result.stdout.split("[soak] summary\n", 1)[1])[0]

    def test_pass_summary_preserves_protocol_and_thresholds(self):
        result = self.run_soak(pods(pod()), pods(pod()))
        self.assertEqual(result.returncode, 0, result.stdout)
        summary = self.summary(result)
        self.assertEqual(summary["status"], "pass")
        self.assertEqual(summary["protocol"], "mysql-live")
        self.assertEqual(summary["duration_seconds"], 1)
        self.assertEqual(summary["max_drop_delta"], 2)
        self.assertTrue(summary["restart_check"]["identity_checked"])
        self.assertEqual(summary["overhead"]["resource_thresholds"], {
            "agent_cpu_millicores": 250, "agent_memory_mib": 256,
            "server_cpu_millicores": 500, "server_memory_mib": 512,
        })
        smoke = summary["smoke"]
        self.assertFalse(smoke["enabled"])
        self.assertEqual(smoke["wait_seconds"], 19)
        self.assertTrue(smoke["expectations"]["mysql"])
        self.assertFalse(smoke["expectations"]["postgres"])
        self.assertEqual(smoke["mysql_source"], "nefi-demo/mysql-client")
        self.assertEqual(smoke["mysql_target_contains"], "mysql-target")
        self.assertEqual(smoke["cassandra_source"], "cql-client")
        self.assertEqual(smoke["cassandra_target_contains"], "cql-target")

    def test_replacement_and_restart_failure_emit_failing_summary(self):
        for after in (pods(pod(uid="replacement")), pods(), pods(pod(count=1))):
            with self.subTest(after=after):
                result = self.run_soak(pods(pod()), after)
                self.assertEqual(result.returncode, 1, result.stdout)
                summary = self.summary(result)
                self.assertEqual(summary["status"], "fail")
                self.assertEqual(summary["failures"], summary["restart_check"]["failures"])
                self.assertTrue(summary["failures"])
                self.assertNotIn("[soak] PASS", result.stdout)

    def test_empty_namespace_filter_checks_ingress_removal(self):
        before = pods(pod(), pod(namespace="ingress-nginx"))
        after = pods(pod())
        scoped = self.run_soak(before, after)
        self.assertEqual(scoped.returncode, 0, scoped.stdout)
        all_namespaces = self.run_soak(before, after, namespaces="")
        self.assertEqual(all_namespaces.returncode, 1, all_namespaces.stdout)
        self.assertIn({"pod": "ingress-nginx/agent", "reason": "pod_removed"}, self.summary(all_namespaces)["failures"])

    def test_failed_kubectl_with_json_is_not_accepted(self):
        result = self.run_soak(pods(pod()), pods(pod()), kubectl_failure=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertNotIn("[soak] PASS", result.stdout)
        self.assertNotIn("[soak] summary", result.stdout)


if __name__ == "__main__":
    unittest.main()
