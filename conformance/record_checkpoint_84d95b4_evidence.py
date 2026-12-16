"""Record direct evidence from the 84d95b4 large implementation batch.

Only requirements with a named source test and a pinned reference anchor are
updated here.  IR, Codegen, and Stability have executable coverage but no
behavior rows in the current 719-entry inventory, so they are deliberately not
counted as inventory PASS by this checkpoint.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "84d95b4"
COMMAND = "py conformance/workflow.py test"
WHATWG_COMMIT = "99ebca57cfef5f0e751c4171e46bff011b52278d"

EVIDENCE: dict[str, tuple[str, str]] = {}


def add(requirements: list[str], test_id: str, description: str) -> None:
    for requirement in requirements:
        EVIDENCE[requirement] = (test_id, description)


add(
    [
        "gecko.parser.test_builtin_filename.py",
        "gecko.parser.test_builtins.py",
        "gecko.parser.test_bytestring.py",
        "gecko.parser.test_cereactions.py",
        "gecko.parser.test_conditional_dictionary_member.py",
        "gecko.parser.test_constructor_no_interface_object.py",
        "gecko.parser.test_incomplete_parent.py",
        "gecko.parser.test_incomplete_types.py",
        "gecko.parser.test_legacyTreatNonObjectAsNull.py",
        "gecko.parser.test_promise.py",
        "gecko.parser.test_sanity.py",
        "gecko.parser.test_stringifier.py",
        "gecko.parser.test_undefined.py",
        "gecko.parser.test_usvstring.py",
    ],
    "src/semantic.zig#gecko remaining supported fixtures keep exact diagnostics",
    "accepted and rejected Gecko fixtures retain explicit semantic diagnostics",
)
add(
    [
        "gecko.parser.test_double_null.py",
        "gecko.parser.test_forward_decl.py",
    ],
    "src/semantic.zig#gecko parser-only double-null and forward-declaration fixtures stay explicit",
    "unsupported parser-only constructs remain explicit UnexpectedToken diagnostics",
)
add(
    ["gecko.parser.test_error_colno.py", "gecko.parser.test_error_lineno.py"],
    "src/semantic.zig#gecko error_colno and error_lineno retain exact parser locations",
    "diagnostic line and column positions are asserted exactly",
)

conversion_tests = {
    7618: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L7618 applies the integer abstract operation without floating remainder",
    7627: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L7627 applies clamp and enforce-range boundaries",
    9211: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9211 validates SharedArrayBuffer policy before ownership transfer",
    9229: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9229 accepts a bounded DataView byte range",
    9249: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9249 accepts typed-array views through the host range contract",
    9293: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9293 rejects detached storage even when detached policy is requested",
    9306: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9306 releases malformed byte-length results",
    9319: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9319 rejects an ArrayBuffer with a view offset",
    9335: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9335 rejects byte-range arithmetic overflow",
    9361: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9361 keeps detached sources byte-empty",
    9373: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9373 releases a BufferSource exactly once",
    9387: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9387 accepts an ArrayBuffer with an exact byte range",
    9403: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9403 preserves an ArrayBufferView offset and length",
    9434: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9434 routes a valid BufferSource through the unified type mapping",
    9449: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9449 rejects detached BufferSource values in unified mapping",
    9460: "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9460 reports an unavailable BufferSource host capability explicitly",
}
for line, test_id in conversion_tests.items():
    add(
        [f"whatwg.algorithm_blocks.algorithm-line-{line}"],
        test_id,
        f"pinned WHATWG algorithm line {line} has direct Zig assertions",
    )

composite_tests = {
    8234: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8234 creates a sequence from an iterable in order",
    8377: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8377 closes an iterator after an element conversion abrupt completion",
    8393: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8393 rejects a non-object iterator result",
    8418: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8418 applies a sequence resource bound and closes once",
    8456: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L8456 concatN preserves source order and rejects bounded overflow",
    9514: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9514 materializes a frozen array from the converted snapshot",
    9528: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9528 propagates frozen-array host failure after conversion",
    9548: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9548 concatN allocation failure leaves input snapshots untouched",
    9570: "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L9570 materializes an observable-array snapshot without retaining iterator storage",
}
for line, test_id in composite_tests.items():
    add(
        [f"whatwg.algorithm_blocks.algorithm-line-{line}"],
        test_id,
        f"pinned WHATWG algorithm line {line} has direct Zig assertions",
    )

named_property_test = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
    "named property internal methods #L12621 #L12646 #L12778 preserve names, descriptors, deletion, and extensibility"
)
add(
    [
        "whatwg.sections.named-properties-object",
        "whatwg.sections.named-properties-object-getownproperty",
        "whatwg.sections.named-properties-object-defineownproperty",
        "whatwg.sections.named-properties-object-delete",
        "whatwg.sections.named-properties-object-preventextensions",
    ],
    named_property_test,
    "named-property internal methods assert own-property, definition, deletion and extensibility boundaries",
)
add(
    ["whatwg.sections.js-iterable"],
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d asynchronous iterable close #L14653 accepts host resolution and releases it once",
    "async iterator close asserts host Promise resolution and one-shot cleanup",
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
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
        evidence = f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; direct test: {test_id}."
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test_id, "result": "PASS", "evidence": evidence}]
        map_row = mapping["requirements"][requirement]
        if test_id not in map_row["tests"]:
            map_row["tests"].append(test_id)
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} direct requirements at {COMMIT}")


if __name__ == "__main__":
    main()
