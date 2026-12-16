"""Record targeted runtime evidence for callback interfaces and realm exceptions."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "dcfce99"
COMMAND = "zig test src/runtime.zig"
CALLBACK_TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d"
    "#L7991-L8005 #L14653-L14701 #L14746 callback interface conversion defers lookup"
    " and callable objects bypass operation"
)
LEGACY_CALLBACK_TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d"
    "#L12906-L12974 #L14705-L14735 default iterators and legacy callback interface"
    " objects preserve boundaries and cleanup"
)
EXCEPTION_TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d"
    "#L14903-L14963 realm-qualified exception creation preserves simple, DOM, and"
    " derived constructor policy"
)

TESTS = {
    "whatwg.algorithm_blocks.js-to-callback-interface": CALLBACK_TEST,
    "whatwg.algorithm_blocks.algorithm-line-14724": LEGACY_CALLBACK_TEST,
    "whatwg.algorithm_blocks.algorithm-line-14746": CALLBACK_TEST,
    "whatwg.algorithm_blocks.algorithm-line-14903": EXCEPTION_TEST,
    "whatwg.algorithm_blocks.algorithm-line-14921": EXCEPTION_TEST,
    "whatwg.algorithm_blocks.algorithm-line-14941": EXCEPTION_TEST,
}

IMPLEMENTATIONS = {
    "whatwg.algorithm_blocks.js-to-callback-interface": [
        "src/runtime.zig:convertCallbackInterface",
        "src/conversion.zig:callbackInterfaceValue",
    ],
    "whatwg.algorithm_blocks.algorithm-line-14724": [
        "src/runtime.zig:invokeLegacyCallbackInterfaceObject",
    ],
    "whatwg.algorithm_blocks.algorithm-line-14746": [
        "src/runtime.zig:invokeCallbackInterface",
        "src/runtime.zig:undefinedValue",
    ],
    "whatwg.algorithm_blocks.algorithm-line-14903": [
        "src/runtime.zig:createExceptionInRealm",
        "src/runtime.zig:ExceptionCreation",
    ],
    "whatwg.algorithm_blocks.algorithm-line-14921": [
        "src/runtime.zig:createExceptionInRealm",
        "src/runtime.zig:ExceptionCreation",
    ],
    "whatwg.algorithm_blocks.algorithm-line-14941": [
        "src/runtime.zig:createExceptionInRealm",
        "src/runtime.zig:ExceptionCreation",
    ],
}


def save(path: Path, value: object) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(value, handle, indent=2)
        handle.write("\n")
        temporary = Path(handle.name)
    os.replace(temporary, path)


def record(requirement: str, test: str, evidence: str, entries: dict[str, dict], progress: dict, mapping: dict) -> None:
    if requirement not in entries or requirement not in mapping["requirements"]:
        raise RuntimeError(f"missing conformance row: {requirement}")
    row = progress["requirements"][requirement]
    if row.get("status") == "PASS":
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

    for requirement, test in TESTS.items():
        evidence = (
            f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: "
            f"{test}. The callback path preserves object conversion, direct callable "
            "dispatch with canonical undefined receiver, legacy callback TypeError, "
            "and realm-qualified simple/DOM/derived exception construction."
        )
        record(requirement, test, evidence, entries, progress, mapping)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(TESTS)} callback/exception runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
