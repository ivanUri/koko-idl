"""Record direct runtime evidence for string, toJSON, and async iterator state."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "ad000df"
COMMAND = "zig test src/runtime.zig"
TESTS = {
    "whatwg.algorithm_blocks.algorithm-line-7232": (
        "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
        "#L7184 #L7232 DOMString and USVString conversion preserve code units and replace unpaired surrogates",
        "USVString conversion replaces every unpaired UTF-16 surrogate with U+FFFD while preserving valid pairs.",
    ),
    "whatwg.algorithm_blocks.algorithm-line-11550": (
        "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
        "#L11529 #L11544 #L11550 default toJSON collects inherited JSON attributes in ordered-map order",
        "default toJSON collection walks the supplied inheritance stack from base to derived and preserves ordered replacement semantics.",
    ),
    "whatwg.algorithm_blocks.algorithm-line-11964": (
        "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
        "#L11964 #L12023 #L12036 #L12052 #L12060 default async iterator state serializes ongoing operations and finish transitions",
        "async iterator state rejects overlapping next calls, clears ongoing state on settlement, and transitions to finished at end of iteration.",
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

    for requirement, (test, description) in TESTS.items():
        row = progress["requirements"][requirement]
        if row["status"] == "PASS":
            if row.get("commit") == COMMIT:
                continue
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = (
            f"Pinned Zig 0.17.1 targeted test passed at source commit {COMMIT}; direct test: {test}. "
            f"{description} Evidence is limited to the runtime-neutral adapter/state contract; "
            "JavaScript engine object synthesis and job scheduling are not claimed."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["tests"] = [test]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    package = progress["packages"]["runtime"]
    package["checkpoint"] = COMMIT
    package["scope_review"] += (
        " String/toJSON/async-state batch covers USVString surrogate replacement, ordered "
        "default toJSON inheritance collection, and async iterator ongoing/finished state; "
        "engine object synthesis and job scheduling remain outside the adapter contract."
    )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(TESTS)} runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
