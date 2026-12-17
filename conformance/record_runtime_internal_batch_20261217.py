"""Record the runtime internal-method batch after direct targeted tests.

This script is deliberately explicit.  It records only the WHATWG algorithm
anchors exercised by the two new runtime tests; it does not infer conformance
from symbols, suite totals, or host capability declarations.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "d705f22"
COMMAND = "zig test src/runtime.zig"

OBJECT_RECEIVER_TEST = (
    "src/runtime.zig#runtime WHATWG platform internal-method cluster rejects "
    "primitive receivers before host dispatch"
)
ITERATOR_TEST = (
    "src/runtime.zig#runtime WHATWG "
    "99ebca57cfef5f0e751c4171e46bff011b52278d#L12906-L12974 "
    "#L14705-L14735 default iterators and legacy callback interface objects "
    "preserve boundaries"
)
COLLECTION_TEST = (
    "src/runtime.zig#runtime WHATWG "
    "99ebca57cfef5f0e751c4171e46bff011b52278d maplike #L13321 #L13373 "
    "#L13391 #L13410 #L13452 #L13475 #L13498 #L13528 #L13559 and setlike "
    "#L13594 #L13644 #L13663 #L13672 #L13714 #L13737 #L13766 #L13795 "
    "methods preserve observable results, order, receiver identity, callback "
    "arguments, and cleanup"
)
EXCEPTION_TEST = (
    "src/runtime.zig#runtime WHATWG "
    "99ebca57cfef5f0e751c4171e46bff011b52278d#L14903-L14963 "
    "realm-qualified exception creation preserves simple, DOM, and derived "
    "constructor policy"
)


EVIDENCE: dict[str, tuple[str, str]] = {}


def add(requirements: list[str], test_id: str, description: str) -> None:
    for requirement in requirements:
        EVIDENCE[requirement] = (test_id, description)


add(
    [
        "whatwg.algorithm_blocks.algorithm-line-12665",
        "whatwg.algorithm_blocks.algorithm-line-12824",
    ],
    OBJECT_RECEIVER_TEST,
    "internal platform method calls reject primitive receivers before host dispatch",
)
add(
    [
        "whatwg.algorithm_blocks.algorithm-line-12974",
    ],
    ITERATOR_TEST,
    "default iterator acquisition and next dispatch preserve iterator identity",
)
add(
    [
        "whatwg.algorithm_blocks.algorithm-line-13147",
        "whatwg.algorithm_blocks.algorithm-line-13236",
        "whatwg.algorithm_blocks.algorithm-line-14857",
    ],
    OBJECT_RECEIVER_TEST,
    "async iterator next/close and internal binding boundaries reject primitive receivers",
)
add(
    [
        "whatwg.algorithm_blocks.algorithm-line-13331",
        "whatwg.algorithm_blocks.algorithm-line-13351",
        "whatwg.algorithm_blocks.algorithm-line-13380",
        "whatwg.algorithm_blocks.algorithm-line-13398",
        "whatwg.algorithm_blocks.algorithm-line-13417",
        "whatwg.algorithm_blocks.algorithm-line-13436",
        "whatwg.algorithm_blocks.algorithm-line-13459",
        "whatwg.algorithm_blocks.algorithm-line-13482",
        "whatwg.algorithm_blocks.algorithm-line-13507",
        "whatwg.algorithm_blocks.algorithm-line-13537",
        "whatwg.algorithm_blocks.algorithm-line-13568",
        "whatwg.algorithm_blocks.algorithm-line-13603",
        "whatwg.algorithm_blocks.algorithm-line-13623",
        "whatwg.algorithm_blocks.algorithm-line-13651",
        "whatwg.algorithm_blocks.algorithm-line-13679",
        "whatwg.algorithm_blocks.algorithm-line-13698",
        "whatwg.algorithm_blocks.algorithm-line-13721",
        "whatwg.algorithm_blocks.algorithm-line-13746",
        "whatwg.algorithm_blocks.algorithm-line-13775",
        "whatwg.algorithm_blocks.algorithm-line-13804",
        "whatwg.algorithm_blocks.algorithm-line-13826",
        "whatwg.algorithm_blocks.algorithm-line-13831",
        "whatwg.algorithm_blocks.algorithm-line-13849",
        "whatwg.algorithm_blocks.algorithm-line-13858",
    ],
    COLLECTION_TEST,
    "maplike/setlike method dispatch preserves order, receiver identity, callback forwarding, and cleanup",
)
add(
    ["whatwg.sections.js-DOMException-specialness"],
    EXCEPTION_TEST,
    "realm-qualified simple, DOM, and derived exception construction validates object identity",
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
        if row["status"] == "PASS" and row.get("commit") != COMMIT:
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = (
            f"Pinned Zig 0.17.1 targeted test passed at source commit {COMMIT}; "
            f"direct test: {test_id}. Evidence is limited to the runtime-neutral "
            f"adapter contract and does not claim engine-defined JavaScript synthesis."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{
            "id": test_id,
            "result": "PASS",
            "evidence": evidence,
        }]
        mapping["requirements"][requirement]["tests"] = [test_id]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    runtime_package = progress["packages"]["runtime"]
    runtime_package["checkpoint"] = COMMIT
    runtime_package["scope_review"] += (
        " Runtime internal-method batch adds direct primitive-receiver rejection "
        "for ordinary/legacy/collection/iterator boundaries, realm identity "
        "validation for created exceptions, and direct maplike/setlike method "
        "dispatch evidence; evidence remains limited to the runtime-neutral "
        "adapter contract."
    )
    semantic_package = progress["packages"]["semantic"]
    semantic_package["checkpoint"] = COMMIT
    semantic_package["scope_review"] += (
        " Parser/AST source-span batch now records exact spans for definitions, "
        "members, types, dictionary members and extended attributes without "
        "trailing trivia; Argument.span remains intentionally unchanged."
    )

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
