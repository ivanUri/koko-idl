#!/usr/bin/env python3
"""Dependency-aware P1 inventory workflow.

Commands are intentionally separate from the P0 workflow so P1 can evolve
without mutating the 724-row release ledger.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[1]
sys.path.insert(0, str(ROOT))
import audit_p1_inventory  # noqa: E402
import extract_p1_inventory  # noqa: E402


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def write_json(path: Path, value: object) -> None:
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def run(command: list[str]) -> dict[str, object]:
    environment = os.environ.copy()
    pinned_zig = REPO.parent / ".tools" / "zig-x86_64-windows-0.17.1" / "zig.exe"
    if pinned_zig.exists():
        environment["KOKO_ZIG"] = str(pinned_zig)
        environment["PATH"] = str(pinned_zig.parent) + os.pathsep + environment.get("PATH", "")
    cache_root = Path(tempfile.gettempdir()) / "koko-idl-p1-zig-cache"
    cache_root.mkdir(parents=True, exist_ok=True)
    environment["ZIG_LOCAL_CACHE_DIR"] = str(cache_root)
    environment["ZIG_GLOBAL_CACHE_DIR"] = str(cache_root / "global")
    proc = subprocess.run(command, cwd=REPO, env=environment, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, check=False)
    output = proc.stdout
    return {"status": "PASS" if proc.returncode == 0 else "FAIL", "command": " ".join(command), "environment": f"KOKO_ZIG={pinned_zig}" if pinned_zig.exists() else "PATH-only", "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip(), "evidence": f"exit={proc.returncode}; sha256={hashlib.sha256(output.encode()).hexdigest()}; output_tail={output[-500:].strip()}", "exit_code": proc.returncode, "recorded_at": now()}


def test() -> int:
    commands = [
        ("inventory", [sys.executable, "-m", "unittest", "conformance/test_p1_inventory.py", "-v"]),
        ("conversion", [sys.executable, "conformance/test_conversion_reference.py"]),
        ("runtime", [sys.executable, "conformance/test_runtime_reference.py"]),
        ("ir", [sys.executable, "conformance/test_ir_codegen_reference.py"]),
        ("binding", [sys.executable, "conformance/test_binding_codegen.py"]),
        ("standalone", [sys.executable, "conformance/test_p1_standalone.py"]),
        ("core_parity", [sys.executable, "-m", "unittest", "conformance/p1/test_core_parity_audit.py", "-v"]),
        ("semantic", [sys.executable, "conformance/test_semantic_reference.py"]),
        ("stability", [sys.executable, "conformance/test_p1_stability.py"]),
    ]
    runs: dict[str, object] = {}
    for key, command in commands:
        result = run(command)
        runs[key] = result
        print(f"{key}: {result['status']} ({result['command']})")
        if result["status"] != "PASS":
            # Evidence is useful for diagnosing a failed gate, but extraction
            # must not rewrite protected inventories before the read-only core
            # parity audit has had its chance to inspect the checkout.
            write_json(ROOT / "test-evidence.json", {"schema_version": 1, "runs": runs})
            return int(result["exit_code"])
    # core_parity runs before any generated P1 evidence/inventory files are
    # refreshed. Its audit treats protected-file mutations as a failure, so
    # ordering is part of the workflow contract even when later gates fail.
    write_json(ROOT / "test-evidence.json", {"schema_version": 1, "runs": runs})
    extract_p1_inventory.extract()
    return 0


def status() -> int:
    result = audit_p1_inventory.audit()
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0 if result["valid"] else 1


def report() -> int:
    result = audit_p1_inventory.audit()
    inventory = json.loads((ROOT / "inventory.json").read_text(encoding="utf-8"))
    groups: dict[str, object] = {}
    for group in inventory["groups"]:
        rows = [row for row in inventory["entries"] if row["group"] == group]
        groups[group] = {
            "total": len(rows),
            "status": {status: sum(row["status"] == status for row in rows) for status in sorted({row["status"] for row in rows})},
            "verified": [row["id"] for row in rows if row["status"] == "VERIFIED"],
            "remaining": [row["id"] for row in rows if row["status"] not in {"VERIFIED", "NOT_APPLICABLE"}],
        }
    report_data = {"schema_version": 1, "generated_at": now(), "audited_commit": inventory.get("audited_commit"), "inventory": len(inventory["entries"]), "status": result["status"], "groups": groups, "source_pins": result["source_pins"], "errors": result["errors"]}
    write_json(ROOT / "report.json", report_data)
    print(json.dumps(report_data, indent=2, sort_keys=True))
    return 0 if result["valid"] else 1


def next_package() -> int:
    data = json.loads((ROOT / "work-packages.json").read_text(encoding="utf-8"))
    progress = json.loads((ROOT / "progress.json").read_text(encoding="utf-8"))["packages"]
    done = {key for key, row in progress.items() if row["status"] == "DONE"}
    ready = [row for row in data["packages"] if row["id"] not in done and set(row["depends_on"]) <= done]
    print(json.dumps(ready[0] if ready else None, indent=2))
    return 0


def checkpoint(package: str, note: str) -> int:
    path = ROOT / "checkpoints.json"
    data = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {"schema_version": 1, "checkpoints": []}
    data["checkpoints"].append({"package": package, "note": note, "commit": subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO, text=True).strip(), "recorded_at": now()})
    write_json(path, data)
    print(json.dumps(data["checkpoints"][-1], indent=2))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["extract", "validate", "status", "next", "checkpoint", "test", "report"])
    parser.add_argument("--package")
    parser.add_argument("--note")
    args = parser.parse_args()
    if args.action == "extract":
        print(json.dumps(extract_p1_inventory.extract(), indent=2, sort_keys=True))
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
    result = audit_p1_inventory.audit()
    print("P1 inventory valid" if result["valid"] else json.dumps(result, indent=2))
    return 0 if result["valid"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
