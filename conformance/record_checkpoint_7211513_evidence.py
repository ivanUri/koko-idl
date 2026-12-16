"""Record only the direct evidence added by the 7211513 source batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "7211513"
COMMAND = "py conformance/workflow.py test"
EVIDENCE = {
    "gecko.parser.test_arraybuffer.py": (
        "src/semantic.zig#gecko.parser.test_arraybuffer.py classifies all platform buffer interfaces",
        "ArrayBuffer, SharedArrayBuffer, DataView and typed-array classification",
    ),
    "gecko.parser.test_treatNonCallableAsNull.py": (
        "src/semantic.zig#gecko.parser.test_treatNonCallableAsNull.py validates callback-only applicability",
        "TreatNonCallableAsNull callback-only applicability",
    ),
    "gecko.parser.test_float_types.py": (
        "src/semantic.zig#gecko.parser.test_float_types.py validates the generalized LenientFloat rule",
        "LenientFloat property and operation constraints",
    ),
    "whatwg.types.idl-any": (
        "src/semantic.zig#whatwg default and overload matrices cover any aggregates and platform objects",
        "any dictionary aggregate defaults",
    ),
    "whatwg.sections.idl-constructors": (
        "src/semantic.zig#whatwg default and overload matrices cover any aggregates and platform objects",
        "interface constructor overload declarations",
    ),
    "whatwg.sections.idl-overloading": (
        "src/semantic.zig#whatwg default and overload matrices cover any aggregates and platform objects",
        "constructor and operation overload validation",
    ),
    "whatwg.sections.idl-overloading-vs-union": (
        "src/semantic.zig#whatwg default and overload matrices cover any aggregates and platform objects",
        "overload and union distinguishability boundary",
    ),
    "whatwg.sections.idl-objects": (
        "src/semantic.zig#whatwg default and overload matrices cover any aggregates and platform objects",
        "platform object overload type validation",
    ),
    "whatwg.algorithm_blocks.USVString-to-js": (
        "src/strings.zig#whatwg.algorithm_blocks.USVString-to-js normalizes native isolated surrogates before host creation",
        "USVString reverse conversion and surrogate normalization",
    ),
    "whatwg.sections.js-default-tojson": (
        "src/runtime.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12621 #L12646 #L12778 and #L14653 special operation dispatch preserves receiver and cleanup",
        "default toJSON special operation dispatch",
    ),
    "whatwg.sections.js-stringifier": (
        "src/runtime.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12621 #L12646 #L12778 and #L14653 special operation dispatch preserves receiver and cleanup",
        "stringifier special operation dispatch",
    ),
    "whatwg.algorithm_blocks.algorithm-line-14653": (
        "src/runtime.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12621 #L12646 #L12778 and #L14653 special operation dispatch preserves receiver and cleanup",
        "special operation receiver and cleanup algorithm",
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

    for requirement, (test_id, description) in EVIDENCE.items():
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS" and row.get("commit") != COMMIT:
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; direct test: {test_id}."
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test_id, "result": "PASS", "evidence": evidence}]
        map_tests = mapping["requirements"][requirement]["tests"]
        if test_id not in map_tests:
            map_tests.append(test_id)
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} direct requirements at {COMMIT}")


if __name__ == "__main__":
    main()
