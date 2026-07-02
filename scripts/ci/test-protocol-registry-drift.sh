#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

tmp_dir="$(mktemp -d "${ROOT_DIR}/.tmp-protocol-registry.XXXXXX")"
trap 'rm -rf "$tmp_dir"' EXIT

cat >"${tmp_dir}/main.go" <<'GO'
package main

import (
	"encoding/json"
	"fmt"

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
	OperationResourceKeyLimit int                 `json:"operation_resource_key_limit"`
	AttributeValueLimit       int                 `json:"attribute_value_limit"`
}

func main() {
	seen := make(map[string]struct{})
	options := make([]protocolOption, 0)
	attributeKeys := make(map[string][]string)
	for _, spec := range model.ProtocolSpecs() {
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
		OperationResourceKeyLimit: model.SemanticOperationResourceKeyLimit,
		AttributeValueLimit:       model.SemanticAttributeValueLimit,
	})
	if err != nil {
		panic(err)
	}
	fmt.Println(string(payload))
}
GO

go_protocol_registry="$(go run "${tmp_dir}/main.go")"
GO_PROTOCOL_REGISTRY="$go_protocol_registry" node --input-type=module <<'NODE'
import assert from 'node:assert/strict';

import {
  SEMANTIC_ATTRIBUTE_VALUE_LIMIT,
  SEMANTIC_OPERATION_RESOURCE_KEY_LIMIT,
  protocolAttributeKeys,
  protocolDisplayLabel,
  protocolFilterOptions,
  protocolHasSummaryLabels,
  protocolSummaryLabels,
} from './ui/src/lib/protocols.js';

const goRegistry = JSON.parse(process.env.GO_PROTOCOL_REGISTRY || '{}');
const goProtocols = goRegistry.protocols || [];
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
console.log('[protocol-registry-drift] PASS');
NODE
