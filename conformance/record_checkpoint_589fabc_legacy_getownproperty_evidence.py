"""Record direct evidence for the visibility-aware legacy GetOwnProperty path."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "589fabc"
COMMAND = "zig test src/runtime.zig"
TEST = "src/runtime.zig#runtime WHATWG #L14162 legacy platform PreventExtensions stays extensible while preserving boundaries and cleanup"
NEW_REQUIREMENTS = {
    "whatwg.algorithm_blocks.algorithm-line-14054": ["src/runtime.zig:legacyGetOwnProperty"],
    "whatwg.algorithm_blocks.algorithm-line-14306": ["src/runtime.zig:legacyGetOwnPropertyIgnoringNamed"],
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
        f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {TEST}. "
        "The test routes the ordinary legacy [[GetOwnProperty]] entry point through the "
        "visibility-aware host callback with ignoreNamedProps=false, then calls the abstract "
        "LegacyPlatformObjectGetOwnProperty path with ignoreNamedProps=true. Both descriptor "
        "shapes are validated and released exactly once."
    )
    for requirement, implementation in NEW_REQUIREMENTS.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        if progress["requirements"][requirement].get("status") == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        requirement_mapping = mapping["requirements"][requirement]
        requirement_mapping["implementation"] = implementation
        if TEST not in requirement_mapping["tests"]:
            requirement_mapping["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    progress["packages"]["runtime"]["scope_review"] += (
        " Visibility-aware legacy GetOwnProperty dispatch now covers both ordinary and "
        "ignoreNamedProps branches with descriptor validation and cleanup."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("recorded two legacy GetOwnProperty algorithm rows at 589fabc")


if __name__ == "__main__":
    main()
