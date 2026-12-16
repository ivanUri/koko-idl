"""Record partial-interface PutForwards and canonical array-index evidence."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "0e88a1a"
COMMAND = "zig test src/runtime.zig; zig test src/semantic.zig"
RUNTIME_TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d"
    "#L14205-L14221 canonical legacy array-index names preserve boundaries"
)
SEMANTIC_TEST = "src/semantic.zig#semantic.test.validate operation defaults and PutForwards target surfaces"

NEW_REQUIREMENTS = ("whatwg.algorithm_blocks.algorithm-line-14205",)
REFRESH_REQUIREMENTS = (
    "attribute.PutForwards",
    "whatwg.extended_attributes.PutForwards",
    "gecko.parser.test_putForwards.py",
)

IMPLEMENTATIONS = {
    "whatwg.algorithm_blocks.algorithm-line-14205": ["src/runtime.zig:isLegacyArrayIndex"],
    "attribute.PutForwards": [
        "src/semantic.zig:interfaceAttribute",
        "src/semantic.zig:forwardedAttributeChainValid",
    ],
    "whatwg.extended_attributes.PutForwards": [
        "src/semantic.zig:interfaceAttribute",
        "src/semantic.zig:forwardedAttributeChainValid",
    ],
    "gecko.parser.test_putForwards.py": [
        "src/semantic.zig:interfaceAttribute",
        "src/semantic.zig:forwardedAttributeChainValid",
    ],
}


def save(path: Path, value: object) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(value, handle, indent=2)
        handle.write("\n")
        temporary = Path(handle.name)
    os.replace(temporary, path)


def record(requirement: str, test: str, evidence: str, entries: dict[str, dict], progress: dict, mapping: dict, allow_existing: bool) -> None:
    if requirement not in entries or requirement not in mapping["requirements"]:
        raise RuntimeError(f"missing conformance row: {requirement}")
    row = progress["requirements"][requirement]
    if row.get("status") == "PASS" and not allow_existing:
        raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
    entries[requirement]["verification"] = "PASS"
    entries[requirement]["tests"] = [{"id": test, "result": "PASS", "evidence": evidence}]
    requirement_mapping = mapping["requirements"][requirement]
    requirement_mapping["implementation"] = IMPLEMENTATIONS[requirement]
    if test not in requirement_mapping["tests"]:
        requirement_mapping["tests"].append(test)
    row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)


def main() -> None:
    inventory_path = ROOT / "inventory.json"
    progress_path = ROOT / "progress.json"
    mapping_path = ROOT / "implementation-map.json"
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    progress = json.loads(progress_path.read_text(encoding="utf-8"))
    mapping = json.loads(mapping_path.read_text(encoding="utf-8"))
    entries = {entry["id"]: entry for entry in inventory["entries"]}

    runtime_evidence = f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {RUNTIME_TEST}. The helper accepts only canonical non-negative decimal array-index names below 2^32-1 and rejects symbols, -0, non-canonical spellings, and the length sentinel."
    semantic_evidence = f"Direct targeted Zig 0.17.1 semantic test passed at source commit {COMMIT}: {SEMANTIC_TEST}. Attribute lookup now scans all same-name interface fragments, so PutForwards resolves attributes declared in partial interfaces without source-order dependence."
    record(NEW_REQUIREMENTS[0], RUNTIME_TEST, runtime_evidence, entries, progress, mapping, False)
    for requirement in REFRESH_REQUIREMENTS:
        record(requirement, SEMANTIC_TEST, semantic_evidence, entries, progress, mapping, True)

    inventory["audited_commit"] = COMMIT
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    progress["packages"]["semantic"]["checkpoint"] = COMMIT
    progress["packages"]["semantic"]["scope_review"] += " Partial-interface attribute lookup for PutForwards is now directly tested across fragments."
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("recorded one new runtime row and refreshed three PutForwards rows at 0e88a1a")


if __name__ == "__main__":
    main()
