#!/usr/bin/env python3
"""Dependency-aware, resumable work queue. No implicit verification."""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import os

ROOT = Path(__file__).resolve().parent
def load(name):
    return json.loads((ROOT / name).read_text(encoding="utf-8"))
def save(name, data):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=ROOT, delete=False) as f:
        json.dump(data, f, indent=2)
        f.write("\n")
    os.replace(f.name, ROOT / name)
def require(condition, message):
    if not condition:
        raise ValueError(message)
def state():
    packages = load("work-packages.json")["packages"]
    progress = load("progress.json")
    mapping = load("implementation-map.json")["requirements"]
    ids = [p["id"] for p in packages]
    require(len(ids) == len(set(ids)), "duplicate package")
    seen = set()
    for p in packages:
        require(set(p["depends_on"]) <= seen, "dependencies must precede package: " + p["id"])
        seen.add(p["id"])
    require(set(progress["packages"]) <= seen, "unknown package progress")
    for key, row in mapping.items():
        require(row["package"] in seen and row.get("source"), "invalid mapping: " + key)
    require(set(progress["requirements"]) <= set(mapping), "unknown requirement progress")
    for key, row in progress["requirements"].items():
        require(row["status"] in ("PASS", "FAIL", "BLOCKED", "UNTESTED"), "invalid status")
        if row["status"] == "PASS":
            require(all(row.get(k) for k in ("command", "commit", "evidence")), "missing evidence: " + key)
    done = set()
    for p in packages:
        pid = p["id"]
        row = progress["packages"].get(pid, {})
        if row.get("status") == "DONE":
            require(set(p["depends_on"]) <= done, "unfinished dependency: " + pid)
            reqs = [k for k,v in mapping.items() if v["package"] == pid]
            require(reqs and row.get("scope_review") and row.get("checkpoint"), "unreviewed scope: " + pid)
            require(all(progress["requirements"].get(k, {}).get("status") == "PASS" for k in reqs), "unverified requirements: " + pid)
            done.add(pid)
    return packages, progress, mapping, done
def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("action", choices=["validate","status","next","checkpoint","test"])
    parser.add_argument("--package")
    parser.add_argument("--note")
    args = parser.parse_args()
    packages, progress, mapping, done = state()
    ready = [p for p in packages if p["id"] not in done and set(p["depends_on"]) <= done]
    if args.action == "validate":
        print("Work queue valid")
    elif args.action == "next":
        print(json.dumps(ready[0] if ready else None, indent=2))
    elif args.action == "status":
        print(json.dumps([{"id":p["id"],"status":"DONE" if p["id"] in done else "READY" if p in ready else "WAITING","checkpoint":progress["packages"].get(p["id"],{}),"mapped":sum(v["package"]==p["id"] for v in mapping.values()),"remaining":[k for k,v in mapping.items() if v["package"]==p["id"] and progress["requirements"].get(k,{}).get("status")!="PASS"]} for p in packages],indent=2))
    elif args.action == "checkpoint":
        require(args.package in [p["id"] for p in ready] and args.note, "ready package and note required")
        row = progress["packages"].setdefault(args.package,{})
        row.update(status="IN_PROGRESS", checkpoint=args.note)
        save("progress.json",progress)
    elif args.action == "test":
        for cmd in (["zig","build","fmt"],["zig","build"],["zig","build","test"]):
            result = subprocess.run(cmd,cwd=ROOT.parent)
            if result.returncode:
                return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "test_parser_reference.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "test_grammar_alternatives.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "test_semantic_reference.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "test_conversion_reference.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "test_runtime_reference.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "test_ir_codegen_reference.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
        result = subprocess.run([sys.executable, str(ROOT / "release_gate.py")], cwd=ROOT.parent)
        if result.returncode:
            return result.returncode
    return 0
if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, KeyError, OSError) as e:
        print(str(e), file=sys.stderr)
        sys.exit(1)
