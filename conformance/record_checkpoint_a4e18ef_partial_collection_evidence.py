"""Refresh semantic collection evidence after partial-interface aggregation."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "a4e18ef"
COMMAND = "zig test src/semantic.zig"
TEST = "src/semantic.zig#validate generated collection member surfaces"
REQUIREMENTS = (
    "whatwg.sections.idl-maplike",
    "whatwg.sections.idl-setlike",
    "whatwg.sections.js-maplike",
    "gecko.parser.test_interface_maplikesetlikeiterable.py",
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
    evidence = (
        f"Direct targeted Zig 0.17.1 semantic test passed at source commit {COMMIT}: {TEST}. "
        "Collection declarations, inherited collection surfaces, generated-name conflicts, and "
        "mutator signatures are aggregated across all same-name partial-interface fragments; "
        "valid and invalid partial mutator cases are checked explicitly."
    )
    implementations = {
        "whatwg.sections.idl-maplike": ["src/semantic.zig:collectionDeclarations", "src/semantic.zig:collectionInfo", "src/semantic.zig:validateCollectionOperations"],
        "whatwg.sections.idl-setlike": ["src/semantic.zig:collectionDeclarations", "src/semantic.zig:collectionInfo", "src/semantic.zig:validateCollectionOperations"],
        "whatwg.sections.js-maplike": ["src/semantic.zig:validateCollectionMemberNames"],
        "gecko.parser.test_interface_maplikesetlikeiterable.py": ["src/semantic.zig:collectionDeclarations", "src/semantic.zig:validateCollectionMemberNames"],
    }
    for requirement in REQUIREMENTS:
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        requirement_mapping = mapping["requirements"][requirement]
        requirement_mapping["implementation"] = implementations[requirement]
        if TEST not in requirement_mapping["tests"]:
            requirement_mapping["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    progress["packages"]["semantic"]["checkpoint"] = COMMIT
    progress["packages"]["semantic"]["scope_review"] += (
        " Collection declarations and generated member/operation checks now aggregate "
        "same-name partial-interface fragments and source-order-independent inheritance."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("refreshed partial collection evidence at a4e18ef")


if __name__ == "__main__":
    main()
