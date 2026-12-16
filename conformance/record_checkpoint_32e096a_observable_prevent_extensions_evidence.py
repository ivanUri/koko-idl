"""Refresh evidence for the observable-array PreventExtensions invariant."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "0eb11a8"
COMMAND = "zig test src/runtime.zig"
TEST = "src/runtime.zig#runtime WHATWG #L14549 observable array preventExtensions stays extensible while validating trap shapes"
REQUIREMENTS = (
    "whatwg.algorithm_blocks.algorithm-line-14549",
    "whatwg.sections.js-observable-array-preventExtensions",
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
    evidence = f"Direct targeted Zig 0.17.1 runtime test passed at source commit {COMMIT}: {TEST}. The host trap is observed for exceptions, but its boolean result is discarded and the runtime always returns false, preserving the pinned observable-array extensibility invariant."

    for requirement in REQUIREMENTS:
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        if TEST not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(TEST)
        progress["requirements"][requirement].update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"refreshed {len(REQUIREMENTS)} observable-array requirements at {COMMIT}")


if __name__ == "__main__":
    main()
