#!/usr/bin/env python3
"""Audit P2 inventory integrity without promoting unverified observations."""

from __future__ import annotations

import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[1]
CORE = (REPO.parent / "koko-core").resolve()
ALLOWED = {"MISSING", "STUB", "PARTIAL", "IMPLEMENTED", "FAILED", "VERIFIED", "BLOCKED", "NOT_APPLICABLE"}
ID_RE = re.compile(r"^P2-(0[1-8])-[0-9a-f]{12}$")


def read(name: str) -> Any:
    return json.loads((ROOT / name).read_text(encoding="utf-8"))


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def git_head(path: Path) -> str | None:
    try:
        return subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"], text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def git_exists(repo: Path, commit: str | None) -> bool:
    if not commit or not re.fullmatch(r"[0-9a-f]{40}", commit):
        return False
    return subprocess.run(["git", "-C", str(repo), "cat-file", "-e", f"{commit}^{{commit}}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode == 0


def git_is_ancestor(repo: Path, ancestor: str | None, descendant: str | None) -> bool:
    if not ancestor or not descendant:
        return False
    return subprocess.run(["git", "-C", str(repo), "merge-base", "--is-ancestor", ancestor, descendant], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode == 0


def audit() -> dict[str, Any]:
    from extract_p2_inventory import source_scan, source_scope, scope_hash

    errors: list[str] = []
    warnings: list[str] = []
    inventory = read("inventory.json")
    mapping = read("implementation-map.json").get("requirements", {})
    migration = read("migration-matrix.json").get("rows", [])
    graph = read("dependency-graph.json")
    packages = read("work-packages.json").get("packages", [])
    progress = read("progress.json")
    pins = read("sources.lock.json").get("sources", {})
    baseline = read("baseline.lock.json")
    rows = inventory.get("entries", [])
    ids = [row.get("id") for row in rows]
    if not rows:
        errors.append("empty P2 inventory")
    if len(ids) != len(set(ids)):
        errors.append("duplicate P2 IDs")
    if any(not isinstance(ident, str) or not ID_RE.fullmatch(ident) for ident in ids):
        errors.append("invalid stable P2 ID")
    group_ids = set(inventory.get("groups", {}))
    if group_ids != {row.get("group_id") for row in rows}:
        errors.append("group catalog does not match discovered entries")
    package_ids = {package.get("id") for package in packages}
    if len(package_ids) != len(packages) or package_ids != set(progress.get("packages", {})):
        errors.append("work-package/progress IDs differ")
    package_groups = {package.get("group_id") for package in packages}
    if package_groups != group_ids:
        errors.append("work packages do not cover exactly the P2 groups")
    for package in packages:
        if not set(package.get("depends_on", [])) <= package_ids:
            errors.append(f"unknown work-package dependency: {package.get('id')}")
    for row in rows:
        ident = row.get("id")
        if row.get("group_id") not in group_ids:
            errors.append(f"{ident}: unknown group")
        if row.get("status") not in ALLOWED:
            errors.append(f"{ident}: invalid status")
        if not row.get("kind") or not row.get("requirement") or not row.get("acceptance_criteria"):
            errors.append(f"{ident}: missing kind/requirement/acceptance")
        if ident not in mapping or ident not in progress.get("requirements", {}):
            errors.append(f"{ident}: missing implementation-map/progress")
        source_ids = {item.get("source_id") for item in row.get("source", [])}
        if not source_ids or not source_ids <= set(pins):
            errors.append(f"{ident}: invalid source reference")
        if not row.get("implementation_mapping") or not row.get("tests"):
            errors.append(f"{ident}: missing implementation mapping or tests")
        if row.get("status") == "VERIFIED" and (row.get("verification") != "PASS" or not row.get("test_evidence")):
            errors.append(f"{ident}: VERIFIED without PASS evidence")
        if row.get("status") == "BLOCKED" and not row.get("blocker"):
            errors.append(f"{ident}: BLOCKED without blocker")
        if row.get("status") == "NOT_APPLICABLE" and row.get("verification") != "NOT_APPLICABLE":
            errors.append(f"{ident}: NOT_APPLICABLE verification mismatch")
        if row.get("status") == "FAILED" and not row.get("blocker"):
            errors.append(f"{ident}: FAILED without diagnostic")
    if set(mapping) != set(ids) or set(progress.get("requirements", {})) != set(ids):
        errors.append("mapping/progress IDs differ from inventory")
    migration_ids = [row.get("id") for row in migration]
    api_ids = {row.get("id") for row in rows if row.get("kind") == "api-surface"}
    if set(migration_ids) != api_ids:
        errors.append("migration matrix is not derived from exactly the discovered API surfaces")
    graph_nodes = {node.get("id") for node in graph.get("nodes", [])}
    for edge in graph.get("edges", []):
        if edge.get("from") not in graph_nodes or edge.get("to") not in graph_nodes:
            errors.append("dependency graph contains an unknown package node")
    seen: set[str] = set()
    active: set[str] = set()
    adjacency = {node: [] for node in graph_nodes}
    for edge in graph.get("edges", []):
        adjacency.setdefault(edge["from"], []).append(edge["to"])
    def visit(node: str) -> None:
        if node in active:
            errors.append("dependency graph contains a cycle")
            return
        if node in seen:
            return
        active.add(node)
        for child in adjacency.get(node, []):
            visit(child)
        active.remove(node)
        seen.add(node)
    for node in sorted(graph_nodes):
        visit(node)
    for source_id, pin in pins.items():
        if pin.get("status") == "UNAVAILABLE":
            warnings.append(f"{source_id}: source checkout/commit unavailable; comparison remains blocked")
    for source_id, repo in (("koko-idl", REPO), ("koko-core", CORE)):
        pinned = pins.get(source_id, {}).get("commit")
        current = git_head(repo)
        if not git_exists(repo, pinned):
            errors.append(f"{source_id} source lock commit is not a Git commit")
        elif pinned != current and not git_is_ancestor(repo, pinned, current):
            errors.append(f"{source_id} source lock commit is not an ancestor of the current checkout")
        elif pinned != current:
            warnings.append(f"{source_id}: lock points to an earlier source commit; current source hashes must remain unchanged")
    current_scan = source_scan()
    recorded_scan = inventory.get("source_scan", [])
    current_keys = {(item["repository"], item["path"]): item for item in current_scan}
    recorded_keys = {(item["repository"], item["path"]): item for item in recorded_scan}
    if set(current_keys) != set(recorded_keys):
        errors.append("source scan file set changed; rerun extractor")
    for key, item in recorded_keys.items():
        current = current_keys.get(key)
        if current and current.get("sha256") != item.get("sha256"):
            errors.append(f"source scan hash changed: {key[0]}:{key[1]}")
    expected_scope = source_scope(pins, packages, rows)
    if scope_hash(expected_scope) != baseline.get("scope_hash"):
        errors.append("baseline scope hash changed; use --lock only after reviewing scope-changes.json")
    if baseline.get("entry_count") != len(rows):
        errors.append("baseline entry count changed")
    counts = {status: sum(row.get("status") == status for row in rows) for status in sorted(ALLOWED)}
    return {"inventory": len(rows), "groups": {group_id: sum(row.get("group_id") == group_id for row in rows) for group_id in sorted(group_ids)}, "status": counts, "source_pins": {key: value.get("commit") for key, value in pins.items()}, "warnings": warnings, "errors": errors, "valid": not errors}


if __name__ == "__main__":
    result = audit()
    print(json.dumps(result, indent=2, sort_keys=True))
    sys.exit(0 if result["valid"] else 1)
