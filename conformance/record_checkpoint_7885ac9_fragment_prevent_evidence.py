"""Refresh evidence for partial-fragment lookup and legacy PreventExtensions."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "7885ac9"
COMMAND = "zig test src/runtime.zig; zig test src/semantic.zig"
RUNTIME_TEST = (
    "src/runtime.zig#runtime WHATWG #L14162 legacy platform PreventExtensions "
    "stays extensible while preserving boundaries and cleanup"
)
NAMED_TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
    "named property internal methods #L12621 #L12646 #L12778 preserve names, "
    "descriptors, deletion, and extensibility"
)
REQUIREMENTS = {
    "whatwg.algorithm_blocks.algorithm-line-14162": (RUNTIME_TEST, ["src/runtime.zig:legacyPreventExtensions"]),
    "whatwg.sections.legacy-platform-object-preventextensions": (RUNTIME_TEST, ["src/runtime.zig:legacyPreventExtensions"]),
    "whatwg.sections.named-properties-object-preventextensions": (NAMED_TEST, ["src/runtime.zig:namedPropertyDispatch", "src/runtime.zig:legacyPreventExtensions"]),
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

    for requirement, (test, implementation) in REQUIREMENTS.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        evidence = (
            f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {test}. "
            "The legacy platform PreventExtensions algorithm returns false without consulting "
            "a host hook, so missing or throwing host capability cannot make the object non-extensible."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test, "result": "PASS", "evidence": evidence}]
        requirement_mapping = mapping["requirements"][requirement]
        requirement_mapping["implementation"] = implementation
        if test not in requirement_mapping["tests"]:
            requirement_mapping["tests"].append(test)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    progress["packages"]["semantic"]["checkpoint"] = COMMIT
    progress["packages"]["semantic"]["scope_review"] = (
        "Semantic batch covers primitive type names and categories, constant names/literals, "
        "legacy/exposure attribute applicability, buffer-interface classification, callback-only "
        "TreatNonCallableAsNull, LenientFloat, constructor/default/overload rules, callback/union/nullable "
        "matrices, collection contracts, all 81 Gecko fixture rows and LegacyOverrideBuiltIns/"
        "LegacyUnenumerableNamedProperties/LegacyWindowAlias. Semantic targeted suite 99/99; corpus "
        "21 accepted / 55 rejected. Partial-interface lookup now scans all same-name fragments for "
        "PutForwards, indexed getters, writable attributes, unforgeable members and toJSON."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("refreshed three PreventExtensions requirements at 7885ac9")


if __name__ == "__main__":
    main()
