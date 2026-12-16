"""Record direct evidence for the completed semantic algorithm batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "2110322"
COMMAND = r'F:\koko-project\.tools\zig-x86_64-windows-0.17.1\zig.exe test src/semantic.zig --test-filter "whatwg semantic token and algorithm matrix"'
TEST = "src/semantic.zig#whatwg semantic token and algorithm matrix"
REQUIREMENTS = {
    "whatwg.algorithm_blocks.algorithm-line-6382": [
        "src/semantic.zig:flattenedUnionMemberCount",
        "src/semantic.zig:flattenedUnionMemberAt",
        "src/semantic.zig:validateTypeImpl",
    ],
    "whatwg.algorithm_blocks.algorithm-line-6411": [
        "src/semantic.zig:nullableUnionMemberCountResolved",
        "src/semantic.zig:validateTypeImpl",
    ],
    "whatwg.algorithm_blocks.algorithm-line-6501": [
        "src/semantic.zig:validateTypeExtendedAttributesWithExtra",
        "src/semantic.zig:validateType",
    ],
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
    evidence = (
        f"Pinned WHATWG WebIDL commit 99ebca57cfef5f0e751c4171e46bff011b52278d; "
        f"targeted Zig 0.17.1 test passed at source commit {COMMIT}: {TEST}. "
        "The test directly exercises flattened nested-union members, the one-nullable-member "
        "constraint, and type extended-attribute association. It does not claim JavaScript "
        "conversion or runtime method-step behavior."
    )
    for requirement, implementation in REQUIREMENTS.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        if progress["requirements"][requirement]["status"] == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement].update(
            implementation_status="IMPLEMENTED",
            verification="PASS",
            review="NORMATIVE_REQUIREMENT",
            tests=[{"id": TEST, "result": "PASS", "evidence": evidence}],
        )
        mapping["requirements"][requirement]["implementation"] = implementation
        mapping["requirements"][requirement]["review"] = "NORMATIVE_REQUIREMENT"
        if TEST not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    semantic = progress["packages"]["semantic"]
    semantic["checkpoint"] = COMMIT
    semantic["scope_review"] += (
        " Semantic algorithm batch: flattened nested-union members and nullable-member counts "
        "now follow the pinned WHATWG rules; included interface mixins contribute to toJSON "
        "classification; string and ByteString token boundaries are validated. Direct batch "
        "evidence covers union flattening/counting and annotated-type association."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(REQUIREMENTS)} semantic algorithm requirements at {COMMIT}")


if __name__ == "__main__":
    main()
