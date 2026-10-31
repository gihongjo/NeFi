#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d "${ROOT_DIR}/source/.tmp-protocol-registry.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

cat >"${tmp_dir}/main.go" <<'GO'
package main

import (
	"encoding/json"
	"fmt"
	"strings"

	"github.com/gihongjo/nefi/internal/model"
)

type protocolOption struct {
	ID           string `json:"id"`
	DisplayLabel string `json:"display_label"`
	FilterLabel  string `json:"filter_label"`
}

type driftPayload struct {
	Protocols                 []protocolOption    `json:"protocols"`
	AttributeKeys             map[string][]string `json:"attribute_keys"`
	EnableGroups              []string            `json:"enable_groups"`
	DefaultBPFProtocolFilter   string              `json:"default_bpf_protocol_filter"`
	OperationResourceKeyLimit int                 `json:"operation_resource_key_limit"`
	AttributeValueLimit       int                 `json:"attribute_value_limit"`
}

func main() {
	seen := make(map[string]struct{})
	seenEnableGroup := make(map[string]struct{})
	options := make([]protocolOption, 0)
	enableGroups := make([]string, 0)
	attributeKeys := make(map[string][]string)
	for _, spec := range model.ProtocolSpecs() {
		if spec.EnableGroup != "" {
			group := string(spec.EnableGroup)
			if _, ok := seenEnableGroup[group]; !ok {
				seenEnableGroup[group] = struct{}{}
				enableGroups = append(enableGroups, group)
			}
		}
		if spec.SemanticLabel == "" {
			continue
		}
		if _, ok := seen[spec.SemanticLabel]; ok {
			continue
		}
		seen[spec.SemanticLabel] = struct{}{}
		filterLabel := spec.FilterLabel
		if filterLabel == "" {
			filterLabel = spec.DisplayLabel
		}
		options = append(options, protocolOption{ID: spec.SemanticLabel, DisplayLabel: spec.DisplayLabel, FilterLabel: filterLabel})
		keys := model.SemanticProtocolAttributeKeys(spec.SemanticLabel)
		if len(keys) > 0 {
			attributeKeys[spec.SemanticLabel] = keys
		}
	}
	options = append(options, protocolOption{ID: model.SemanticProtocolTCP, DisplayLabel: "TCP", FilterLabel: "TCP"})

	payload, err := json.Marshal(driftPayload{
		Protocols:                 options,
		AttributeKeys:             attributeKeys,
		EnableGroups:              enableGroups,
		DefaultBPFProtocolFilter:   protocolFilter(model.MainTracepointProtocols(nil)),
		OperationResourceKeyLimit: model.SemanticOperationResourceKeyLimit,
		AttributeValueLimit:       model.SemanticAttributeValueLimit,
	})
	if err != nil {
		panic(err)
	}
	fmt.Println(string(payload))
}

func protocolFilter(protocols []model.Protocol) string {
	names := make([]string, 0, len(protocols))
	for _, protocol := range protocols {
		names = append(names, protocol.String())
	}
	return strings.Join(names, ",")
}
GO

go_protocol_registry="$(go run "${tmp_dir}/main.go")"
GO_PROTOCOL_REGISTRY="$go_protocol_registry" node --input-type=module <<'NODE'
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

import {
  SEMANTIC_ATTRIBUTE_VALUE_LIMIT,
  SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT,
  protocolAttributeKeys,
  protocolDisplayLabel,
  protocolFilterOptions,
  protocolHasSummaryLabels,
  protocolSummaryLabels,
} from './source/ui/src/lib/protocols.js';

const goRegistry = JSON.parse(process.env.GO_PROTOCOL_REGISTRY || '{}');
const goProtocols = goRegistry.protocols || [];
const goEnableGroups = goRegistry.enable_groups || [];
const uiFilterProtocols = protocolFilterOptions().map(({ id, label }) => ({ id, filter_label: label }));
const goFilterProtocols = goProtocols.map(({ id, filter_label }) => ({ id, filter_label }));
const uiDisplayProtocols = goProtocols.map(({ id }) => ({ id, display_label: protocolDisplayLabel(id) }));
const goDisplayProtocols = goProtocols.map(({ id, display_label }) => ({ id, display_label }));

assert.deepEqual(uiFilterProtocols, goFilterProtocols);
assert.deepEqual(uiDisplayProtocols, goDisplayProtocols);

for (const { id } of goProtocols) {
  if (id === 'tcp') continue;
  assert.equal(protocolHasSummaryLabels(id), true, `missing UI summary labels for ${id}`);
  assert.deepEqual(
    protocolSummaryLabels([id, 'tcp']),
    protocolSummaryLabels([id]),
    `tcp should not change UI summary labels for ${id}`,
  );
}
assert.equal(
  protocolSummaryLabels(['http', 'redis']).section,
  'Operation / Resource',
  'mixed dissimilar protocol summaries should use generic UI labels',
);

const uiAttributeKeys = Object.fromEntries(
  uiFilterProtocols
    .map(({ id }) => [id, protocolAttributeKeys(id)])
    .filter(([, keys]) => keys.length > 0),
);
assert.deepEqual(uiAttributeKeys, goRegistry.attribute_keys || {});
assert.equal(SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT, goRegistry.operation_resource_key_limit);
assert.equal(SEMANTIC_ATTRIBUTE_VALUE_LIMIT, goRegistry.attribute_value_limit);

const smokeText = readFileSync('support/scripts/k8s-smoke-test.sh', 'utf8');
const smokeAllowlistMatch = smokeText.match(/SEMANTIC_ATTRIBUTE_ALLOWLIST = \{([\s\S]*?)\n\}/);
assert.ok(smokeAllowlistMatch, 'k8s smoke test missing SEMANTIC_ATTRIBUTE_ALLOWLIST');
const smokeAttributeKeys = {};
for (const line of smokeAllowlistMatch[1].split('\n')) {
  const match = line.match(/^\s*"([^"]+)":\s*\{([^}]*)\},?\s*$/);
  if (!match) continue;
  smokeAttributeKeys[match[1]] = [...match[2].matchAll(/"([^"]+)"/g)].map(([, key]) => key);
}
assert.deepEqual(smokeAttributeKeys, goRegistry.attribute_keys || {});

const fileText = Object.fromEntries(
  [
    'source/cmd/nefi-agent/main.go',
    'support/deploy/base/agent-daemonset.yaml',
    'support/deploy/agent-daemonset.yaml',
    'support/deploy/overlays/canary/agent-config-patch.yaml',
    'support/deploy/overlays/prod/agent-config-patch.yaml',
    'support/scripts/ci/verify-deploy.sh',
    'support/scripts/k8s-demo-protocol-toggle.sh',
    'support/scripts/protocol-gate-check.py',
  ].map(path => [path, readFileSync(path, 'utf8')]),
);

assert.ok(
  fileText['support/scripts/protocol-gate-check.py'].includes(
    `DEFAULT_BPF_PROTOCOL_FILTER = "${goRegistry.default_bpf_protocol_filter}"`,
  ),
  'protocol-gate-check default BPF protocol filter drifted from Go registry',
);

function parsePythonTupleStringMap(text, constantName) {
  const mapMatch = text.match(new RegExp(`${constantName} = \\{([\\s\\S]*?)\\n\\}`));
  assert.ok(mapMatch, `protocol gate checker missing ${constantName}`);
  const parsed = {};
  for (const line of mapMatch[1].split('\n')) {
    const match = line.match(/^\s*"([^"]+)":\s*\(([^)]*)\),?\s*$/);
    if (!match) continue;
    parsed[match[1]] = [...match[2].matchAll(/"([^"]+)"/g)].map(([, key]) => key);
  }
  return parsed;
}

const gateText = fileText['support/scripts/protocol-gate-check.py'];
const gateAttributeKeys = parsePythonTupleStringMap(gateText, 'ALLOWED_DETAIL_ATTRIBUTES_BY_PROTOCOL');
for (const [protocol, keys] of Object.entries(gateAttributeKeys)) {
  assert.deepEqual(keys, goRegistry.attribute_keys?.[protocol], `protocol gate attribute allowlist drifted for ${protocol}`);
}

const gateRequiredAttributeKeys = parsePythonTupleStringMap(gateText, 'REQUIRED_DETAIL_ATTRIBUTES_BY_PROTOCOL');
assert.deepEqual(
  Object.keys(gateRequiredAttributeKeys).sort(),
  Object.keys(gateAttributeKeys).sort(),
  'protocol gate required attribute protocol set drifted from allowlist protocol set',
);
for (const [protocol, keys] of Object.entries(gateRequiredAttributeKeys)) {
  const allowed = new Set(gateAttributeKeys[protocol] || []);
  const registry = new Set(goRegistry.attribute_keys?.[protocol] || []);
  for (const key of keys) {
    assert.ok(allowed.has(key), `protocol gate required attribute ${protocol}.${key} is missing from gate allowlist`);
    assert.ok(registry.has(key), `protocol gate required attribute ${protocol}.${key} is missing from Go registry`);
  }
}

for (const group of goEnableGroups) {
  const envGroup = group.toUpperCase();
  const configKey = `enable_${group}_semantic`;
  const envName = `NEFI_ENABLE_${envGroup}_SEMANTIC`;
  const argName = `--enable-${group}-semantic=$(NEFI_ENABLE_${envGroup}_SEMANTIC)`;

  for (const path of [
    'support/deploy/base/agent-daemonset.yaml',
    'support/deploy/agent-daemonset.yaml',
    'support/deploy/overlays/canary/agent-config-patch.yaml',
    'support/deploy/overlays/prod/agent-config-patch.yaml',
  ]) {
    assert.match(fileText[path], new RegExp(`\\b${configKey}:\\s+"false"`), `${path} missing default-off ${configKey}`);
  }
  for (const path of ['support/deploy/base/agent-daemonset.yaml', 'support/deploy/agent-daemonset.yaml']) {
    assert.ok(fileText[path].includes(argName), `${path} missing agent arg ${argName}`);
    assert.ok(fileText[path].includes(envName), `${path} missing env ${envName}`);
    assert.ok(fileText[path].includes(`key: ${configKey}`), `${path} missing ConfigMap key binding ${configKey}`);
  }

  assert.ok(fileText['source/cmd/nefi-agent/main.go'].includes(`"enable-${group}-semantic"`), `agent flag missing enable-${group}-semantic`);
  assert.ok(fileText['support/scripts/ci/verify-deploy.sh'].includes(`${configKey}:`), `verify-deploy missing ${configKey}`);
  assert.ok(fileText['support/scripts/ci/verify-deploy.sh'].includes(argName), `verify-deploy missing ${argName}`);
  assert.ok(fileText['support/scripts/k8s-demo-protocol-toggle.sh'].includes(`config_key="${configKey}"`), `protocol toggle missing ${configKey}`);
  assert.ok(fileText['support/scripts/k8s-demo-protocol-toggle.sh'].includes(`env_name="${envName}"`), `protocol toggle missing ${envName}`);
  assert.ok(fileText['support/scripts/k8s-demo-protocol-toggle.sh'].includes(`arg_name='${argName}'`), `protocol toggle missing ${argName}`);
  assert.ok(fileText['support/scripts/protocol-gate-check.py'].includes(`cleanup_config_key="${configKey}"`), `protocol gate check missing cleanup ${configKey}`);
}

console.log('[protocol-registry-drift] PASS');
NODE
