#!/usr/bin/env python3
"""Report inventory status without treating source presence as test success."""
import json
from pathlib import Path
from collections import Counter, defaultdict
root = Path(__file__).resolve().parent
data = json.loads((root / "inventory.json").read_text())
entries = data["entries"]
ids = [e["id"] for e in entries]
assert len(ids) == len(set(ids)), "duplicate inventory IDs"
groups = defaultdict(list)
for e in entries:
    assert e["verification"] in ("UNTESTED", "PASS", "FAIL", "BLOCKED")
    if e["verification"] == "PASS":
        assert e["tests"] and all(t.get("result") == "PASS" and t.get("evidence") for t in e["tests"]), e["id"]
    groups[e["group"]].append(e)
report = {"scope": data["scope"], "total_inventory_units": len(entries), "groups": {}}
for name, rows in sorted(groups.items()):
    report["groups"][name] = {"total": len(rows), "implementation": dict(Counter(e["implementation_status"] for e in rows)), "verification": dict(Counter(e["verification"] for e in rows)), "remaining": [e["id"] for e in rows if e["verification"] != "PASS"]}
print(json.dumps(report, indent=2))
