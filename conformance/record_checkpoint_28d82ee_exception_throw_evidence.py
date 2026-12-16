"""Record the host-preserving throw-exception runtime evidence."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "28d82ee"
COMMAND = "zig test src/runtime.zig"
REQUIREMENT = "whatwg.algorithm_blocks.algorithm-line-14963"
TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d"
    "#L14903-L14963 realm-qualified exception creation preserves simple, DOM, and"
    " derived constructor policy"
)


def save(path: Path, value: object) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(value, handle, indent=2)
        handle.write("\n")
        temporary = Path(handle.name)
    os.replace(temporary, path)


def main() -> None:
    inventory_path = ROOT / "inventory.json"
    progress_path = ROOT / "progress.json"
    mapping_path = ROOT / "implementation-map.json"
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    progress = json.loads(progress_path.read_text(encoding="utf-8"))
    mapping = json.loads(mapping_path.read_text(encoding="utf-8"))
    entries = {entry["id"]: entry for entry in inventory["entries"]}
    if REQUIREMENT not in entries or REQUIREMENT not in mapping["requirements"]:
        raise RuntimeError(f"missing conformance row: {REQUIREMENT}")
    if progress["requirements"][REQUIREMENT].get("status") == "PASS":
        raise RuntimeError(f"refusing to overwrite existing PASS: {REQUIREMENT}")
    evidence = (
        f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {TEST}. "
        "throwException validates the exception object and delegates the abrupt completion "
        "to the host without replacing its identity."
    )
    entries[REQUIREMENT]["verification"] = "PASS"
    entries[REQUIREMENT]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
    mapping["requirements"][REQUIREMENT]["implementation"] = [
        "src/runtime.zig:throwException",
        "src/runtime.zig:Adapter.throwException",
    ]
    if TEST not in mapping["requirements"][REQUIREMENT]["tests"]:
        mapping["requirements"][REQUIREMENT]["tests"].append(TEST)
    progress["requirements"][REQUIREMENT].update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded throw-exception runtime requirement at {COMMIT}")


if __name__ == "__main__":
    main()
