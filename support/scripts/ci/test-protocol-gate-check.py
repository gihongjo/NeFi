#!/usr/bin/env python3
"""Regression tests for protocol-gate-check.py.

These tests keep protocol promotion evidence rules independent from the
larger Kubernetes smoke shell script.
"""

from __future__ import annotations

import copy
import importlib.util
import json
import sys
import unittest
from pathlib import Path


ROOT_DIR = Path(__file__).resolve().parents[3]
GATE_CHECK_PATH = ROOT_DIR / "support/scripts" / "protocol-gate-check.py"


def load_gate_check_module():
    spec = importlib.util.spec_from_file_location("protocol_gate_check", GATE_CHECK_PATH)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"failed to load {GATE_CHECK_PATH}")
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


gate = load_gate_check_module()

RESOURCE_THRESHOLDS = {
    "agent_cpu_millicores": 250,
    "agent_memory_mib": 256,
    "server_cpu_millicores": 500,
    "server_memory_mib": 512,
}


def detail_attributes(protocol, operation):
    if protocol == "postgresql":
        return {
            "operation": operation,
            "command": "QUERY",
            "table": "demo_items",
            "status": "OK",
        }
    if protocol == "mysql":
        return {
            "operation": operation,
            "command": "COM_QUERY",
            "table": "demo_items",
            "status": "OK",
        }
    if protocol == "kafka":
        direction = "producer" if operation == "PRODUCE" else "consumer"
        return {
            "api": operation,
            "direction": direction,
            "topic": "nefi-demo",
            "status": "OK",
        }
    if protocol == "amqp":
        return {
            "method": operation,
            "direction": "producer",
            "exchange": "amq.topic",
            "routing_key": "nefi.demo",
            "status": "ACK",
        }
    if protocol == "nats":
        return {
            "command": operation,
            "direction": "producer",
            "subject": "svc.lookup",
            "reply_to": "_INBOX.nefi",
            "status": "OK",
        }
    if protocol == "mongodb":
        return {
            "command": operation,
            "database": "nefi",
            "collection": "demo_items",
            "status": "OK",
        }
    if protocol == "cassandra":
        return {
            "operation": operation,
            "keyspace": "nefi_demo",
            "table": "demo_items",
            "status": "OK",
        }
    return {}


def valid_smoke(spec):
    checks = {key: True for key in gate.CLEAN_CHECKS}
    checks.update({key: 0 for key in gate.ZERO_CHECKS})
    for key in spec.latency_checks:
        checks[key] = True

    smoke = {
        "checks": checks,
        "topology_window_sec": 120,
        "edge_latency_window_sec": 120,
        "event_semantic_protocol_counts": {
            label: 10 for label in spec.semantic_labels
        },
        "event_semantic_operation_counts": {
            protocol: {
                operation: 10
                for operation in operations
            }
            for protocol, operations in spec.required_operations
        },
        "topology_protocol_counts": {
            label: 1 for label in spec.semantic_labels
        },
        "optional_protocol_expectations": {
            label: True for label in spec.smoke_expectations
        },
        "optional_protocol_window": {
            label: {
                "state": "expected_semantic_events",
                "semantic_event_count": 10,
                "topology_edge_count": 1,
            }
            for label in spec.semantic_labels
        },
        "missing_expected_optional_protocols": {},
        "unexpected_optional_api_events": {},
        "stale_optional_topology_edges": {},
        "semantic_status_code_violations": [],
        "kafka_status_code_violations": [],
        "observation_contract_version": 1,
        "observation_contract_violations": [],
        "observation_event_protocol_counts": {label: 8 for label in spec.semantic_labels if label in ("amqp", "nats")},
        "observation_topology_protocol_counts": {label: 1 for label in spec.semantic_labels if label in ("amqp", "nats")},
    }
    for check in spec.latency_checks:
        detail_key, detail_protocol = gate.LATENCY_DETAIL_BY_CHECK[check]
        required_operations = dict(spec.required_operations).get(detail_protocol) or ("QUERY",)
        operation = required_operations[0]
        smoke[detail_key] = {
            "sample_count": 1,
            "sample_limit": 1000,
            "total_latency_samples": 1,
            "samples_truncated": False,
            "matched_events": 1,
            "scanned_events": 1,
            "scan_limit": 5000,
            "scan_limited": False,
            "window_sec": 120,
            "avg_latency_ms": 1.0,
            "p50_ms": 1.0,
            "p95_ms": 1.0,
            "p99_ms": 1.0,
            "method_summary_count": 1,
            "method_summary_limit": 8,
            "method_summaries_truncated": False,
            "methods": [
                {
                    "protocol": detail_protocol,
                    "method": operation,
                    "path": "resource",
                    "total": 1,
                    "attributes": detail_attributes(detail_protocol, operation),
                    "status_counts": [{"status": 0, "count": 1}],
                },
            ],
        }
    return smoke


def valid_overhead(spec):
    return {
        "protocol": spec.overhead_protocol,
        "duration_seconds": 60,
        "failures": [],
        "max_drop_delta": 0,
        "verdict": {
            "status": "pass",
            "primary_cause": "none",
            "causes": [],
            "reason": "No drop, reserve failure, resource budget, gRPC uprobe, or server backpressure failure was observed.",
            "action": "Continue canary or promotion validation for this protocol context.",
        },
        "agents": {
            "before_connected": 1,
            "before_total": 1,
            "before_nodes": ["node-a"],
            "after_connected": 1,
            "after_total": 1,
            "after_nodes": ["node-a"],
            "by_node": {
                "node-a": {
                    "connected": True,
                    "delta": {
                        "events_read": 100,
                        "events_filtered": 10,
                        "events_enqueued": 90,
                        "events_sent": 90,
                        "conn_hints_sent": 4,
                        "telemetry_sent": 2,
                        "events_dropped": 0,
                        "conn_hints_dropped": 0,
                        "telemetry_dropped": 0,
                        "bpf_main_events_submitted": 100,
                        "bpf_main_ringbuf_reserve_failed": 0,
                        "bpf_grpc_events_submitted": 0,
                        "bpf_grpc_ringbuf_reserve_failed": 0,
                        "bpf_ssl_events_submitted": 0,
                        "bpf_ssl_ringbuf_reserve_failed": 0,
                    },
                    "rates": {
                        "events_read_per_sec": 1.667,
                        "events_filtered_per_sec": 0.167,
                        "events_enqueued_per_sec": 1.5,
                        "events_sent_per_sec": 1.5,
                        "conn_hints_sent_per_sec": 0.067,
                        "telemetry_sent_per_sec": 0.033,
                        "bpf_main_events_submitted_per_sec": 1.667,
                        "bpf_grpc_events_submitted_per_sec": 0,
                        "bpf_ssl_events_submitted_per_sec": 0,
                    },
                },
            },
        },
        "server_delta": {
            "hub_client_drops": 0,
            "store_subscriber_drops": 0,
        },
        "resources": {
            "after": {
                "available": True,
                "pods": {
                    "nefi-agent-a": {
                        "role": "agent",
                        "node_name": "node-a",
                        "cpu_millicores": 40,
                        "memory_mib": 89,
                    },
                    "nefi-server-a": {
                        "role": "server",
                        "cpu_millicores": 16,
                        "memory_mib": 56,
                    },
                },
            },
            "failures": [],
            "thresholds": dict(RESOURCE_THRESHOLDS),
        },
    }


def valid_soak(spec):
    return {
        "status": "pass",
        "protocol": spec.overhead_protocol,
        "duration_seconds": 60,
        "failures": [],
        "max_drop_delta": 0,
        "overhead": {
            "protocol": spec.overhead_protocol,
            "resource_thresholds": dict(RESOURCE_THRESHOLDS),
        },
        "restart_check": {"checked_pods": 2, "checked_containers": 2, "identity_checked": True, "failures": []},
        "smoke": {
            "enabled": True,
            "expectations": {
                key: True for key in spec.soak_expectations
            },
        },
    }


def valid_cleanup(spec):
    return {
        "kind": "protocol_cleanup",
        "protocol": spec.cleanup_protocol,
        "config_key": spec.cleanup_config_key,
        "config_value": "false",
        "config_disabled": True,
        "agent_bpf_protocol_filter_checked": True,
        "agent_bpf_protocol_filter_expected": gate.DEFAULT_BPF_PROTOCOL_FILTER,
        "agent_bpf_protocol_filter_default": True,
        "agent_bpf_protocol_filters": {
            "nefi-agent-a": gate.DEFAULT_BPF_PROTOCOL_FILTER,
        },
        "agent_bpf_protocol_filter_errors": [],
        "failures": [],
    }


class ProtocolGateCheckTest(unittest.TestCase):
    def test_all_protocol_specs_accept_valid_evidence(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            with self.subTest(protocol=protocol):
                self.assertEqual(gate.validate_smoke(valid_smoke(spec), spec), [])
                self.assertEqual(
                    gate.validate_overhead(
                        valid_overhead(spec),
                        spec,
                        max_drop_delta=0,
                        allow_ssl_events=False,
                        require_resource_thresholds=True,
                    ),
                    [],
                )
                self.assertEqual(
                    gate.validate_soak(
                        valid_soak(spec),
                        spec,
                        max_drop_delta=0,
                        require_soak=True,
                        require_resource_thresholds=True,
                    ),
                    [],
                )
                self.assertEqual(gate.validate_cleanup(valid_cleanup(spec), spec), [])

    def test_smoke_requires_optional_window_and_expectation_evidence(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            first_label = spec.semantic_labels[0]
            first_expectation = spec.smoke_expectations[0]
            with self.subTest(protocol=protocol, field="expectations_missing"):
                smoke = valid_smoke(spec)
                smoke.pop("optional_protocol_expectations")
                self.assertIn(
                    "smoke optional_protocol_expectations is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="expectation_label_missing"):
                smoke = valid_smoke(spec)
                smoke["optional_protocol_expectations"].pop(first_expectation)
                self.assertIn(
                    f"smoke optional_protocol_expectations.{first_expectation} is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="expectation_false"):
                smoke = valid_smoke(spec)
                smoke["optional_protocol_expectations"][first_expectation] = False
                self.assertIn(
                    f"smoke optional_protocol_expectations.{first_expectation} is not true",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="window_missing"):
                smoke = valid_smoke(spec)
                smoke.pop("optional_protocol_window")
                self.assertIn(
                    "smoke optional_protocol_window is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="window_not_object"):
                smoke = valid_smoke(spec)
                smoke["optional_protocol_window"] = []
                self.assertIn(
                    "smoke optional_protocol_window is not an object",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="window_label_missing"):
                smoke = valid_smoke(spec)
                smoke["optional_protocol_window"].pop(first_label)
                self.assertIn(
                    f"smoke optional_protocol_window.{first_label} is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="window_wrong_state"):
                smoke = valid_smoke(spec)
                smoke["optional_protocol_window"][first_label]["state"] = "stale_topology_window"
                self.assertIn(
                    f"smoke optional_protocol_window.{first_label}.state='stale_topology_window'",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="window_zero_events"):
                smoke = valid_smoke(spec)
                smoke["optional_protocol_window"][first_label]["semantic_event_count"] = 0
                self.assertIn(
                    f"smoke optional_protocol_window.{first_label}.semantic_event_count is not positive",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="stale_map_missing"):
                smoke = valid_smoke(spec)
                smoke.pop("stale_optional_topology_edges")
                self.assertIn(
                    "smoke stale_optional_topology_edges is missing",
                    gate.validate_smoke(smoke, spec),
                )

    def test_soak_requires_enabled_smoke_and_expectations(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            first_expectation = spec.soak_expectations[0]
            with self.subTest(protocol=protocol, field="smoke_disabled"):
                soak = valid_soak(spec)
                soak["smoke"]["enabled"] = False
                self.assertIn(
                    "soak smoke.enabled is not true",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="expectation_missing"):
                soak = valid_soak(spec)
                soak["smoke"]["expectations"].pop(first_expectation)
                self.assertIn(
                    f"soak smoke.expectations.{first_expectation} is missing",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="duration_zero"):
                soak = valid_soak(spec)
                soak["duration_seconds"] = 0
                self.assertIn(
                    "soak duration_seconds is not positive",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="duration_bool"):
                soak = valid_soak(spec)
                soak["duration_seconds"] = True
                self.assertIn(
                    "soak duration_seconds is not positive",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="max_drop_delta_missing"):
                soak = valid_soak(spec)
                soak.pop("max_drop_delta")
                self.assertIn(
                    "soak max_drop_delta is missing or not numeric",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="max_drop_delta_invalid"):
                soak = valid_soak(spec)
                soak["max_drop_delta"] = "bad"
                self.assertIn(
                    "soak max_drop_delta is missing or not numeric",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="max_drop_delta_negative"):
                soak = valid_soak(spec)
                soak["max_drop_delta"] = -1
                self.assertIn(
                    "soak max_drop_delta=-1, want >= 0",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="restart_check_missing"):
                soak = valid_soak(spec)
                soak.pop("restart_check")
                self.assertIn(
                    "soak restart_check is missing",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="restart_checked_containers_missing"):
                soak = valid_soak(spec)
                soak["restart_check"].pop("checked_containers")
                self.assertIn(
                    "soak restart_check.checked_containers is not positive",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            for identity in (None, False, "true", 1):
                with self.subTest(protocol=protocol, field="restart_identity", identity=identity):
                    soak = valid_soak(spec)
                    if identity is None:
                        soak["restart_check"].pop("identity_checked")
                    else:
                        soak["restart_check"]["identity_checked"] = identity
                    self.assertIn(
                        "soak restart_check.identity_checked is not true",
                        gate.validate_soak(soak, spec, 0, True, True),
                    )
            for count in (None, 0, -1, True, "bad"):
                with self.subTest(protocol=protocol, field="restart_checked_pods", count=count):
                    soak = valid_soak(spec)
                    if count is None:
                        soak["restart_check"].pop("checked_pods")
                    else:
                        soak["restart_check"]["checked_pods"] = count
                    self.assertIn(
                        "soak restart_check.checked_pods is not positive",
                        gate.validate_soak(soak, spec, 0, True, True),
                    )
            with self.subTest(protocol=protocol, field="restart_failures_missing"):
                soak = valid_soak(spec)
                soak["restart_check"].pop("failures")
                self.assertIn(
                    "soak restart_check.failures is missing",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="restart_failures_not_list"):
                soak = valid_soak(spec)
                soak["restart_check"]["failures"] = {}
                self.assertIn(
                    "soak restart_check.failures is not a list",
                    gate.validate_soak(soak, spec, 0, True, True),
                )
            with self.subTest(protocol=protocol, field="restart_failures_present"):
                soak = valid_soak(spec)
                soak["restart_check"]["failures"] = [{"container": "nefi-agent", "delta": 1}]
                self.assertIn(
                    "soak restart failures=[{'container': 'nefi-agent', 'delta': 1}]",
                    gate.validate_soak(soak, spec, 0, True, True),
                )

    def test_all_protocol_specs_reject_kafka_status_violations(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            with self.subTest(protocol=protocol):
                smoke = valid_smoke(spec)
                smoke["kafka_status_code_violations"] = [
                    {"semantic_status": "ERROR_26925"},
                ]
                self.assertIn(
                    "smoke kafka_status_code_violations is not empty",
                    gate.validate_smoke(smoke, spec),
                )

    def test_all_protocol_specs_reject_semantic_status_violations(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            with self.subTest(protocol=protocol):
                smoke = valid_smoke(spec)
                smoke["semantic_status_code_violations"] = [
                    {"semantic_status": "ERROR_404", "semantic_status_code": 200},
                ]
                self.assertIn(
                    "smoke semantic_status_code_violations is not empty",
                    gate.validate_smoke(smoke, spec),
                )

    def test_status_violation_lists_are_required(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            with self.subTest(protocol=protocol, field="semantic_status_code_violations"):
                smoke = valid_smoke(spec)
                smoke.pop("semantic_status_code_violations")
                self.assertIn(
                    "smoke semantic_status_code_violations is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="kafka_status_code_violations"):
                smoke = valid_smoke(spec)
                smoke["kafka_status_code_violations"] = {}
                self.assertIn(
                    "smoke kafka_status_code_violations is not a list",
                    gate.validate_smoke(smoke, spec),
                )

    def test_observation_contract_is_required_for_all_protocols(self):
        for protocol, spec in gate.PROTOCOLS.items():
            for value in (None, True, 1.0, 2):
                with self.subTest(protocol=protocol, version=value):
                    smoke = valid_smoke(spec)
                    smoke["observation_contract_version"] = value
                    self.assertIn("smoke observation_contract_version is missing or unsupported", gate.validate_smoke(smoke, spec))
            for value in (None, {}, [{"reason": "observation claims success"}]):
                with self.subTest(protocol=protocol, violations=value):
                    smoke = valid_smoke(spec)
                    smoke["observation_contract_violations"] = value
                    self.assertTrue(any("observation_contract_violations" in error for error in gate.validate_smoke(smoke, spec)))

    def test_messaging_gate_requires_observation_and_confirmed_evidence(self):
        for protocol in ("amqp", "nats"):
            spec = gate.PROTOCOLS[protocol]
            for field in ("observation_event_protocol_counts", "observation_topology_protocol_counts"):
                for counts in (None, {}, {protocol: 0}, {protocol: True}, {protocol: 1.5}):
                    with self.subTest(protocol=protocol, field=field, counts=counts):
                        smoke = valid_smoke(spec)
                        smoke[field] = counts
                        self.assertIn(f"smoke {field}.{protocol} is not positive", gate.validate_smoke(smoke, spec))
            smoke = valid_smoke(spec)
            detail_key, _ = gate.LATENCY_DETAIL_BY_CHECK[spec.latency_checks[0]]
            smoke[detail_key]["sample_count"] = 0
            self.assertTrue(gate.validate_smoke(smoke, spec), "observations cannot replace confirmed latency evidence")

    def test_smoke_rejects_boolean_numeric_evidence(self):
        spec = gate.PROTOCOLS["kafka"]
        cases = (
            (
                "zero_check_bool",
                lambda smoke: smoke["checks"].update({"unexpected_edges": False}),
                "smoke check unexpected_edges=False, want 0",
            ),
            (
                "topology_count_bool",
                lambda smoke: smoke["topology_protocol_counts"].update({"kafka": True}),
                "smoke topology_protocol_counts.kafka is not positive",
            ),
            (
                "operation_count_bool",
                lambda smoke: smoke["event_semantic_operation_counts"]["kafka"].update({"FETCH": True}),
                "smoke event_semantic_operation_counts.kafka.FETCH is not positive",
            ),
            (
                "latency_sample_count_bool",
                lambda smoke: smoke["kafka_latency"].update({"sample_count": True}),
                "smoke kafka_latency lacks edge latency summary evidence",
            ),
            (
                "method_total_bool",
                lambda smoke: smoke["kafka_latency"]["methods"][0].update({"total": True}),
                "smoke kafka_latency.methods[] lacks kafka required operation/status/attributes evidence",
            ),
            (
                "status_count_bool",
                lambda smoke: smoke["kafka_latency"]["methods"][0]["status_counts"][0].update({"count": True}),
                "smoke kafka_latency.methods[] lacks kafka required operation/status/attributes evidence",
            ),
        )
        for name, mutate, expected in cases:
            smoke = valid_smoke(spec)
            mutate(smoke)
            with self.subTest(case=name):
                self.assertIn(expected, gate.validate_smoke(smoke, spec))

    def test_smoke_window_evidence_is_required(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            for field in gate.SMOKE_WINDOW_KEYS:
                with self.subTest(protocol=protocol, field=field):
                    smoke = valid_smoke(spec)
                    smoke.pop(field)
                    self.assertIn(
                        f"smoke {field} is missing or out of range",
                        gate.validate_smoke(smoke, spec),
                    )

            with self.subTest(protocol=protocol, field="window_out_of_range"):
                smoke = valid_smoke(spec)
                smoke["topology_window_sec"] = 301
                self.assertIn(
                    "smoke topology_window_sec is missing or out of range",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="window_fractional"):
                smoke = valid_smoke(spec)
                smoke["edge_latency_window_sec"] = 120.5
                self.assertIn(
                    "smoke edge_latency_window_sec is missing or out of range",
                    gate.validate_smoke(smoke, spec),
                )

    def test_latency_detail_status_counts_are_required(self):
        def remove_detail(smoke, detail_key, _detail_protocol):
            smoke.pop(detail_key)

        def remove_status_counts(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0].pop("status_counts")

        def zero_success_count(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0]["status_counts"] = [{"status": 0, "count": 0}]

        def set_wrong_protocol(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0]["protocol"] = "http"

        def set_wrong_operation(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0]["method"] = "UNKNOWN"

        def remove_attributes(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0].pop("attributes")

        def remove_required_attribute(smoke, detail_key, detail_protocol):
            required_attr = gate.REQUIRED_DETAIL_ATTRIBUTES_BY_PROTOCOL[detail_protocol][0]
            smoke[detail_key]["methods"][0]["attributes"].pop(required_attr, None)

        def add_unsafe_attribute(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0]["attributes"]["payload"] = "secret-payload"

        def zero_total(smoke, detail_key, _detail_protocol):
            smoke[detail_key]["methods"][0]["total"] = 0

        cases = (
            ("detail_missing", remove_detail),
            ("status_counts_missing", remove_status_counts),
            ("success_count_zero", zero_success_count),
            ("wrong_protocol", set_wrong_protocol),
            ("wrong_operation", set_wrong_operation),
            ("attributes_missing", remove_attributes),
            ("required_attribute_missing", remove_required_attribute),
            ("unsafe_attribute_present", add_unsafe_attribute),
            ("zero_total", zero_total),
        )

        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            for latency_check in spec.latency_checks:
                detail_key, detail_protocol = gate.LATENCY_DETAIL_BY_CHECK[latency_check]
                for field, mutate in cases:
                    smoke = valid_smoke(spec)
                    mutate(smoke, detail_key, detail_protocol)
                    with self.subTest(protocol=protocol, latency_check=latency_check, field=field):
                        self.assertIn(
                            f"smoke {detail_key}.methods[] lacks {detail_protocol} required operation/status/attributes evidence",
                            gate.validate_smoke(smoke, spec),
                        )

    def test_latency_detail_summary_evidence_fields_are_required(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            for latency_check in spec.latency_checks:
                detail_key, _ = gate.LATENCY_DETAIL_BY_CHECK[latency_check]
                for field in (
                    "sample_count",
                    "sample_limit",
                    "total_latency_samples",
                    "samples_truncated",
                    "matched_events",
                    "scanned_events",
                    "scan_limit",
                    "scan_limited",
                    "window_sec",
                    "avg_latency_ms",
                    "p50_ms",
                    "p95_ms",
                    "p99_ms",
                    "method_summary_count",
                    "method_summary_limit",
                    "method_summaries_truncated",
                ):
                    smoke = valid_smoke(spec)
                    smoke[detail_key].pop(field)
                    with self.subTest(protocol=protocol, latency_check=latency_check, field=field):
                        failures = gate.validate_smoke(smoke, spec)
                        self.assertIn(
                            f"smoke {detail_key} lacks edge latency summary evidence",
                            failures,
                        )
                        if field == "p50_ms":
                            self.assertIn(f"smoke {detail_key}.p50_ms is missing or not positive", failures)

    def test_latency_detail_window_must_match_smoke_window(self):
        spec = gate.PROTOCOLS["nats"]
        smoke = valid_smoke(spec)
        smoke["nats_detail"]["window_sec"] = 60

        self.assertIn(
            "smoke nats_detail.window_sec=60, want edge_latency_window_sec=120",
            gate.validate_smoke(smoke, spec),
        )

    def test_latency_detail_total_samples_must_cover_returned_samples(self):
        spec = gate.PROTOCOLS["kafka"]
        smoke = valid_smoke(spec)
        smoke["kafka_latency"]["sample_count"] = 2
        smoke["kafka_latency"]["total_latency_samples"] = 1

        self.assertIn(
            "smoke kafka_latency lacks edge latency summary evidence",
            gate.validate_smoke(smoke, spec),
        )

    def test_latency_detail_limit_metadata_must_be_consistent(self):
        spec = gate.PROTOCOLS["kafka"]
        cases = (
            ("sample_count_exceeds_limit", lambda detail: detail.update({"sample_count": 2, "sample_limit": 1})),
            (
                "matched_events_exceeds_scanned",
                lambda detail: detail.update({"matched_events": 2, "scanned_events": 1}),
            ),
            (
                "total_latency_samples_exceeds_matched",
                lambda detail: detail.update({"total_latency_samples": 2, "matched_events": 1}),
            ),
            (
                "total_latency_samples_exceeds_sample_without_truncated_flag",
                lambda detail: detail.update({"total_latency_samples": 2, "matched_events": 2}),
            ),
            (
                "scanned_events_exceeds_scan_limit",
                lambda detail: detail.update({"scanned_events": 2, "scan_limit": 1}),
            ),
            (
                "method_count_exceeds_method_limit_without_truncated_flag",
                lambda detail: detail.update({"method_summary_count": 9, "method_summary_limit": 8}),
            ),
            ("method_count_below_returned_methods", lambda detail: detail.update({"method_summary_count": 0})),
            ("method_limit_below_returned_methods", lambda detail: detail.update({"method_summary_limit": 0})),
            ("truncation_flag_not_bool", lambda detail: detail.update({"samples_truncated": "false"})),
        )
        for name, mutate in cases:
            smoke = valid_smoke(spec)
            mutate(smoke["kafka_latency"])
            with self.subTest(case=name):
                failures = gate.validate_smoke(smoke, spec)
                self.assertIn(
                    "smoke kafka_latency lacks edge latency summary evidence",
                    failures,
                )
                if name == "total_latency_samples_exceeds_sample_without_truncated_flag":
                    self.assertIn(
                        "smoke kafka_latency.samples_truncated=False with total_latency_samples=2 above sample_count=1",
                        failures,
                    )

    def test_latency_detail_truncated_counts_are_valid_with_flags(self):
        spec = gate.PROTOCOLS["kafka"]
        smoke = valid_smoke(spec)
        smoke["kafka_latency"].update(
            {
                "sample_count": 1,
                "total_latency_samples": 2,
                "samples_truncated": True,
                "matched_events": 2,
                "scanned_events": 2,
                "method_summary_count": 9,
                "method_summary_limit": 8,
                "method_summaries_truncated": True,
            },
        )

        self.assertNotIn(
            "smoke kafka_latency lacks edge latency summary evidence",
            gate.validate_smoke(smoke, spec),
        )

    def test_latency_detail_percentiles_must_be_monotonic(self):
        spec = gate.PROTOCOLS["kafka"]
        cases = (
            ("p50_exceeds_p95", {"p50_ms": 6.0, "p95_ms": 5.0, "p99_ms": 7.0}),
            ("p95_exceeds_p99", {"p50_ms": 3.0, "p95_ms": 8.0, "p99_ms": 7.0}),
        )
        for name, values in cases:
            smoke = valid_smoke(spec)
            smoke["kafka_latency"].update(values)
            with self.subTest(case=name):
                failures = gate.validate_smoke(smoke, spec)
                self.assertIn(
                    "smoke kafka_latency lacks edge latency summary evidence",
                    failures,
                )
                if name == "p50_exceeds_p95":
                    self.assertIn("smoke kafka_latency.p50_ms=6 exceeds p95_ms=5", failures)
                if name == "p95_exceeds_p99":
                    self.assertIn("smoke kafka_latency.p95_ms=8 exceeds p99_ms=7", failures)

    def test_cassandra_keyspace_attribute_is_required(self):
        spec = gate.PROTOCOLS["cassandra"]
        smoke = valid_smoke(spec)
        smoke["cassandra_latency"]["methods"][0]["attributes"].pop("keyspace")

        self.assertIn(
            "smoke cassandra_latency.methods[] lacks cassandra required operation/status/attributes evidence",
            gate.validate_smoke(smoke, spec),
        )

    def test_operation_counts_are_required(self):
        for protocol, spec in sorted(gate.PROTOCOLS.items()):
            first_protocol, first_operations = spec.required_operations[0]
            first_operation = first_operations[0]
            with self.subTest(protocol=protocol, field="operation_counts_missing"):
                smoke = valid_smoke(spec)
                smoke.pop("event_semantic_operation_counts")
                self.assertIn(
                    "smoke event_semantic_operation_counts is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="protocol_missing"):
                smoke = valid_smoke(spec)
                smoke["event_semantic_operation_counts"].pop(first_protocol)
                self.assertIn(
                    f"smoke event_semantic_operation_counts.{first_protocol} is missing",
                    gate.validate_smoke(smoke, spec),
                )
            with self.subTest(protocol=protocol, field="operation_zero"):
                smoke = valid_smoke(spec)
                smoke["event_semantic_operation_counts"][first_protocol][first_operation] = 0
                self.assertIn(
                    f"smoke event_semantic_operation_counts.{first_protocol}.{first_operation} is not positive",
                    gate.validate_smoke(smoke, spec),
                )

    def test_operation_summary_reports_required_counts(self):
        sql = gate.PROTOCOLS["sql"]
        self.assertEqual(
            gate.operation_summary(valid_smoke(sql), sql),
            "postgresql:{CREATE:10, INSERT:10, SELECT:10}, mysql:{CREATE:10, INSERT:10, SELECT:10}",
        )

        kafka = gate.PROTOCOLS["kafka"]
        self.assertEqual(
            gate.operation_summary(valid_smoke(kafka), kafka),
            "kafka:{FETCH:10, PRODUCE:10}",
        )

    def test_detail_evidence_summary_reports_required_attributes(self):
        sql = gate.PROTOCOLS["sql"]
        self.assertEqual(
            gate.detail_evidence_summary(valid_smoke(sql), sql),
            (
                "postgresql:CREATE[operation,command,table,status] latency(avg:1,p50:1,p95:1,p99:1), "
                "mysql:CREATE[operation,command,table,status] latency(avg:1,p50:1,p95:1,p99:1)"
            ),
        )

        kafka = gate.PROTOCOLS["kafka"]
        self.assertEqual(
            gate.detail_evidence_summary(valid_smoke(kafka), kafka),
            "kafka:FETCH[api,direction,topic,status] latency(avg:1,p50:1,p95:1,p99:1)",
        )

        cassandra = gate.PROTOCOLS["cassandra"]
        self.assertEqual(
            gate.detail_evidence_summary(valid_smoke(cassandra), cassandra),
            "cassandra:INSERT[operation,keyspace,table,status] latency(avg:1,p50:1,p95:1,p99:1)",
        )

    def test_resource_thresholds_reject_missing_bool_and_negative_values(self):
        self.assertTrue(gate.has_resource_thresholds(RESOURCE_THRESHOLDS))
        self.assertTrue(gate.has_resource_thresholds({
            key: str(value) for key, value in RESOURCE_THRESHOLDS.items()
        }))

        missing = dict(RESOURCE_THRESHOLDS)
        missing.pop("server_memory_mib")
        self.assertFalse(gate.has_resource_thresholds(missing))

        bool_value = dict(RESOURCE_THRESHOLDS)
        bool_value["agent_cpu_millicores"] = True
        self.assertFalse(gate.has_resource_thresholds(bool_value))

        negative = dict(RESOURCE_THRESHOLDS)
        negative["server_cpu_millicores"] = -1
        self.assertFalse(gate.has_resource_thresholds(negative))

        nonfinite = dict(RESOURCE_THRESHOLDS)
        nonfinite["agent_memory_mib"] = "NaN"
        self.assertFalse(gate.has_resource_thresholds(nonfinite))

        infinite = dict(RESOURCE_THRESHOLDS)
        infinite["agent_memory_mib"] = "Infinity"
        self.assertFalse(gate.has_resource_thresholds(infinite))

    def test_overhead_requires_resource_samples_for_gated_evidence(self):
        spec = gate.PROTOCOLS["kafka"]

        malformed = valid_overhead(spec)
        malformed["resources"] = "bad"
        failures = gate.validate_overhead(
            malformed,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead resources.thresholds missing required CPU/memory budget", failures)
        self.assertIn("overhead resources is missing", failures)

        unavailable = valid_overhead(spec)
        unavailable["resources"]["after"] = {"available": False}
        self.assertIn(
            "overhead resources.after is unavailable",
            gate.validate_overhead(
                unavailable,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
        )

        no_server = valid_overhead(spec)
        no_server["resources"]["after"]["pods"].pop("nefi-server-a")
        self.assertIn(
            "overhead resources.after.pods has no server sample",
            gate.validate_overhead(
                no_server,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
        )

        invalid_cpu = valid_overhead(spec)
        invalid_cpu["resources"]["after"]["pods"]["nefi-agent-a"]["cpu_millicores"] = True
        self.assertIn(
            "overhead resources.after.pods.nefi-agent-a.cpu_millicores is missing or not numeric",
            gate.validate_overhead(
                invalid_cpu,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
        )

        missing_agent_resource = valid_overhead(spec)
        missing_agent_resource["agents"].update({
            "before_connected": 2,
            "before_total": 2,
            "before_nodes": ["node-a", "node-b"],
            "after_connected": 2,
            "after_total": 2,
            "after_nodes": ["node-a", "node-b"],
        })
        missing_agent_resource["agents"]["by_node"]["node-b"] = copy.deepcopy(
            missing_agent_resource["agents"]["by_node"]["node-a"],
        )
        self.assertIn(
            "overhead resources.after.pods agent sample count=1, want after_total=2",
            gate.validate_overhead(
                missing_agent_resource,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
        )

        wrong_agent_resource_node = valid_overhead(spec)
        wrong_agent_resource_node["resources"]["after"]["pods"]["nefi-agent-a"]["node_name"] = "node-b"
        self.assertIn(
            "overhead resources.after.pods agent node set=['node-b'], want after_nodes=['node-a']",
            gate.validate_overhead(
                wrong_agent_resource_node,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
        )

    def test_cleanup_rejects_non_default_bpf_filter_after_disable(self):
        spec = gate.PROTOCOLS["kafka-live"]
        cleanup = valid_cleanup(spec)
        cleanup["agent_bpf_protocol_filter_default"] = False
        cleanup["agent_bpf_protocol_filters"] = {
            "nefi-agent-a": f"{gate.DEFAULT_BPF_PROTOCOL_FILTER},Kafka",
        }
        failures = gate.validate_cleanup(cleanup, spec)
        self.assertIn("cleanup agent_bpf_protocol_filter_default is not true", failures)
        self.assertTrue(any("cleanup agent_bpf_protocol_filters" in failure for failure in failures))

    def test_extract_json_objects_uses_last_matching_summaries(self):
        spec = gate.PROTOCOLS["amqp"]
        bad_smoke = valid_smoke(spec)
        bad_smoke["checks"]["amqp_detail_ok"] = False
        good_smoke = valid_smoke(spec)
        overhead = valid_overhead(spec)
        log = "\n".join([
            "[smoke] PASS",
            json.dumps(bad_smoke),
            "[smoke] PASS",
            json.dumps(good_smoke),
            "[overhead] PASS",
            json.dumps(overhead),
        ])

        objects = gate.extract_json_objects(log)
        self.assertGreaterEqual(len(objects), 3)
        smoke = gate.last_matching(objects, gate.is_smoke_summary)
        self.assertEqual(gate.validate_smoke(smoke, spec), [])
        self.assertEqual(gate.last_matching(objects, gate.is_overhead_summary), overhead)

    def test_drop_delta_and_ssl_events_are_gated(self):
        spec = gate.PROTOCOLS["nats"]
        overhead = valid_overhead(spec)
        delta = overhead["agents"]["by_node"]["node-a"]["delta"]
        delta["events_dropped"] = 1
        delta["bpf_ssl_events_submitted"] = 1

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead agent node-a delta.events_dropped=1, want <= 0", failures)
        self.assertIn("overhead agent node-a delta.bpf_ssl_events_submitted=1, want 0", failures)

        allowed_ssl = copy.deepcopy(overhead)
        allowed_ssl["agents"]["by_node"]["node-a"]["delta"]["events_dropped"] = 0
        self.assertEqual(
            gate.validate_overhead(
                allowed_ssl,
                spec,
                max_drop_delta=0,
                allow_ssl_events=True,
                require_resource_thresholds=True,
            ),
            [],
        )

    def test_overhead_requires_current_telemetry_schema(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        overhead["agents"]["by_node"]["node-a"]["delta"].pop("events_read")
        overhead["agents"]["by_node"]["node-a"]["rates"].pop("events_read_per_sec")

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead agent node-a delta.events_read is missing", failures)
        self.assertIn("overhead agent node-a rates.events_read_per_sec is missing", failures)

    def test_overhead_requires_agent_connection_count_schema(self):
        spec = gate.PROTOCOLS["kafka"]
        cases = (
            (
                "missing_before_connected",
                lambda overhead: overhead["agents"].pop("before_connected"),
                "overhead agents.before_connected is missing or not a non-negative integer",
            ),
            (
                "zero_before_total",
                lambda overhead: overhead["agents"].update({"before_total": 0, "before_connected": 0}),
                "overhead agents.before_total is not positive",
            ),
            (
                "before_mismatch",
                lambda overhead: overhead["agents"].update({"before_connected": 1, "before_total": 2}),
                "overhead before_connected does not match before_total",
            ),
            (
                "after_total_bool",
                lambda overhead: overhead["agents"].update({"after_total": True}),
                "overhead agents.after_total is missing or not a non-negative integer",
            ),
            (
                "missing_before_nodes",
                lambda overhead: overhead["agents"].pop("before_nodes"),
                "overhead agents.before_nodes is missing or not a non-empty string list",
            ),
            (
                "node_set_changed",
                lambda overhead: overhead["agents"].update({"after_nodes": ["node-b"]}),
                "overhead agent node set changed during overhead window: before=['node-a'], after=['node-b']",
            ),
            (
                "agent_total_changed",
                lambda overhead: overhead["agents"].update({"after_connected": 2, "after_total": 2}),
                "overhead before_total does not match after_total",
            ),
            (
                "by_node_count_mismatch",
                lambda overhead: overhead["agents"].update({"after_connected": 2, "after_total": 2}),
                "overhead agents.by_node count=1, want after_total=2",
            ),
        )
        for name, mutate, expected in cases:
            overhead = valid_overhead(spec)
            mutate(overhead)
            with self.subTest(case=name):
                self.assertIn(
                    expected,
                    gate.validate_overhead(
                        overhead,
                        spec,
                        max_drop_delta=0,
                        allow_ssl_events=False,
                        require_resource_thresholds=True,
                    ),
                )

    def test_overhead_allows_explicit_single_connected_agent_with_stale_registry_entry(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        overhead["expected_connected_agents"] = 1
        overhead["agents"].update(
            {
                "before_total": 2,
                "before_nodes": ["node-a", "node-b"],
                "after_total": 2,
                "after_nodes": ["node-a", "node-b"],
            },
        )
        disconnected = copy.deepcopy(overhead["agents"]["by_node"]["node-a"])
        disconnected["connected"] = False
        for section in ("delta", "rates"):
            disconnected[section] = {key: 0 for key in disconnected[section]}
        overhead["agents"]["by_node"]["node-b"] = disconnected

        self.assertEqual(
            gate.validate_overhead(
                overhead,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
            [],
        )

    def test_overhead_rejects_invalid_explicit_connected_agent_count(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        overhead["expected_connected_agents"] = 0

        self.assertIn(
            "overhead expected_connected_agents is not a positive integer",
            gate.validate_overhead(
                overhead,
                spec,
                max_drop_delta=0,
                allow_ssl_events=False,
                require_resource_thresholds=True,
            ),
        )

    def test_overhead_rejects_boolean_numeric_telemetry(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        delta = overhead["agents"]["by_node"]["node-a"]["delta"]
        rates = overhead["agents"]["by_node"]["node-a"]["rates"]
        delta["events_read"] = True
        delta["events_dropped"] = False
        delta["events_enqueued"] = float("nan")
        rates["events_read_per_sec"] = True
        rates["events_enqueued_per_sec"] = "Infinity"

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead agent node-a delta.events_read is not numeric", failures)
        self.assertIn("overhead agent node-a delta.events_dropped is not numeric", failures)
        self.assertIn("overhead agent node-a delta.events_enqueued is not numeric", failures)
        self.assertIn("overhead agent node-a rates.events_read_per_sec is not numeric", failures)
        self.assertIn("overhead agent node-a rates.events_enqueued_per_sec is not numeric", failures)

    def test_overhead_requires_positive_duration(self):
        spec = gate.PROTOCOLS["kafka"]
        for value in (0, -1, None, True):
            with self.subTest(value=value):
                overhead = valid_overhead(spec)
                overhead["duration_seconds"] = value
                self.assertIn(
                    "overhead duration_seconds is not positive",
                    gate.validate_overhead(
                        overhead,
                        spec,
                        max_drop_delta=0,
                        allow_ssl_events=False,
                        require_resource_thresholds=True,
                    ),
                )

    def test_overhead_requires_positive_aggregate_traffic(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        delta = overhead["agents"]["by_node"]["node-a"]["delta"]
        rates = overhead["agents"]["by_node"]["node-a"]["rates"]
        for key in gate.POSITIVE_OVERHEAD_DELTA_KEYS:
            delta[key] = 0
        for key in gate.POSITIVE_OVERHEAD_RATE_KEYS:
            rates[key] = 0

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead aggregate delta.events_read is not positive", failures)
        self.assertIn("overhead aggregate delta.events_enqueued is not positive", failures)
        self.assertIn("overhead aggregate delta.events_sent is not positive", failures)
        self.assertIn("overhead aggregate delta.bpf_main_events_submitted is not positive", failures)
        self.assertIn("overhead aggregate rates.events_read_per_sec is not positive", failures)
        self.assertIn("overhead aggregate rates.events_enqueued_per_sec is not positive", failures)
        self.assertIn("overhead aggregate rates.events_sent_per_sec is not positive", failures)
        self.assertIn("overhead aggregate rates.bpf_main_events_submitted_per_sec is not positive", failures)

    def test_overhead_requires_drop_summary_schema(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        overhead.pop("max_drop_delta")
        overhead["server_delta"].pop("hub_client_drops")

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead max_drop_delta is missing or not numeric", failures)
        self.assertIn("overhead server_delta.hub_client_drops is missing or not numeric", failures)

    def test_overhead_rejects_invalid_drop_summary_values(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        overhead["max_drop_delta"] = "bad"
        overhead["server_delta"]["hub_client_drops"] = -1
        overhead["server_delta"]["store_subscriber_drops"] = "bad"

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead max_drop_delta is missing or not numeric", failures)
        self.assertIn("overhead server_delta.hub_client_drops=-1, want >= 0", failures)
        self.assertIn("overhead server_delta.store_subscriber_drops is missing or not numeric", failures)

    def test_overhead_requires_pass_verdict(self):
        spec = gate.PROTOCOLS["kafka"]
        overhead = valid_overhead(spec)
        overhead["verdict"]["status"] = "fail"
        overhead["verdict"]["primary_cause"] = "server_backpressure"
        overhead["verdict"]["action"] = "Reduce UI/WebSocket clients."

        failures = gate.validate_overhead(
            overhead,
            spec,
            max_drop_delta=0,
            allow_ssl_events=False,
            require_resource_thresholds=True,
        )
        self.assertIn("overhead verdict.status='fail', want 'pass'", failures)


if __name__ == "__main__":
    unittest.main()
