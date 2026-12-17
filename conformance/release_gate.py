#!/usr/bin/env python3
"""Audit the release ledger without turning implementation presence into PASS.

The conformance workflow intentionally allows UNTESTED and BLOCKED rows while
the project is in progress.  This gate is the stricter release audit: it checks
the complete 724-row denominator, pinned sources, one-to-one progress mapping,
evidence shape, and repository commits.  ``--strict`` additionally requires a
zero UNTESTED/BLOCKED/FAIL count.
"""

from __future__ import annotations

import argparse
import json
from collections import Counter
from pathlib import Path
import subprocess
import sys
from typing import Any


ROOT = Path(__file__).resolve().parent
EXPECTED_REQUIREMENTS = 724
ALLOWED_STATUSES = {"PASS", "FAIL", "BLOCKED", "UNTESTED"}


def read_json(name: str) -> dict[str, Any]:
    return json.loads((ROOT / name).read_text(encoding="utf-8"))


def git_commit_exists(commit: str) -> bool:
    if not commit or any(ch.isspace() for ch in commit):
        return False
    result = subprocess.run(
        ["git", "cat-file", "-e", f"{commit}^{{commit}}"],
        cwd=ROOT.parent,
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return result.returncode == 0


def audit() -> dict[str, Any]:
    inventory = read_json("inventory.json")
    spec = read_json("spec-inventory.json")
    mapping = read_json("implementation-map.json")["requirements"]
    progress = read_json("progress.json")["requirements"]

    errors: list[str] = []
    sources = inventory.get("sources", {})
    spec_source = spec.get("source", {})
    if sources.get("whatwg", {}).get("commit") != spec_source.get("commit"):
        errors.append("WHATWG source pin differs between inventory and spec inventory")
    if not sources.get("gecko", {}).get("commit"):
        errors.append("Gecko source pin is missing")

    if len(progress) != EXPECTED_REQUIREMENTS:
        errors.append(
            f"progress denominator is {len(progress)}, expected {EXPECTED_REQUIREMENTS}"
        )
    if set(mapping) != set(progress):
        missing = sorted(set(mapping) - set(progress))
        extra = sorted(set(progress) - set(mapping))
        if missing:
            errors.append(f"mapped requirements missing progress rows: {missing}")
        if extra:
            errors.append(f"progress rows missing implementation mapping: {extra}")

    structural_counts = spec.get("counts", {})
    structural_entries = inventory.get("structural_entries", [])
    if sum(structural_counts.values()) != len(structural_entries):
        errors.append("structural inventory count does not match structural entries")
    ids = [entry.get("id") for entry in structural_entries]
    if len(ids) != len(set(ids)):
        errors.append("structural inventory contains duplicate IDs")

    statuses = Counter()
    invalid_evidence: list[str] = []
    missing_commits: list[str] = []
    commit_cache: dict[str, bool] = {}
    for requirement_id, row in progress.items():
        status = row.get("status")
        statuses[status] += 1
        if status not in ALLOWED_STATUSES:
            errors.append(f"{requirement_id}: invalid status {status!r}")
            continue
        mapped = mapping.get(requirement_id)
        if not mapped or not mapped.get("package") or not mapped.get("source"):
            errors.append(f"{requirement_id}: incomplete implementation mapping")
        if status == "PASS":
            if not all(row.get(field) for field in ("command", "commit", "evidence")):
                invalid_evidence.append(requirement_id)
            else:
                commit = str(row["commit"])
                commit_cache.setdefault(commit, git_commit_exists(commit))
                if not commit_cache[commit]:
                    missing_commits.append(requirement_id)

    if invalid_evidence:
        errors.append(f"PASS rows missing command/commit/evidence: {invalid_evidence}")
    if missing_commits:
        errors.append(f"PASS rows reference unavailable commits: {missing_commits}")

    return {
        "requirements": len(progress),
        "inventory_entries": len(inventory.get("entries", [])),
        "structural_entries": len(structural_entries),
        "statuses": dict(sorted(statuses.items())),
        "source_pins": {
            "whatwg": sources.get("whatwg", {}).get("commit"),
            "gecko": sources.get("gecko", {}).get("commit"),
        },
        "errors": errors,
        "strict_ready": not errors
        and statuses.get("PASS", 0) == EXPECTED_REQUIREMENTS,
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--strict",
        action="store_true",
        help="fail unless all 724 requirements are PASS",
    )
    args = parser.parse_args()
    result = audit()
    print(json.dumps(result, indent=2, sort_keys=True))
    if result["errors"]:
        return 1
    if args.strict and not result["strict_ready"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
