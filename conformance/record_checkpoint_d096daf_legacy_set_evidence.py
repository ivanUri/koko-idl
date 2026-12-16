"""Refresh legacy [[Set]] evidence after completing receiver fallback."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "d096daf"
COMMAND = "zig test src/runtime.zig"
TEST = "src/runtime.zig#runtime WHATWG #L14065 legacy Set preserves Receiver and canonical generic fallback"
REQUIREMENTS = (
    "whatwg.algorithm_blocks.algorithm-line-14065",
    "whatwg.sections.legacy-platform-object-set",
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
    evidence = (
        f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {TEST}. "
        "When O and Receiver are identical, typed indexed/named setters take precedence; "
        "otherwise the runtime uses generic [[Set]] with a canonical String key. A distinct "
        "Receiver remains explicit Unsupported without the host's full receiver-aware hook."
    )
    implementations = {
        "whatwg.algorithm_blocks.algorithm-line-14065": ["src/runtime.zig:legacySetWithReceiver"],
        "whatwg.sections.legacy-platform-object-set": ["src/runtime.zig:legacySetWithReceiver"],
    }
    for requirement in REQUIREMENTS:
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        requirement_mapping = mapping["requirements"][requirement]
        requirement_mapping["implementation"] = implementations[requirement]
        if TEST not in requirement_mapping["tests"]:
            requirement_mapping["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    progress["packages"]["runtime"]["scope_review"] += (
        " Legacy [[Set]] now preserves Receiver identity, prioritizes typed setters, "
        "and falls back to generic [[Set]] only for the exact receiver."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("refreshed legacy Set evidence at d096daf")


if __name__ == "__main__":
    main()
