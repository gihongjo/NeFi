#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT_DIR"

python3 - <<'PY'
from __future__ import annotations

import re
import sys
from pathlib import Path

path = Path("support/docs/improvement-roadmap.ko.md")
text = path.read_text(encoding="utf-8")
lines = text.splitlines()

expected_axes = {
    "코드 품질",
    "기능 정확성",
    "UI 해석성",
    "오버헤드",
    "운영 안정성",
    "재현성",
    "보안",
    "프라이버시",
}
valid_statuses = {"후보", "계획됨", "진행중", "완료", "보류"}
valid_priorities = {"P0", "P1", "P2"}
required_fields = {
    "상태",
    "우선순위",
    "관련 축",
    "문제",
    "목표 동작",
    "작업 방향",
    "완료 기준",
    "검증 방법",
}
banned_combined_axes = {
    "운영 안정성/재현성",
    "보안/프라이버시",
}

errors: list[str] = []

for banned in banned_combined_axes:
    if banned in text:
        errors.append(f"combined axis remains in roadmap: {banned}")

table_axes: set[str] = set()
in_axes_table = False
for line in lines:
    if line.strip() == "공식 독립 평가 축:":
        in_axes_table = True
        continue
    if in_axes_table and line.startswith("## "):
        break
    if not in_axes_table or not line.startswith("|"):
        continue
    cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
    if len(cells) >= 2 and cells[0] not in {"축", "---"}:
        table_axes.add(cells[0])

if table_axes != expected_axes:
    errors.append(f"official axes mismatch: got {sorted(table_axes)}, want {sorted(expected_axes)}")

for axis in expected_axes:
    if f"### {axis}" not in text:
        errors.append(f"missing evaluation section for axis: {axis}")

items: dict[str, dict[str, str]] = {}
current_id: str | None = None
current_fields: dict[str, str] = {}
current_title = ""
section_re = re.compile(r"^### (IR-\d{3}):\s*(.+)$")
row_re = re.compile(r"^\|\s*([^|]+?)\s*\|\s*(.*?)\s*\|$")

for line in lines:
    section_match = section_re.match(line)
    if section_match:
        if current_id is not None:
            items[current_id] = current_fields
        current_id = section_match.group(1)
        current_title = section_match.group(2)
        current_fields = {"제목": current_title}
        continue

    if current_id is None:
        continue

    row_match = row_re.match(line)
    if not row_match:
        continue

    key = row_match.group(1).strip()
    value = row_match.group(2).strip()
    if key in {"항목", "---"}:
        continue
    current_fields[key] = value

if current_id is not None:
    items[current_id] = current_fields

if not items:
    errors.append("no IR items found")

for item_id, fields in sorted(items.items()):
    missing = sorted(required_fields - fields.keys())
    if missing:
        errors.append(f"{item_id} missing required fields: {', '.join(missing)}")
        continue

    for field in required_fields:
        if not fields[field]:
            errors.append(f"{item_id} field is empty: {field}")

    status = fields["상태"]
    if status not in valid_statuses:
        errors.append(f"{item_id} invalid status: {status}")

    priority = fields["우선순위"]
    if priority not in valid_priorities:
        errors.append(f"{item_id} invalid priority: {priority}")

    axes_text = fields["관련 축"]
    if "/" in axes_text:
        errors.append(f"{item_id} related axes must stay independent, got slash expression: {axes_text}")
    axes = [axis.strip() for axis in axes_text.split(",") if axis.strip()]
    if not axes:
        errors.append(f"{item_id} has no related axes")
    for axis in axes:
        if axis not in expected_axes:
            errors.append(f"{item_id} unknown related axis: {axis}")

    for field in ("완료 기준", "검증 방법"):
        if len(fields[field]) < 20:
            errors.append(f"{item_id} {field} is too weak: {fields[field]}")

recommended_ids: set[str] = set()
in_recommended = False
for line in lines:
    if line.strip() == "현재 권장 순서:":
        in_recommended = True
        continue
    if in_recommended and line.startswith("## "):
        break
    if not in_recommended:
        continue
    match = re.search(r"`(IR-\d{3})`", line)
    if match:
        recommended_ids.add(match.group(1))

for item_id in recommended_ids:
    if item_id not in items:
        errors.append(f"recommended item does not exist: {item_id}")

active_ids = {item_id for item_id, fields in items.items() if fields.get("상태") in {"후보", "계획됨", "진행중"}}
if active_ids and not recommended_ids:
    errors.append(f"active items exist but current recommended order is empty: {sorted(active_ids)}")
for item_id in active_ids:
    if item_id not in recommended_ids:
        errors.append(f"active item missing from current recommended order: {item_id}")
for item_id in recommended_ids:
    if items.get(item_id, {}).get("상태") == "완료":
        errors.append(f"completed item should not remain in current recommended order: {item_id}")

if errors:
    for error in errors:
        print(f"[ci] roadmap: {error}", file=sys.stderr)
    sys.exit(1)

print(f"[ci] improvement roadmap PASS: {len(items)} items, {len(table_axes)} axes")
PY
