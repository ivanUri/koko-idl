"""Record direct callback-constructor boundary evidence."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "e23396c"
COMMAND = "zig test src/runtime.zig"
REQUIREMENT = "whatwg.algorithm_blocks.algorithm-line-14809"
TEST = "src/runtime.zig#runtime WHATWG #L14809 callback constructor validates constructor and result boundaries"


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
        "The boundary rejects primitive constructors, rejects a host-reported non-constructor, "
        "accepts an object result from a valid constructor, and rejects malformed primitive results."
    )
    entries[REQUIREMENT]["verification"] = "PASS"
    entries[REQUIREMENT]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
    requirement_mapping = mapping["requirements"][REQUIREMENT]
    requirement_mapping["implementation"] = ["src/runtime.zig:construct", "src/runtime.zig:constructInEnvironment"]
    if TEST not in requirement_mapping["tests"]:
        requirement_mapping["tests"].append(TEST)
    progress["requirements"][REQUIREMENT].update(
        status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
    )
    inventory["audited_commit"] = COMMIT
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    progress["packages"]["runtime"]["scope_review"] += (
        " Callback constructor boundaries now validate object/constructor status and "
        "reject malformed primitive construction results."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("recorded callback constructor evidence at e23396c")


if __name__ == "__main__":
    main()
