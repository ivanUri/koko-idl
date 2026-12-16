"""Record direct evidence from the next Conversion, Runtime and Semantic batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "2144bfb"
COMMAND = "py conformance/workflow.py test"
WHATWG_COMMIT = "99ebca57cfef5f0e751c4171e46bff011b52278d"
EVIDENCE: dict[str, tuple[str, str]] = {}


def add(requirements: list[str], test_id: str, description: str) -> None:
    for requirement in requirements:
        EVIDENCE[requirement] = (test_id, description)


conversion_tests = {
    8640: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8640 maps detached BufferSource state before conversion",
    8655: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8655 unwraps a view to its shared backing policy",
    8668: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8668 refuses detached transfer input without retaining it",
    8680: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8680 releases a malformed transfer range before reporting failure",
    8688: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8688 preserves a valid transfer range and one-shot cleanup",
    8727: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8727 creates FrozenArray from one ordered iterable snapshot",
    8738: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8738 routes ObservableArray through its host exotic object",
    8749: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8749 passes the ObservableArray backing list in source order",
    8780: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8780 rejects resizable backing unless the type opts in",
    8803: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8803 models AllowShared and AllowResizable as independent capabilities",
    8829: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8829 accepts a shared resizable view only with both permissions",
    8857: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8857 applies Clamp to the complete octet range",
    8884: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8884 keeps modulo and Clamp behavior distinct",
    9475: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9475 keeps BufferSource view identity and byte ownership explicit",
}
for line, test_id in conversion_tests.items():
    add([f"whatwg.algorithm_blocks.algorithm-line-{line}"], test_id, f"pinned WHATWG algorithm line {line} has direct Zig assertions")

add(
    ["whatwg.sections.js-environment", "whatwg.sections.js-namespaces", "whatwg.sections.namespace-object"],
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L7250-L7276 #L14845-L14872 initial objects stay realm-local and namespace objects remain opaque",
    "realm-local initial objects and namespace object creation preserve host identity",
)
add(
    ["whatwg.sections.js-extended-attributes", "whatwg.sections.js-legacy-extended-attributes"],
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9581-L9612 #L10805-L10815 extended and legacy extended attributes stay explicit host policy",
    "extended-attribute policy remains explicit at the runtime host boundary",
)
add(
    ["whatwg.sections.js-security", "whatwg.sections.js-overloads", "whatwg.sections.legacy-factory-functions"],
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L11527-L11548 #L11560-L11585 #L12024-L12064 security, overload, and legacy factory contracts preserve host policy",
    "security checks, overload selection and legacy factory construction preserve receiver/newTarget policy",
)
add(
    ["whatwg.sections.js-default-iterator-object", "whatwg.sections.js-iterator-prototype-object", "whatwg.sections.legacy-callback-interface-object"],
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12906-L12974 #L14705-L14735 default iterators and legacy callback interface objects preserve boundaries",
    "default iterator/prototype and callback-interface object boundaries preserve cleanup and receiver identity",
)
add(
    ["whatwg.sections.js-exception-objects", "whatwg.sections.js-creating-throwing-exceptions", "whatwg.sections.js-handling-exceptions"],
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L14891-L14938 #L15008-L15018 exception creation and propagation preserve opaque identity",
    "exception creation and propagation preserve opaque host identity and original errors",
)

add(
    ["whatwg.extended_attributes.LegacyOverrideBuiltIns", "whatwg.extended_attributes.LegacyUnenumerableNamedProperties"],
    "src/semantic.zig#validate legacy type and named property applicability",
    "named-property legacy attributes assert valid targets and invalid getter/partial/inheritance shapes",
)
add(
    ["whatwg.extended_attributes.LegacyWindowAlias"],
    "src/semantic.zig#validate residual callback and legacy interface attribute matrices",
    "LegacyWindowAlias asserts exposure, duplicate-alias and interface-object conflict rules",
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
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; direct test: {test_id}."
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
