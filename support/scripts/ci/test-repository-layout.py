#!/usr/bin/env python3
"""Offline checks for the product/support boundary and relocated entry points."""

import glob
import json
from pathlib import Path
import re
import shlex
import unittest
from urllib.parse import unquote


ROOT = Path(__file__).resolve().parents[3]
SOURCE = ROOT / "source"
SUPPORT = ROOT / "support"


class RepositoryLayoutTests(unittest.TestCase):
    def test_product_and_support_boundaries(self):
        for name in ("bpf", "cmd", "internal", "proto", "gen", "ui", "web"):
            self.assertTrue((SOURCE / name).is_dir(), name)
            self.assertFalse((ROOT / name).exists(), name)
        for name in ("deploy", "scripts", "docs", "legacy", "notes"):
            self.assertTrue((SUPPORT / name).is_dir(), name)
            self.assertFalse((ROOT / name).exists(), name)
        self.assertFalse((ROOT / "go.mod").exists())
        self.assertIn("use ./source", (ROOT / "go.work").read_text())
        self.assertIn("module github.com/gihongjo/nefi", (SOURCE / "go.mod").read_text())
        self.assertIn("include support/Makefile", (ROOT / "Makefile").read_text())

    def test_generated_bindings_and_bpf_inputs(self):
        directory = SOURCE / "internal/agent/ebpf"
        for producer in ("nefi", "grpc", "ssl"):
            for arch in ("arm64", "x86"):
                for extension in ("go", "o"):
                    self.assertTrue((directory / f"{producer}trace_{arch}_bpfel.{extension}").is_file())
        for loader in ("loader.go", "grpc_loader.go", "ssl_loader.go"):
            for target in re.findall(r"//go:generate[^\n]+ (\S+\.c)", (directory / loader).read_text()):
                self.assertTrue((directory / target).resolve().is_file(), target)
        self.assertFalse((SOURCE / "bpf/src").exists())
        self.assertTrue((SUPPORT / "legacy/bpf/src/socket_trace.c").is_file())

    def test_ui_script_paths(self):
        package = json.loads((SOURCE / "ui/package.json").read_text())
        for name in ("test:topology", "test:topology:screenshot"):
            command = shlex.split(package["scripts"][name])
            self.assertEqual(command[0], "node")
            self.assertTrue((SOURCE / "ui" / command[1]).resolve().is_file())
        self.assertIn("../web/dist", (SOURCE / "ui/vite.config.js").read_text())

    def test_document_links(self):
        documents = [ROOT / "README.md", ROOT / "README.ko.md", *sorted((SUPPORT / "docs").glob("*.md"))]
        missing = []
        for document in documents:
            for target in re.findall(r"\]\(([^)]+)\)", document.read_text()):
                if re.match(r"(?:[a-z]+:|#|/)", target, re.I):
                    continue
                target = unquote(target.split("#", 1)[0])
                if target and not (document.parent / target).exists():
                    missing.append(f"{document.relative_to(ROOT)}: {target}")
        self.assertEqual(missing, [], "\n".join(missing))

    def test_docker_context_inputs(self):
        for dockerfile in SUPPORT.glob("Dockerfile.*"):
            for line in dockerfile.read_text().splitlines():
                if not line.startswith("COPY ") or "--from=" in line:
                    continue
                for item in shlex.split(line)[1:-1]:
                    self.assertTrue(glob.glob(str(ROOT / item)), f"{dockerfile.name}: {item}")


if __name__ == "__main__":
    unittest.main()
