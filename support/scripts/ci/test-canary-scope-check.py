#!/usr/bin/env python3
"""Check effective canary scope, not just the requested Kubernetes patch."""

import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
HELPER = ROOT / "support/scripts/canary-scope-check.py"
SPEC = importlib.util.spec_from_file_location("canary_scope", HELPER)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


def fixtures():
    spec = {
        "nodeSelector": {"nefi-agent": "enabled", "pool": "demo"},
        "containers": [{"name": "nefi-agent", "image": "nefi-agent:canary", "args": ["--enable-openssl-uprobe=false"]}],
    }
    patch = {"spec": {"template": {"spec": copy.deepcopy(spec)}}}
    effective = {
        "kind": "DaemonSet", "metadata": {"uid": "ds-uid", "generation": 10},
        "spec": {"template": {"spec": copy.deepcopy(spec)}},
        "status": {
            "observedGeneration": 10, "desiredNumberScheduled": 1, "currentNumberScheduled": 1,
            "updatedNumberScheduled": 1, "numberReady": 1, "numberMisscheduled": 0,
        },
    }
    pod = {
        "metadata": {"ownerReferences": [{"kind": "DaemonSet", "uid": "ds-uid", "controller": True}]},
        "spec": {"nodeName": "node-1", "containers": copy.deepcopy(spec["containers"])},
        "status": {"phase": "Running", "conditions": [{"type": "Ready", "status": "True"}]},
    }
    return patch, effective, {"items": [pod]}


class CanaryScopeTest(unittest.TestCase):
    def check(self, patch, effective, pods=None):
        CHECK.validate_scope(patch, effective, "nefi-agent", "node-1", pods)

    def test_matching_server_patch_and_rollout_pass(self):
        patch, effective, pods = fixtures()
        self.check(patch, effective)
        self.check(patch, effective, pods)

    def test_missing_or_broadened_selector_fails_before_rollout(self):
        for selector in (None, {}, {"nefi-agent": "enabled"}, {"nefi-agent": "disabled"}):
            with self.subTest(selector=selector):
                patch, effective, _ = fixtures()
                effective["spec"]["template"]["spec"]["nodeSelector"] = selector
                with self.assertRaises(ValueError):
                    self.check(patch, effective)

    def test_map_directive_from_failed_experiment_is_rejected(self):
        patch, effective, _ = fixtures()
        patch["spec"]["template"]["spec"]["nodeSelector"]["$patch"] = "replace"
        with self.assertRaises(ValueError):
            self.check(patch, effective)

    def test_effective_image_or_args_mutation_fails(self):
        for field, value in (("image", "old:image"), ("args", ["--enable-openssl-uprobe=true"])):
            with self.subTest(field=field):
                patch, effective, _ = fixtures()
                effective["spec"]["template"]["spec"]["containers"][0][field] = value
                with self.assertRaises(ValueError):
                    self.check(patch, effective)

    def test_two_node_or_stale_daemonset_status_fails(self):
        for field, value in (
            ("observedGeneration", 9), ("desiredNumberScheduled", 2), ("currentNumberScheduled", 2),
            ("updatedNumberScheduled", 0), ("numberReady", 0), ("numberMisscheduled", 1),
            ("desiredNumberScheduled", True),
        ):
            with self.subTest(field=field):
                patch, effective, pods = fixtures()
                effective["status"][field] = value
                with self.assertRaises(ValueError):
                    self.check(patch, effective, pods)

    def test_missing_extra_wrong_node_or_unready_pod_fails(self):
        patch, effective, pods = fixtures()
        variants = [{"items": []}, {"items": pods["items"] * 2}]
        for field in ("node", "image", "owner", "ready", "phase"):
            changed = copy.deepcopy(pods)
            item = changed["items"][0]
            if field == "node":
                item["spec"]["nodeName"] = "node-0"
            elif field == "image":
                item["spec"]["containers"][0]["image"] = "old:image"
            elif field == "owner":
                item["metadata"]["ownerReferences"][0]["uid"] = "other-ds"
            elif field == "ready":
                item["status"]["conditions"] = []
            else:
                item["status"]["phase"] = "Pending"
            variants.append(changed)
        for changed in variants:
            with self.subTest(pods=changed), self.assertRaises(ValueError):
                self.check(patch, effective, changed)

    def test_terminating_old_pod_allowed_but_wrong_node_candidate_rejected(self):
        patch, effective, pods = fixtures()
        terminating = copy.deepcopy(pods["items"][0])
        terminating["metadata"]["deletionTimestamp"] = "2026-10-19T12:07:00Z"
        terminating["spec"]["nodeName"] = "node-0"
        terminating["spec"]["containers"][0]["image"] = "old:image"
        pods["items"].append(terminating)
        self.check(patch, effective, pods)
        terminating["spec"]["containers"][0]["image"] = "nefi-agent:canary"
        with self.assertRaises(ValueError):
            self.check(patch, effective, pods)

    def test_cli_null_pod_evidence_cannot_skip_rollout_checks(self):
        patch, effective, _ = fixtures()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, value in (("patch", patch), ("effective", effective), ("pods", None)):
                (root / f"{name}.json").write_text(json.dumps(value))
            result = subprocess.run([
                "python3", "-B", str(HELPER), "--patch", str(root / "patch.json"),
                "--effective", str(root / "effective.json"), "--pods", str(root / "pods.json"),
                "--container", "nefi-agent", "--node", "node-1",
            ], text=True, capture_output=True, timeout=10)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("PASS", result.stdout)

    def test_runner_checks_effective_scope_before_mutation_and_after_rollout(self):
        text = (ROOT / "support/scripts/k8s-demo-openssl-http-validate.sh").read_text()
        function = text.split("patch_agent() {", 1)[1].split("\n}\n", 1)[0]
        dry_run = function.index("verify_agent_patch")
        rollback = function.index("state_changed=1")
        mutation = function.index('patch daemonset "$AGENT_DAEMONSET"')
        rollout = function.index("rollout status")
        actual_scope = function.index('--pods "$agent_pods_file"')
        self.assertTrue(dry_run < rollback < mutation < rollout < actual_scope)
        preflight = text.index('echo "[openssl-http] preflight: verifying server-rendered')
        deployment = text.index('echo "[openssl-http] deploying the matching server image"')
        self.assertLess(preflight, text.index("verify_agent_patch", preflight))
        self.assertLess(text.index("verify_agent_patch", preflight), deployment)

    def test_restore_preserves_original_selector_without_leaving_canary_key(self):
        text = (ROOT / "support/scripts/k8s-demo-openssl-http-validate.sh").read_text()
        body = text.split("render_restore_patch() {\n", 1)[1].split("\nPY\n}\n", 1)[0] + "\nPY"
        script = 'set -euo pipefail\nagent_snapshot="$1"\nagent_patch_file="$2"\nAGENT_CONTAINER=nefi-agent\n'
        script += "render_restore_patch() {\n" + body + "\n}\nrender_restore_patch\n"
        for selector in (None, {}, {"pool": "demo"}, {"pool": "demo", "nefi-agent": "enabled"}, {"nefi-agent": "disabled"}):
            with self.subTest(selector=selector), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                original = {"spec": {"template": {"spec": {
                    "nodeSelector": selector,
                    "containers": [{"name": "nefi-agent", "image": "original:image", "args": ["--original"], "imagePullPolicy": "Always"}],
                }}}}
                (root / "snapshot.json").write_text(json.dumps(original))
                result = subprocess.run(
                    ["bash", "-c", script, "restore-test", str(root / "snapshot.json"), str(root / "patch.json")],
                    text=True, capture_output=True, timeout=10,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                restored = json.loads((root / "patch.json").read_text())["spec"]["template"]["spec"]
                actual = {**(selector or {}), "nefi-agent": "enabled"}
                if restored["nodeSelector"] is None:
                    actual = None
                else:
                    for key, value in restored["nodeSelector"].items():
                        if value is None:
                            actual.pop(key, None)
                        else:
                            actual[key] = value
                self.assertEqual(actual, selector)
                self.assertEqual(restored["containers"], original["spec"]["template"]["spec"]["containers"])


if __name__ == "__main__":
    unittest.main()
