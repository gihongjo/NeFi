#!/usr/bin/env python3
"""Require a fresh, identified controller response and its original Pod template."""

import argparse
import json
from pathlib import Path
import sys


def validate_restore(snapshot, restored):
    for label, item in (("snapshot", snapshot), ("restored", restored)):
        if not isinstance(item, dict) or item.get("kind") not in {"DaemonSet", "Deployment"}:
            raise ValueError(f"{label} must be one DaemonSet or Deployment, not a list")
        metadata = item.get("metadata")
        if not isinstance(metadata, dict) or any(
            not isinstance(metadata.get(key), str) or not metadata[key]
            for key in ("name", "namespace", "uid")
        ):
            raise ValueError(f"{label} controller identity is incomplete")
        if metadata.get("deletionTimestamp"):
            raise ValueError(f"{label} controller is terminating")
        template = item.get("spec", {}).get("template")
        if not isinstance(template, dict) or not template.get("spec", {}).get("containers"):
            raise ValueError(f"{label} Pod template is incomplete")
    if snapshot["kind"] != restored["kind"] or any(
        snapshot["metadata"][key] != restored["metadata"][key]
        for key in ("name", "namespace", "uid")
    ):
        raise ValueError("restored controller identity differs from snapshot")
    if snapshot["spec"]["template"] != restored["spec"]["template"]:
        raise ValueError("restored Pod template differs from snapshot")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snapshot", required=True)
    parser.add_argument("--restored", required=True)
    args = parser.parse_args()
    try:
        snapshot = json.loads(Path(args.snapshot).read_text())
        restored = json.loads(Path(args.restored).read_text())
        validate_restore(snapshot, restored)
    except (ValueError, KeyError, TypeError, AttributeError, OSError) as error:
        print(f"[canary-restore] FAIL: {error}", file=sys.stderr)
        return 1
    print(f"[canary-restore] PASS: {restored['kind']}/{restored['metadata']['name']} original Pod template restored")
    return 0


if __name__ == "__main__":
    sys.exit(main())
