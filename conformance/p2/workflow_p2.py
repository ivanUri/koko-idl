#!/usr/bin/env python3
"""Dependency-aware P2 inventory workflow.

This workflow records only P2 files and does not build, commit or push either
repository.  It is intentionally suitable for a bounded inventory batch.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[1]
sys.path.insert(0, str(ROOT))
import audit_p2_inventory  # noqa: E402
import extract_p2_inventory  # noqa: E402


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def run(command: list[str]) -> dict[str, object]:
    proc = subprocess.run(command, cwd=REPO, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    output = proc.stdout
    return {"status": "PASS" if proc.returncode == 0 else "FAIL", "command": " ".join(command), "environment": f"python={sys.executable}", "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip(), "evidence": f"exit={proc.returncode}; sha256={hashlib.sha256(output.encode()).hexdigest()}; output_tail={output[-1000:].strip()}", "exit_code": proc.returncode, "recorded_at": now()}


def json_snapshot() -> str:
    digest = hashlib.sha256()
    for path in sorted(ROOT.glob("*.json")):
        if path.name == "test-evidence.json":
            continue
        digest.update(path.name.encode())
        digest.update(path.read_bytes())
    return digest.hexdigest()


def test() -> int:
    commands = [
        ("generated_binding_metadata", [sys.executable, "conformance/p2/test_generated_binding_metadata.py"]),
        ("extract", [sys.executable, "conformance/p2/extract_p2_inventory.py"]),
        ("audit", [sys.executable, "conformance/p2/audit_p2_inventory.py"]),
    ]
    existing = json.loads((ROOT / "test-evidence.json").read_text(encoding="utf-8")) if (ROOT / "test-evidence.json").exists() else {}
    runs: dict[str, object] = dict(existing.get("runs", {}))
    first_snapshot = None
    for key, command in commands:
        result = run(command)
        runs[key] = result
        write_json(ROOT / "test-evidence.json", {"schema_version": 1, "runs": runs})
        print(f"{key}: {result['status']} ({result['command']})")
        if result["status"] != "PASS":
            write_json(ROOT / "test-evidence.json", {"schema_version": 1, "runs": runs})
            extract_p2_inventory.extract()
            return int(result["exit_code"])
        if key == "extract":
            first_snapshot = json_snapshot()
    extract_p2_inventory.extract()
    second_snapshot = json_snapshot()
    deterministic = {"status": "PASS" if first_snapshot == second_snapshot else "FAIL", "command": "extract twice and compare conformance/p2 JSON snapshot", "environment": f"python={sys.executable}", "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip(), "evidence": f"first={first_snapshot}; second={second_snapshot}", "exit_code": 0 if first_snapshot == second_snapshot else 1, "recorded_at": now()}
    runs["determinism"] = deterministic
    write_json(ROOT / "test-evidence.json", {"schema_version": 1, "runs": runs})
    extract_p2_inventory.extract()
    final = audit_p2_inventory.audit()
    print("determinism: " + deterministic["status"])
    print("audit: " + ("PASS" if final["valid"] else "FAIL"))
    return 0 if deterministic["status"] == "PASS" and final["valid"] else 1


def status() -> int:
    result = audit_p2_inventory.audit()
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0 if result["valid"] else 1


def report() -> int:
    result = audit_p2_inventory.audit()
    inventory = json.loads((ROOT / "inventory.json").read_text(encoding="utf-8"))
    groups: dict[str, object] = {}
    for group_id, group_name in inventory["groups"].items():
        rows = [row for row in inventory["entries"] if row["group_id"] == group_id]
        groups[group_id] = {"name": group_name, "total": len(rows), "status": {status: sum(row["status"] == status for row in rows) for status in sorted({row["status"] for row in rows})}, "verified": [row["id"] for row in rows if row["status"] == "VERIFIED"], "remaining": [row["id"] for row in rows if row["status"] not in {"VERIFIED", "NOT_APPLICABLE"}]}
    pins = json.loads((ROOT / "sources.lock.json").read_text(encoding="utf-8"))["sources"]
    report_data = {"schema_version": 1, "generated_at": inventory["generated_at"], "audited_commit": inventory.get("audited_commit"), "audited_core_commit": inventory.get("audited_core_commit"), "inventory": len(inventory["entries"]), "status": result["status"], "groups": groups, "source_pins": {key: value.get("commit") for key, value in pins.items()}, "warnings": result["warnings"], "errors": result["errors"], "valid": result["valid"]}
    write_json(ROOT / "report.json", report_data)
    print(json.dumps(report_data, indent=2, sort_keys=True))
    return 0 if result["valid"] else 1


def next_package() -> int:
    packages = json.loads((ROOT / "work-packages.json").read_text(encoding="utf-8"))["packages"]
    progress = json.loads((ROOT / "progress.json").read_text(encoding="utf-8"))["packages"]
    done = {key for key, row in progress.items() if row["status"] == "DONE"}
    ready = [row for row in packages if row["id"] not in done and set(row["depends_on"]) <= done]
    print(json.dumps(ready, indent=2))
    return 0


def checkpoint(package: str, note: str) -> int:
    path = ROOT / "checkpoints.json"
    data = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {"schema_version": 1, "checkpoints": []}
    data["checkpoints"].append({"package": package, "note": note, "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip(), "core_commit": extract_p2_inventory.git_head(extract_p2_inventory.CORE), "recorded_at": now()})
    write_json(path, data)
    print(json.dumps(data["checkpoints"][-1], indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["extract", "validate", "status", "next", "checkpoint", "test", "report"])
    parser.add_argument("--package")
    parser.add_argument("--note")
    parser.add_argument("--lock", action="store_true")
    args = parser.parse_args()
    if args.action == "extract":
        print(json.dumps(extract_p2_inventory.extract(lock=args.lock), indent=2, sort_keys=True))
        return 0
    if args.action == "test":
        return test()
    if args.action == "status":
        return status()
    if args.action == "report":
        return report()
    if args.action == "next":
        return next_package()
    if args.action == "checkpoint":
        if not args.package or not args.note:
            parser.error("checkpoint requires --package and --note")
        return checkpoint(args.package, args.note)
    result = audit_p2_inventory.audit()
    print("P2 inventory valid" if result["valid"] else json.dumps(result, indent=2, sort_keys=True))
    return 0 if result["valid"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
