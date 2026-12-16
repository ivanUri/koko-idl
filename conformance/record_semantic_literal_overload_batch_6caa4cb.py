"""Record direct evidence for semantic literal and overload validation."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "6caa4cb"
COMMAND = r'F:\koko-project\.tools\zig-x86_64-windows-0.17.1\zig.exe test src/semantic.zig --test-filter "whatwg semantic token and algorithm matrix"'
TEST = "src/semantic.zig#whatwg semantic token and algorithm matrix"
REQUIREMENTS = {
    "whatwg.algorithm_blocks.algorithm-line-1457": [
        "src/semantic.zig:isNumericLiteral",
        "src/semantic.zig:integerLiteralInRange",
        "src/semantic.zig:constantMatchesType",
    ],
    "whatwg.algorithm_blocks.decimal-token-value": [
        "src/semantic.zig:isNumericLiteral",
        "src/semantic.zig:floatingLiteralInRange",
        "src/semantic.zig:defaultMatchesType",
    ],
    "whatwg.algorithm_blocks.string-literal": [
        "src/semantic.zig:validStringScalarValues",
        "src/semantic.zig:isStringLiteral",
        "src/semantic.zig:isByteStringLiteral",
    ],
    "whatwg.algorithm_blocks.algorithm-line-3180": [
        "src/semantic.zig:argumentsDistinguishable",
        "src/semantic.zig:distinguishable",
        "src/semantic.zig:validateMembers",
    ],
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
    evidence = (
        f"Pinned WHATWG WebIDL commit 99ebca57cfef5f0e751c4171e46bff011b52278d; "
        f"targeted Zig 0.17.1 test passed at source commit {COMMIT}: {TEST}. "
        "The matrix covers signed/hex/octal integer literals and range rejection, "
        "decimal lexical/range boundaries including float overflow, string scalar "
        "and ByteString limits, and constructor/optional/variadic overload shapes."
    )
    for requirement, implementation in REQUIREMENTS.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        if progress["requirements"][requirement]["status"] == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement].update(
            implementation_status="IMPLEMENTED",
            verification="PASS",
            review="NORMATIVE_REQUIREMENT",
            tests=[{"id": TEST, "result": "PASS", "evidence": evidence}],
        )
        mapping["requirements"][requirement]["implementation"] = implementation
        mapping["requirements"][requirement]["review"] = "NORMATIVE_REQUIREMENT"
        if TEST not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    semantic = progress["packages"]["semantic"]
    semantic["checkpoint"] = COMMIT
    semantic["scope_review"] += (
        " Literal/overload batch directly covers integer base/range, decimal "
        "lexical/range and float overflow, UTF-8/ByteString scalar boundaries, "
        "and effective overload-shape validation. Exact JavaScript numeric "
        "rounding and runtime dispatch remain outside this semantic evidence."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(REQUIREMENTS)} semantic literal/overload requirements at {COMMIT}")


if __name__ == "__main__":
    main()
