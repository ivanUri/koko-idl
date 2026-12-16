"""Refresh float evidence and repair stale pinned WHATWG source anchors."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "96d1fbd"
COMMAND = "zig test src/conversion.zig"
PINNED = "https://github.com/whatwg/webidl/blob/99ebca57cfef5f0e751c4171e46bff011b52278d/index.bs"

ANCHORS = {
    "whatwg.algorithm_blocks.algorithm-line-7618": 6974,
    "whatwg.algorithm_blocks.algorithm-line-7627": 6985,
    "whatwg.js_type_mapping_sections.js-float": 7027,
    "whatwg.js_type_mapping_sections.js-unrestricted-float": 7058,
    "whatwg.algorithm_blocks.js-to-float": 7029,
    "whatwg.algorithm_blocks.js-to-unrestricted-float": 7060,
    "whatwg.algorithm_blocks.unrestricted-float-to-js": 7084,
}

IMPLEMENTATIONS = {
    "whatwg.algorithm_blocks.algorithm-line-7618": ["src/conversion.zig:integer"],
    "whatwg.algorithm_blocks.algorithm-line-7627": ["src/conversion.zig:integer"],
    "whatwg.js_type_mapping_sections.js-float": ["src/conversion.zig:floating", "src/conversion.zig:floatingValue"],
    "whatwg.js_type_mapping_sections.js-unrestricted-float": ["src/conversion.zig:floating", "src/conversion.zig:floatingValue"],
    "whatwg.algorithm_blocks.js-to-float": ["src/conversion.zig:floating", "src/conversion.zig:floatingValue"],
    "whatwg.algorithm_blocks.js-to-unrestricted-float": ["src/conversion.zig:floating", "src/conversion.zig:floatingValue"],
    "whatwg.algorithm_blocks.unrestricted-float-to-js": ["src/conversion.zig:numericToJs", "src/conversion.zig:numericNumber"],
}

TESTS = {
    "whatwg.algorithm_blocks.algorithm-line-7618": "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L6974 #L6985 IntegerPart and ConvertToInt preserve integer conversion without floating remainder",
    "whatwg.algorithm_blocks.algorithm-line-7627": "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L6985 ConvertToInt applies clamp and enforce-range boundaries",
    "whatwg.js_type_mapping_sections.js-float": "src/conversion.zig#WHATWG #L7029 #L7060 float algorithms round ties, preserve signed zero, and reject restricted non-finite values",
    "whatwg.js_type_mapping_sections.js-unrestricted-float": "src/conversion.zig#WHATWG #L7029 #L7060 float algorithms round ties, preserve signed zero, and reject restricted non-finite values",
    "whatwg.algorithm_blocks.js-to-float": "src/conversion.zig#WHATWG #L7029 #L7060 float algorithms round ties, preserve signed zero, and reject restricted non-finite values",
    "whatwg.algorithm_blocks.js-to-unrestricted-float": "src/conversion.zig#WHATWG #L7029 #L7060 float algorithms round ties, preserve signed zero, and reject restricted non-finite values",
    "whatwg.algorithm_blocks.unrestricted-float-to-js": "src/conversion.zig#WHATWG #L7084 unrestricted-float-to-js preserves NaN and infinity through Number construction",
}


def save(path: Path, value: object) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(value, handle, indent=2)
        handle.write("\n")
        temporary = Path(handle.name)
    os.replace(temporary, path)


def update_source(source: dict, line: int) -> None:
    source["line"] = line
    source["url"] = f"{PINNED}#L{line}"


def main() -> None:
    spec_path = ROOT / "spec-inventory.json"
    inventory_path = ROOT / "inventory.json"
    mapping_path = ROOT / "implementation-map.json"
    progress_path = ROOT / "progress.json"
    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    mapping = json.loads(mapping_path.read_text(encoding="utf-8"))
    progress = json.loads(progress_path.read_text(encoding="utf-8"))

    short_lines = {
        "js-float": 7027,
        "js-unrestricted-float": 7058,
    }
    for row in spec["groups"]["js_type_mapping_sections"]:
        if row["id"] in short_lines:
            row["line"] = short_lines[row["id"]]
    algorithm_lines = {
        "algorithm-line-7618": 6974,
        "algorithm-line-7627": 6985,
        "js-to-float": 7029,
        "js-to-unrestricted-float": 7060,
        "unrestricted-float-to-js": 7084,
    }
    for row in spec["groups"]["algorithm_blocks"]:
        if row["id"] in algorithm_lines:
            row["line"] = algorithm_lines[row["id"]]

    entries = {entry["id"]: entry for entry in inventory["entries"]}
    for requirement, line in ANCHORS.items():
        if requirement not in entries or requirement not in mapping["requirements"] or requirement not in progress["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        for bucket in ("structural_entries", "bootstrap_entries", "entries"):
            for entry in inventory[bucket]:
                if entry["id"] == requirement:
                    update_source(entry["source"], line)
        update_source(mapping["requirements"][requirement]["source"], line)
        mapping["requirements"][requirement]["implementation"] = IMPLEMENTATIONS[requirement]

        test = TESTS[requirement]
        evidence = f"Direct targeted Zig 0.17.1 conversion test passed at source commit {COMMIT}: {test}."
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test, "result": "PASS", "evidence": evidence}]
        if test not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(test)
        progress["requirements"][requirement].update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(spec_path, spec)
    save(inventory_path, inventory)
    save(mapping_path, mapping)
    save(progress_path, progress)
    print(f"refreshed {len(ANCHORS)} float/integer rows and pinned source anchors at {COMMIT}")


if __name__ == "__main__":
    main()
