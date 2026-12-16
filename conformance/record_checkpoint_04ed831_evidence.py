"""Record direct Promise-example and conditional-binding evidence from 04ed831."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "04ed831"
COMMAND = "zig test src/runtime.zig; zig test src/semantic.zig"
EVIDENCE = {
    "whatwg.js_type_mapping_sections.js-promise-examples": (
        "src/runtime.zig#runtime whatwg.js_type_mapping_sections.js-promise-examples "
        "creates and settles capabilities exactly once"
    ),
    "whatwg.algorithm_blocks.algorithm-line-8920": (
        "src/semantic.zig#whatwg.js-promise-examples and CrossOriginIsolated/Default "
        "examples preserve binding constraints"
    ),
    "whatwg.algorithm_blocks.algorithm-line-8927": (
        "src/semantic.zig#whatwg.js-promise-examples and CrossOriginIsolated/Default "
        "examples preserve binding constraints"
    ),
    "whatwg.algorithm_blocks.algorithm-line-8960": (
        "src/semantic.zig#whatwg.js-promise-examples and CrossOriginIsolated/Default "
        "examples preserve binding constraints"
    ),
    "whatwg.algorithm_blocks.algorithm-line-8996": (
        "src/semantic.zig#whatwg.js-promise-examples and CrossOriginIsolated/Default "
        "examples preserve binding constraints"
    ),
}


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

    for requirement, test_id in EVIDENCE.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = (
            f"Direct targeted Zig 0.17.1 tests passed at source commit {COMMIT}: {test_id}."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test_id, "result": "PASS", "evidence": evidence}]
        if test_id not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(test_id)
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} direct requirements at {COMMIT}")


if __name__ == "__main__":
    main()
