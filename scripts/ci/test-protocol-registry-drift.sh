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
	"github.com/gihongjo/nefi/internal/server/api"
)

type protocolOption struct {
	ID    string `json:"id"`
	Label string `json:"label"`
}

type driftPayload struct {
	Protocols     []protocolOption    `json:"protocols"`
	AttributeKeys map[string][]string `json:"attribute_keys"`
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
		options = append(options, protocolOption{ID: spec.SemanticLabel, Label: spec.DisplayLabel})
		keys := api.EdgeMethodAttributeKeysForProtocol(spec.SemanticLabel)
		if len(keys) > 0 {
			attributeKeys[spec.SemanticLabel] = keys
		}
	}
	options = append(options, protocolOption{ID: model.SemanticProtocolTCP, Label: "TCP"})

	payload, err := json.Marshal(driftPayload{
		Protocols:     options,
		AttributeKeys: attributeKeys,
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

import { protocolAttributeKeys, protocolFilterOptions } from './ui/src/lib/protocols.js';

const goRegistry = JSON.parse(process.env.GO_PROTOCOL_REGISTRY || '{}');
const goProtocols = goRegistry.protocols || [];
const uiProtocols = protocolFilterOptions().map(({ id, label }) => ({ id, label }));

assert.deepEqual(uiProtocols, goProtocols);

const uiAttributeKeys = Object.fromEntries(
  uiProtocols
    .map(({ id }) => [id, protocolAttributeKeys(id)])
    .filter(([, keys]) => keys.length > 0),
);
assert.deepEqual(uiAttributeKeys, goRegistry.attribute_keys || {});
console.log('[protocol-registry-drift] PASS');
NODE
