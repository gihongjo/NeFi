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
	ID    string `json:"id"`
	Label string `json:"label"`
}

func main() {
	seen := make(map[string]struct{})
	options := make([]protocolOption, 0)
	for _, spec := range model.ProtocolSpecs() {
		if spec.SemanticLabel == "" {
			continue
		}
		if _, ok := seen[spec.SemanticLabel]; ok {
			continue
		}
		seen[spec.SemanticLabel] = struct{}{}
		options = append(options, protocolOption{ID: spec.SemanticLabel, Label: spec.DisplayLabel})
	}
	options = append(options, protocolOption{ID: model.SemanticProtocolTCP, Label: "TCP"})

	payload, err := json.Marshal(options)
	if err != nil {
		panic(err)
	}
	fmt.Println(string(payload))
}
GO

go_protocols="$(go run "${tmp_dir}/main.go")"
GO_PROTOCOLS="$go_protocols" node --input-type=module <<'NODE'
import assert from 'node:assert/strict';

import { protocolFilterOptions } from './ui/src/lib/protocols.js';

const goProtocols = JSON.parse(process.env.GO_PROTOCOLS || '[]');
const uiProtocols = protocolFilterOptions().map(({ id, label }) => ({ id, label }));

assert.deepEqual(uiProtocols, goProtocols);
console.log('[protocol-registry-drift] PASS');
NODE
