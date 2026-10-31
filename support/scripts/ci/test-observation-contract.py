#!/usr/bin/env python3
"""Observation evidence checks, without kubectl, a browser, or a cluster."""

import ast
import base64
import copy
import functools
import hashlib
import importlib.util
import json
import ipaddress
import os
import socket
import struct
import subprocess
import time
from pathlib import Path
from types import SimpleNamespace
from urllib.parse import urlsplit
import unittest


ROOT = Path(__file__).resolve().parents[3]
spec = importlib.util.spec_from_file_location("observation_contract", ROOT / "support/scripts/observation_contract.py")
contract = importlib.util.module_from_spec(spec)
spec.loader.exec_module(contract)


def event():
    return {"semantic_protocol": "nats", "semantic_operation": "PUBLISH",
            "semantic_resource": "subject:orders", "semantic_status": "OBSERVED", "semantic_result": 3}


def edge():
    return {
        "kind": "protocol_observation", "observed_by": "protocol_observation",
        "observed_only": True, "has_semantic_metrics": False,
        "protocols": ["nats"], "observation_sources": ["protocol_observation"],
        "observed_count": 9, "observed_protocol_counts": {"nats": 9},
        "observation_summaries": [{"protocol": "nats", "operation": "PUBLISH", "resource": "subject:orders", "count": 9}],
        "observation_summary_limit": 64, "last_seen": 100,
        "total": 0, "success": 0, "error": 0, "success_rate": 0, "avg_latency_ms": 0,
        "method_count": 0, "semantic_count": 0, "tcp_hint_count": 0,
    }


def mixed_edge():
    result = edge()
    result.update({"kind": "traffic_metric", "observed_by": "metrics", "observed_only": False,
                   "has_semantic_metrics": True, "protocols": ["http", "nats"],
                   "confirmed_protocols": ["http"], "observation_sources": ["metrics", "protocol_observation"],
                   "total": 2, "success": 1, "error": 1, "success_rate": 50, "avg_latency_ms": 2,
                   "method_count": 1, "semantic_count": 2})
    return result


@functools.cache
def amqp_demo_source():
    output = subprocess.run(["go", "run", "./support/scripts/ci/demo-command-export.go",
                             "support/deploy/demo-amqp-workloads.yaml", "amqp-trafficgen", "amqp-publisher"],
                            cwd=ROOT, check=True, capture_output=True, text=True)
    args = json.loads(output.stdout)
    if len(args) != 1:
        raise ValueError("expected a single embedded AMQP command")
    return args[0]


def amqp_demo_namespace():
    tree = ast.parse(amqp_demo_source())
    nodes = [node for node in tree.body if isinstance(node, (ast.FunctionDef, ast.Assign))]
    namespace = {"struct": struct, "time": time}
    exec(compile(ast.fix_missing_locations(ast.Module(body=nodes, type_ignores=[])), "amqp-demo", "exec"), namespace)
    return namespace


class ObservationContractTest(unittest.TestCase):
    def test_amqp_demo_produces_observation_before_confirmed_publish(self):
        namespace = amqp_demo_namespace()

        class Socket:
            def __init__(self): self.sent = []
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def settimeout(self, value): pass
            def sendall(self, data): self.sent.append(data)

        sock, waits = Socket(), []
        def wait_method(sock, buf, class_id, method_id):
            waits.append((class_id, method_id))
            return 1, struct.pack(">HIH", 2047, 131072, 0) if (class_id, method_id) == (10, 30) else b""
        namespace.update({"socket": SimpleNamespace(create_connection=lambda *args, **kwargs: sock), "wait_method": wait_method})
        namespace["publish_once"]()
        methods = [(index, struct.unpack(">HH", frame[7:11]), frame)
                   for index, frame in enumerate(sock.sent) if frame[0] == 1]
        publishes = [(index, frame) for index, method, frame in methods if method == (60, 40)]
        select_index = next(index for index, method, frame in methods if method == (85, 10))
        self.assertEqual(len(publishes), 2)
        self.assertLess(publishes[0][0], select_index)
        self.assertGreater(publishes[1][0], select_index)
        self.assertIn(b"nefi.demo.observed", publishes[0][1])
        self.assertNotIn(b"nefi.demo.observed", publishes[1][1])
        self.assertEqual(struct.unpack(">H", publishes[0][1][1:3])[0], 2)
        self.assertEqual(struct.unpack(">H", publishes[1][1][1:3])[0], 1)
        select_frame = next(frame for index, method, frame in methods if method == (85, 10))
        self.assertEqual(struct.unpack(">H", select_frame[1:3])[0], 1)
        self.assertEqual(waits.count((60, 80)), 1)

    @unittest.skipUnless(os.environ.get("NEFI_AMQP_DEMO_TEST_ADDR"), "explicit loopback test broker required")
    def test_amqp_demo_live_broker(self):
        address = urlsplit("tcp://" + os.environ["NEFI_AMQP_DEMO_TEST_ADDR"])
        if (address.username or address.password or address.path or address.query or address.fragment
                or not address.port or not ipaddress.ip_address(address.hostname).is_loopback):
            self.fail("NEFI_AMQP_DEMO_TEST_ADDR must be a literal loopback IP and port")
        namespace = amqp_demo_namespace()
        def connect(destination, **kwargs):
            self.assertEqual(destination, ("rabbitmq", 5672))
            return socket.create_connection((address.hostname, address.port), **kwargs)
        namespace["socket"] = SimpleNamespace(create_connection=connect)
        for _ in range(3):
            namespace["publish_once"]()

    def test_valid_observation_and_legacy_events(self):
        self.assertEqual(contract.event_violations([event(), {"http_status": 200},
            {"semantic_protocol": "amqp", "semantic_status": "ACK", "semantic_result": 1},
            {"semantic_protocol": "nats", "semantic_result": 0}]), [])

    def test_event_completion_pollution(self):
        for update in (
            {"semantic_result": 1}, {"semantic_result": 2}, {"semantic_result": True},
            {"semantic_result": 3.0}, {"semantic_result": "3"}, {"semantic_result": 4},
            {"semantic_protocol": ""}, {"semantic_status": "OK"}, {"semantic_status_code": 200},
            {"semantic_status_code": False}, {"latency_ms": 1}, {"latency_ns": 1},
            {"latency_ms": float("nan")}, {"latency_ms": True}, {"latency_ms": 10**1000},
            {"grpc_path": "/pkg.Service/Call"}, {"grpc_status": 0}, {"http_status": 200},
            {"semantic_attributes": {"status": "OK"}}, {"semantic_attributes": {"status_code": "0"}},
        ):
            with self.subTest(update=update):
                self.assertTrue(contract.event_violations([dict(event(), **update)]))

    def test_edges_preserve_observation_result_and_tcp_separation(self):
        for original in (edge(), mixed_edge()):
            self.assertEqual(contract.edge_violations([original]), [])
            merged = copy.deepcopy(original)
            merged.update({"observed_by": "both", "tcp_hint_count": 1})
            merged["protocols"].append("tcp")
            merged["observation_sources"].append("conn_hint")
            self.assertEqual(contract.edge_violations([merged]), [])
        self.assertEqual(contract.edge_violations([{"kind": "traffic_metric", "total": 1}, {"kind": "tcp_hint"}]), [])

    def test_invalid_observation_edge_fields(self):
        for update in (
            {"observed_count": 0}, {"observed_count": True}, {"observed_count": 9.0},
            {"observed_protocol_counts": {}}, {"observed_protocol_counts": {"nats": 8}},
            {"observed_protocol_counts": {"tcp": 9}}, {"observation_sources": ["metrics"]},
            {"has_semantic_metrics": True}, {"observed_only": False}, {"kind": "traffic_metric"},
            {"method_count": 1}, {"semantic_count": 9}, {"success_rate": 100},
            {"avg_latency_ms": 2}, {"last_seen": 0}, {"tcp_hint_count": 1},
            {"observed_by": "metrics"}, {"observation_summary_limit": 65},
            {"observation_summary_limit": True}, {"observation_summaries": []},
            {"observation_summaries_truncated": "true"}, {"total": 0.0},
            {"success_rate": float("inf")}, {"avg_latency_ms": float("nan")},
        ):
            with self.subTest(update=update):
                self.assertTrue(contract.edge_violations([dict(edge(), **update)]))

    def test_invalid_mixed_result_metrics(self):
        for update in (
            {"total": 11}, {"success_rate": 10 / 11 * 100},
            {"confirmed_protocols": []}, {"confirmed_protocols": ["tcp"]},
            {"confirmed_protocols": ["amqp"]}, {"semantic_count": 11},
            {"observed_only": True}, {"has_semantic_metrics": False},
        ):
            with self.subTest(update=update):
                self.assertTrue(contract.edge_violations([dict(mixed_edge(), **update)]))

    def test_summary_cap_uniqueness_and_count_accounting(self):
        for size in (64, 65):
            data = edge()
            data.update({"observed_count": size, "observed_protocol_counts": {"nats": size},
                         "observation_summaries": [{"protocol": "nats", "operation": "PUBLISH", "resource": str(i), "count": 1} for i in range(size)]})
            self.assertEqual(bool(contract.edge_violations([data])), size > 64)
        data = edge()
        data["observation_summaries"] *= 2
        self.assertTrue(contract.edge_violations([data]))
        for count, truncated in ((8, False), (10, True), (8, True)):
            data = edge()
            data["observation_summaries"][0]["count"] = count
            data["observation_summaries_truncated"] = truncated
            self.assertEqual(bool(contract.edge_violations([data])), not (count == 8 and truncated))
        data = edge()
        data["observation_summaries"][0]["payload"] = "secret"
        self.assertTrue(contract.edge_violations([data]))

    def test_errors_are_bounded_and_do_not_echo_metadata(self):
        data = dict(event(), semantic_status="secret-payload")
        result = contract.event_violations([data] * 100, limit=3)
        self.assertEqual(len(result), 3)
        self.assertNotIn("secret-payload", json.dumps(result))
        self.assertTrue(contract.event_violations({}))
        self.assertTrue(contract.edge_violations([None]))
        with self.assertRaises(ValueError):
            contract.event_violations([], limit=0)

    def test_presence_counts_do_not_compare_separate_api_windows(self):
        self.assertEqual(contract.observation_counts([event(), event(), {"semantic_result": True}], [edge()]),
                         ({"nats": 2}, {"nats": 1}))
        self.assertEqual(contract.observation_counts([{}, None], [{}, None]), ({}, {}))

    def test_observation_summary_uses_existing_privacy_rules(self):
        text = (ROOT / "support/scripts/k8s-smoke-test.sh").read_text()
        start = text.index("<<'PY'\n") + len("<<'PY'\n")
        tree = ast.parse(text[start:text.index("\nPY\n", start)])
        constants = {"FORBIDDEN_PAYLOAD_FRAGMENTS", "FORBIDDEN_SEMANTIC_FIELD_FRAGMENTS", "MAX_SEMANTIC_FIELD_VALUE_LEN"}
        functions = {"contains_forbidden_fragment", "semantic_fields_clean", "observation_summary_fields_clean"}
        nodes = [node for node in tree.body if
                 isinstance(node, ast.FunctionDef) and node.name in functions or
                 isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id in constants for target in node.targets)]
        namespace = {}
        exec(compile(ast.fix_missing_locations(ast.Module(body=nodes, type_ignores=[])), "smoke-privacy-helper", "exec"), namespace)
        self.assertTrue(namespace["observation_summary_fields_clean"]([edge()]))
        for resource in ("secret-payload", "Authorization: private", "x" * 260):
            data = edge()
            data["observation_summaries"][0]["resource"] = resource
            self.assertFalse(namespace["observation_summary_fields_clean"]([data]))

    def test_smoke_semantic_summary_excludes_observation_protocols(self):
        text = (ROOT / "support/scripts/k8s-smoke-test.sh").read_text()
        start = text.index("<<'PY'\n") + len("<<'PY'\n")
        tree = ast.parse(text[start:text.index("\nPY\n", start)])
        names = {"protocols", "sources", "has_semantic_summary"}
        module = ast.Module(body=[node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name in names], type_ignores=[])
        namespace = {}
        exec(compile(ast.fix_missing_locations(module), "smoke-summary-helper", "exec"), namespace)
        self.assertTrue(namespace["has_semantic_summary"](mixed_edge(), "http"))
        self.assertFalse(namespace["has_semantic_summary"](mixed_edge(), "nats"))
        self.assertFalse(namespace["has_semantic_summary"](dict(mixed_edge(), confirmed_protocols=[]), "nats"))

    def test_websocket_checks_required_observations_after_unrelated_metrics(self):
        text = (ROOT / "support/scripts/k8s-smoke-test.sh").read_text()
        start = text.index("<<'PY'\n") + len("<<'PY'\n")
        tree = ast.parse(text[start:text.index("\nPY\n", start)])
        constants = {"FORBIDDEN_PAYLOAD_FRAGMENTS", "FORBIDDEN_SEMANTIC_FIELD_FRAGMENTS", "FORBIDDEN_SEMANTIC_ATTRIBUTE_KEYS",
                     "SEMANTIC_ATTRIBUTE_ALLOWLIST", "MAX_SEMANTIC_FIELD_VALUE_LEN", "MAX_KAFKA_STATUS_CODE"}
        nodes = [node for node in tree.body if isinstance(node, ast.FunctionDef) or
                 isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id in constants for target in node.targets)]
        namespace = {"base64": base64, "hashlib": hashlib, "json": json, "os": os, "struct": struct,
                     "time": time, "port": "0", "expect_nats": True, "expect_amqp": False,
                     "event_violations": contract.event_violations}
        exec(compile(ast.fix_missing_locations(ast.Module(body=nodes, type_ignores=[])), "smoke-websocket", "exec"), namespace)

        class Socket:
            def __init__(self, messages, handshake=True): self.messages, self.buffer, self.handshake = messages, b"", handshake
            def __enter__(self): return self
            def __exit__(self, *args): pass
            def settimeout(self, value): pass
            def sendall(self, request):
                if not self.handshake: return
                headers = dict(line.split(": ", 1) for line in request.decode().split("\r\n")[1:] if ": " in line)
                accept = base64.b64encode(hashlib.sha1((headers["Sec-WebSocket-Key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
                self.buffer = b"HTTP/1.1 101 Switching Protocols\r\nSec-WebSocket-Accept: " + accept + b"\r\n\r\n"
                for message in self.messages:
                    payload = json.dumps(message).encode()
                    self.buffer += b"\x81\x7e" + struct.pack("!H", len(payload)) + payload
            def recv(self, size):
                data, self.buffer = self.buffer[:size], self.buffer[size:]
                return data

        for update, want in (({}, True), ({"semantic_result": 1}, False), ({"latency_ms": 1}, False)):
            sock = Socket([{"type": "event", "semantic_protocol": "http", "http_status": 200}, dict(event(), type="event", **update)])
            namespace["socket"] = SimpleNamespace(create_connection=lambda *args, **kwargs: sock)
            result, reason = namespace["websocket_payload_clean"]()
            self.assertEqual(result, want, reason)
        for sock in (Socket([]), Socket([], handshake=False)):
            namespace["socket"] = SimpleNamespace(create_connection=lambda *args, **kwargs: sock)
            self.assertFalse(namespace["websocket_payload_clean"]()[0])


if __name__ == "__main__":
    unittest.main()
