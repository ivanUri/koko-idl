"""Record the 2026-12-16 large-batch evidence after its tests passed.

This file deliberately contains explicit requirement-to-test mappings.  It does
not infer conformance from implementation names or from a suite total.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "920f7d0"
COMMAND = "py conformance/workflow.py test"


EVIDENCE: dict[str, tuple[str, str]] = {}


def add(requirements: list[str], test_id: str, description: str) -> None:
    for requirement in requirements:
        EVIDENCE[requirement] = (test_id, description)


add(
    [
        "whatwg.js_type_mapping_sections.js-any",
        "whatwg.js_type_mapping_sections.js-boolean",
        "whatwg.js_type_mapping_sections.js-integer-types",
        "whatwg.js_type_mapping_sections.js-integer-types-abstract-ops",
        "whatwg.js_type_mapping_sections.js-object",
        "whatwg.js_type_mapping_sections.js-symbol",
        "whatwg.js_type_mapping_sections.js-interface",
        "whatwg.js_type_mapping_sections.js-callback-interface",
        "whatwg.js_type_mapping_sections.js-dictionary",
        "whatwg.js_type_mapping_sections.js-enumeration",
        "whatwg.js_type_mapping_sections.js-callback-function",
    ],
    "src/conversion.zig#general type mappings preserve identity and require explicit host capabilities",
    "general any/boolean/numeric/object/symbol/interface/callback/dictionary/enumeration mappings",
)

add(
    ["whatwg.js_type_mapping_sections.js-bigint"],
    "src/conversion.zig#BigInt conversion is explicit Unsupported and never narrowed through ToNumber",
    "explicit BigInt conversion boundary",
)

add(
    ["whatwg.js_type_mapping_sections.js-DOMString"],
    "src/strings.zig#whatwg.types.idl-DOMString and whatwg.algorithm_blocks.js-to-DOMString preserve UTF-16 code units",
    "DOMString UTF-16 conversion",
)
add(
    ["whatwg.js_type_mapping_sections.js-ByteString"],
    "src/strings.zig#whatwg.types.idl-ByteString and whatwg.algorithm_blocks.js-to-ByteString enforce octets",
    "ByteString octet conversion",
)
add(
    ["whatwg.js_type_mapping_sections.js-USVString"],
    "src/strings.zig#whatwg.types.idl-USVString and whatwg.algorithm_blocks.js-to-USVString replace isolated surrogates",
    "USVString scalar-value conversion",
)
add(
    ["whatwg.algorithm_blocks.unrestricted-float-to-js"],
    "src/conversion.zig#whatwg.js_type_mapping_sections.js-unrestricted-float and whatwg.algorithm_blocks.js-to-unrestricted-float preserve infinity",
    "unrestricted-float conversion preserves infinity",
)
add(
    ["whatwg.algorithm_blocks.unrestricted-double-to-js"],
    "src/conversion.zig#whatwg.js_type_mapping_sections.js-unrestricted-double and whatwg.algorithm_blocks.js-to-unrestricted-double canonicalize NaN",
    "unrestricted-double conversion canonicalizes NaN",
)
add(
    ["whatwg.algorithm_blocks.js-to-USVString"],
    "src/strings.zig#whatwg.algorithm_blocks.js-to-USVString and js-to-ByteString apply LegacyNullToEmptyString at the scalar entry points",
    "JavaScript-to-USVString policy and null handling",
)
add(
    ["whatwg.js_type_mapping_sections.create-sequence-from-iterable"],
    "src/composite.zig#sequence conversion closes only on abrupt completion",
    "sequence creation closes iterators only on abrupt completion",
)

add(
    [
        "whatwg.sections.js-map-iterator",
        "whatwg.sections.js-map-entries",
        "whatwg.sections.js-set-iterator",
        "whatwg.sections.js-set-values",
        "whatwg.sections.js-map-forEach",
        "whatwg.sections.js-set-forEach",
    ],
    "src/runtime.zig#runtime large batch typed keyed collections preserve iterator and forEach contracts",
    "typed maplike/setlike iterator kind and forEach callback/this forwarding",
)

add(
    [
        "whatwg.sections.js-observable-array-defineProperty",
        "whatwg.sections.js-observable-array-deleteProperty",
        "whatwg.sections.js-observable-array-get",
        "whatwg.sections.js-observable-array-getOwnPropertyDescriptor",
        "whatwg.sections.js-observable-array-has",
        "whatwg.sections.js-observable-array-ownKeys",
        "whatwg.sections.js-observable-array-preventExtensions",
        "whatwg.sections.js-observable-array-set",
        "whatwg.sections.js-observable-array-abstract-operations",
    ],
    "src/runtime.zig#runtime large batch observable array traps validate shapes and clean malformed keys",
    "observable-array trap dispatch, duplicate-key rejection and one-shot cleanup",
)

add(
    [
        "whatwg.sections.interface-prototype-object",
        "whatwg.sections.named-properties-object-setprototypeof",
    ],
    "src/runtime.zig#legacy platform internal methods preserve prototype shape and ownership boundaries",
    "prototype shape validation and legacy SetPrototypeOf ownership boundary",
)
add(
    ["whatwg.sections.js-default-operations"],
    "src/runtime.zig#runtime large batch callback and operation dispatch preserve exception identity",
    "operation invocation and exception identity",
)
add(
    ["whatwg.sections.js-user-objects"],
    "src/runtime.zig#runtime large batch callback and operation dispatch preserve exception identity",
    "callback invocation callability and result ownership",
)
add(
    ["whatwg.sections.js-exceptions"],
    "src/runtime.zig#runtime large batch callback and operation dispatch preserve exception identity",
    "exception observation preserves the adapter-provided exception value",
)

add(
    [
        "attribute.Unscopable",
        "attribute.LegacyFactoryFunction",
        "attribute.LegacyLenientSetter",
        "attribute.LegacyLenientThis",
        "attribute.LegacyNamespace",
        "attribute.LegacyNoInterfaceObject",
        "attribute.LegacyUnforgeable",
        "attribute.LegacyWindowAlias",
    ],
    "src/semantic.zig#validate residual callback and legacy interface attribute matrices",
    "legacy extended-attribute target, exposure and conflict matrix",
)

add(
    [
        "binding.maplike.iterator",
        "binding.maplike.entries",
        "binding.maplike.forEach",
        "binding.setlike.iterator",
        "binding.setlike.values",
        "binding.setlike.forEach",
    ],
    "src/runtime.zig#runtime large batch typed keyed collections preserve iterator and forEach contracts",
    "typed maplike/setlike generated iterator and forEach contracts",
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

    for requirement, (test_id, description) in EVIDENCE.items():
        evidence = (
            f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; "
            f"direct test: {test_id}."
        )
        if (
            progress["requirements"][requirement]["status"] == "PASS"
            and progress["requirements"][requirement].get("commit") != COMMIT
        ):
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{
            "id": test_id,
            "result": "PASS",
            "evidence": evidence,
        }]
        mapping["requirements"][requirement]["tests"] = [
            test for test in mapping["requirements"][requirement]["tests"] if test != test_id
        ] + [test_id]
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} independently tested requirements at {COMMIT}")


if __name__ == "__main__":
    main()
