#!/usr/bin/env python3
"""Integrity and evidence audit for the normalized P1 inventory."""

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
P0 = REPO / "conformance"
ALLOWED = {"MISSING", "STUB", "PARTIAL", "IMPLEMENTED", "FAILED", "VERIFIED", "BLOCKED", "NOT_APPLICABLE"}
ID_RE = re.compile(r"^P1-[A-Z0-9-]+-[0-9]{3}$")


def read(name: str) -> Any:
    return json.loads((ROOT / name).read_text(encoding="utf-8"))


def sha256(path: Path) -> str:
    # Line endings differ between Windows and Linux checkouts of the same commit.
    return hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def git_exists(commit: str | None) -> bool:
    if not commit or not re.fullmatch(r"[0-9a-f]{40}", commit):
        return False
    return subprocess.run(["git", "-C", str(REPO), "cat-file", "-e", f"{commit}^{{commit}}"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, check=False).returncode == 0


def scope_hash(inventory: dict[str, Any], packages: list[dict[str, Any]], sources: dict[str, Any]) -> str:
    keys = ("id", "group", "requirement", "owner", "source", "dependencies", "acceptance_criteria", "implementation_mapping", "tests", "evidence_key", "implementation_status", "blocker")
    scope = {"sources": sources, "packages": packages, "requirements": [{k: row[k] for k in keys} for row in inventory["entries"]]}
    return hashlib.sha256(json.dumps(scope, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def audit() -> dict[str, Any]:
    inventory = read("inventory.json")
    mapping = read("implementation-map.json")["requirements"]
    progress = read("progress.json")
    packages = read("work-packages.json")["packages"]
    sources = read("sources.json")
    lock = read("baseline.lock.json")
    rows = inventory["entries"]
    errors: list[str] = []
    ids = [row.get("id") for row in rows]
    if len(ids) != len(set(ids)):
        errors.append("duplicate P1 IDs")
    if any(not isinstance(ident, str) or not ID_RE.fullmatch(ident) for ident in ids):
        errors.append("invalid stable P1 ID")
    if set(inventory.get("groups", [])) != {row.get("group") for row in rows}:
        errors.append("group catalog does not match entries")
    package_ids = {package["id"] for package in packages}
    package_groups = {package["group"]: package["id"] for package in packages}
    if len(package_ids) != len(packages) or len(package_groups) != len(packages):
        errors.append("duplicate package IDs or groups")
    for package in packages:
        if not set(package["depends_on"]) <= package_ids:
            errors.append(f"unknown package dependency: {package['id']}")
    for row in rows:
        if row.get("group") not in package_groups:
            errors.append(f"unassigned group: {row.get('id')}")
        if row.get("status") not in ALLOWED:
            errors.append(f"{row.get('id')}: invalid status")
        if not row.get("requirement") or not row.get("acceptance_criteria"):
            errors.append(f"{row.get('id')}: missing requirement/acceptance")
        if row.get("id") not in mapping or row.get("id") not in progress.get("requirements", {}):
            errors.append(f"{row.get('id')}: missing mapping/progress")
        source_ids = {item.get("source_id") for item in row.get("source", [])}
        if not source_ids or not source_ids <= set(sources):
            errors.append(f"{row.get('id')}: invalid source reference")
        if row.get("status") == "VERIFIED":
            if row.get("verification") != "PASS" or not row.get("test_evidence"):
                errors.append(f"{row.get('id')}: VERIFIED without test evidence")
            for evidence in row.get("test_evidence", []):
                if evidence.get("status") != "PASS" or not evidence.get("command") or not evidence.get("commit") or not evidence.get("evidence"):
                    errors.append(f"{row.get('id')}: incomplete evidence")
                elif not git_exists(evidence.get("commit")):
                    errors.append(f"{row.get('id')}: evidence commit unavailable")
        if row.get("status") == "BLOCKED" and not row.get("blocker"):
            errors.append(f"{row.get('id')}: BLOCKED without blocker")
        if row.get("status") == "NOT_APPLICABLE" and row.get("verification") != "NOT_APPLICABLE":
            errors.append(f"{row.get('id')}: NOT_APPLICABLE verification mismatch")
    if set(mapping) != set(ids) or set(progress.get("requirements", {})) != set(ids):
        errors.append("mapping/progress IDs differ from inventory")
    if scope_hash(inventory, packages, sources) != lock.get("scope_hash"):
        errors.append("baseline scope hash changed; record a scope change before updating the lock")
    for name, expected in lock.get("p0_baseline_sha256", {}).items():
        actual = sha256(P0 / name)
        if actual != expected:
            errors.append(f"P0 baseline changed: {name}")
    counts: dict[str, int] = {status: sum(row.get("status") == status for row in rows) for status in sorted(ALLOWED)}
    return {"inventory": len(rows), "groups": {group: sum(row.get("group") == group for row in rows) for group in sorted({row.get('group') for row in rows})}, "status": counts, "source_pins": {key: value.get("commit") for key, value in sources.items()}, "errors": errors, "valid": not errors}


if __name__ == "__main__":
    result = audit()
    print(json.dumps(result, indent=2, sort_keys=True))
    sys.exit(0 if result["valid"] else 1)
