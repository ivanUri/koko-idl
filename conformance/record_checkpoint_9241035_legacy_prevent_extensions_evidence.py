"""Record corrected evidence for the legacy PreventExtensions invariant."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "9241035"
COMMAND = "zig test src/runtime.zig"
LEGACY_TEST = "src/runtime.zig#runtime WHATWG #L14162 legacy platform PreventExtensions stays extensible while preserving boundaries and cleanup"
NAMED_TEST = "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d named property internal methods #L12621 #L12646 #L12778 preserve names, descriptors, deletion, and extensibility"
NEW_REQUIREMENTS = ("whatwg.algorithm_blocks.algorithm-line-14162",)
REFRESH_REQUIREMENTS = (
    "whatwg.sections.legacy-platform-object-preventextensions",
    "whatwg.sections.named-properties-object-preventextensions",
)


def save(path: Path, value: object) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(value, handle, indent=2)
        handle.write("\n")
        temporary = Path(handle.name)
    os.replace(temporary, path)


def record(
    requirement: str,
    test: str,
    evidence: str,
    entries: dict[str, dict],
    progress: dict,
    mapping: dict,
    allow_existing: bool,
) -> None:
    if requirement not in entries or requirement not in mapping["requirements"]:
        raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
    row = progress["requirements"][requirement]
    if row.get("status") == "PASS" and not allow_existing:
        raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
    entries[requirement]["verification"] = "PASS"
    entries[requirement]["tests"] = [{"id": test, "result": "PASS", "evidence": evidence}]
    if test not in mapping["requirements"][requirement]["tests"]:
        mapping["requirements"][requirement]["tests"].append(test)
    row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)


def main() -> None:
    inventory_path = ROOT / "inventory.json"
    progress_path = ROOT / "progress.json"
    mapping_path = ROOT / "implementation-map.json"
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    progress = json.loads(progress_path.read_text(encoding="utf-8"))
    mapping = json.loads(mapping_path.read_text(encoding="utf-8"))
    entries = {entry["id"]: entry for entry in inventory["entries"]}

    legacy_evidence = f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {LEGACY_TEST}. The host callback result is deliberately ignored and the runtime returns false, preserving the pinned Web IDL extensibility invariant."
    named_evidence = f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {NAMED_TEST}. The named-property dispatch path now verifies the same false PreventExtensions invariant."
    record(NEW_REQUIREMENTS[0], LEGACY_TEST, legacy_evidence, entries, progress, mapping, False)
    record(REFRESH_REQUIREMENTS[0], LEGACY_TEST, legacy_evidence, entries, progress, mapping, True)
    record(REFRESH_REQUIREMENTS[1], NAMED_TEST, named_evidence, entries, progress, mapping, True)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print("recorded one new and refreshed two legacy PreventExtensions requirements at 9241035")


if __name__ == "__main__":
    main()
