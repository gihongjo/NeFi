#!/usr/bin/env python3
"""Rollback evidence must fail closed on empty or unrelated API responses."""

import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[3]
HELPER = ROOT / "support/scripts/canary-restore-check.py"
SPEC = importlib.util.spec_from_file_location("canary_restore", HELPER)
CHECK = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(CHECK)


def fixture(kind="DaemonSet"):
    return {
        "kind": kind,
        "metadata": {"name": "nefi-agent", "namespace": "nefi", "uid": "original-uid"},
        "spec": {"template": {"spec": {"containers": [{"name": "nefi-agent", "image": "original:image"}]}}},
    }


class RestoreCheckTest(unittest.TestCase):
    def test_exact_template_passes_despite_controller_status_and_generation_changes(self):
        for kind in ("DaemonSet", "Deployment"):
            before = fixture(kind)
            after = copy.deepcopy(before)
            after["metadata"].update(generation=42, resourceVersion="new")
            after["status"] = {"readyReplicas": 1}
            CHECK.validate_restore(before, after)

    def test_empty_list_null_and_malformed_object_fail_on_either_side(self):
        for value in (None, [], {}, {"kind": "List", "items": []}, {"kind": "List", "items": [fixture()]}):
            with self.subTest(value=value):
                for before, after in ((fixture(), value), (value, fixture())):
                    with self.assertRaises(ValueError):
                        CHECK.validate_restore(before, after)

    def test_changed_or_missing_identity_fails(self):
        for key in ("name", "namespace", "uid"):
            for value in (None, "", "other"):
                with self.subTest(key=key, value=value):
                    after = fixture()
                    after["metadata"][key] = value
                    with self.assertRaises(ValueError):
                        CHECK.validate_restore(fixture(), after)
        after = fixture("Deployment")
        with self.assertRaises(ValueError):
            CHECK.validate_restore(fixture(), after)

    def test_terminating_or_incomplete_controller_fails(self):
        variants = [fixture(), fixture(), fixture()]
        variants[0]["metadata"]["deletionTimestamp"] = "2026-10-20T00:00:00Z"
        variants[1]["spec"]["template"] = {}
        variants[2]["spec"]["template"]["spec"]["containers"] = []
        for after in variants:
            with self.assertRaises(ValueError):
                CHECK.validate_restore(fixture(), after)

    def test_template_difference_fails_including_leftover_selector(self):
        for field, value in (("nodeSelector", {"nefi-agent": "enabled"}), ("hostPID", True)):
            after = fixture()
            after["spec"]["template"]["spec"][field] = value
            with self.assertRaises(ValueError):
                CHECK.validate_restore(fixture(), after)
        after = fixture()
        after["spec"]["template"]["spec"]["containers"][0]["image"] = "candidate:image"
        with self.assertRaises(ValueError):
            CHECK.validate_restore(fixture(), after)

    def test_cli_cannot_report_success_for_empty_or_invalid_evidence(self):
        for text in ("", "null", '{"kind":"List","items":[]}', "invalid", json.dumps(fixture())):
            with self.subTest(text=text), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / "snapshot.json").write_text(json.dumps(fixture()))
                (root / "restored.json").write_text(text)
                result = subprocess.run([
                    "python3", "-B", str(HELPER), "--snapshot", str(root / "snapshot.json"),
                    "--restored", str(root / "restored.json"),
                ], text=True, capture_output=True, timeout=10)
                expected = text == json.dumps(fixture())
                self.assertEqual(result.returncode == 0, expected, result.stderr)
                self.assertEqual("PASS" in result.stdout, expected)

    def test_runner_verifies_fresh_response_before_clearing_recovery_state(self):
        text = (ROOT / "support/scripts/k8s-demo-openssl-http-validate.sh").read_text()
        for name, state in (("agent", "state_changed"), ("server", "server_state_changed")):
            body = text.split(f"restore_{name}() {{", 1)[1].split("\n}\n", 1)[0]
            self.assertLess(body.index("rollout status"), body.index("verify_restore"))
            self.assertLess(body.index("verify_restore"), body.index(f"{state}=0"))
            self.assertIn('|| return $?', body.split("verify_restore", 1)[1].splitlines()[0])
        body = text.split("patch_server() {", 1)[1].split("\n}\n", 1)[0]
        self.assertLess(body.index("server_state_changed=1"), body.index("patch deployment"))

    def test_shell_verifier_preserves_get_and_validation_failures_with_errexit_off(self):
        text = (ROOT / "support/scripts/k8s-demo-openssl-http-validate.sh").read_text()
        body = text.split("verify_restore() {", 1)[1].split("\n}\n", 1)[0]
        for mode in ("failed-get", "empty-list", "valid"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / "snapshot.json").write_text(json.dumps(fixture()))
                (root / "response.json").write_text(json.dumps(
                    fixture() if mode == "valid" else {"kind": "List", "items": []}
                ))
                script = '''set +e
KUBECTL=fake_kubectl
NEFI_NAMESPACE=nefi
fake_kubectl() {
  if [[ "$MODE" == failed-get ]]; then return 7; fi
  python3 -c 'import pathlib,sys; print(pathlib.Path(sys.argv[1]).read_text())' "$RESPONSE"
}
MODE="$1"
RESPONSE="$2"
'''
                script += "verify_restore() {" + body + "\n}\n"
                script += 'verify_restore "$3" daemonset/nefi-agent "$4"\nexit "$?"\n'
                result = subprocess.run([
                    "bash", "-c", script, "restore-test", mode, str(root / "response.json"),
                    str(root / "snapshot.json"), str(root / "fresh.json"),
                ], cwd=ROOT, text=True, capture_output=True, timeout=10)
                self.assertEqual(result.returncode, 0 if mode == "valid" else 7 if mode == "failed-get" else 1, result.stderr)
                self.assertEqual("PASS" in result.stdout, mode == "valid")


if __name__ == "__main__":
    unittest.main()
