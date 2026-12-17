"""Record direct QuotaExceededError serialization evidence."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "a1a15e0"
COMMAND = "zig test src/runtime.zig"
TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
    "QuotaExceededError serialization/deserialization #L5391 #L5401 delegates DOMException data, "
    "preserves nullable quota/requested state, validates requested >= quota, and cleans up once"
)
EVIDENCE = {
    "whatwg.algorithm_blocks.algorithm-line-5391":
        "QuotaExceededError serialization delegates the DOMException payload and records nullable quota/requested slots without replacing null",
    "whatwg.algorithm_blocks.algorithm-line-5401":
        "QuotaExceededError deserialization restores nullable slots, rejects requested < quota with RangeError, and keeps cleanup idempotent",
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

    for requirement, description in EVIDENCE.items():
        row = progress["requirements"][requirement]
        if row["status"] == "PASS":
            if row.get("commit") == COMMIT:
                continue
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = (
            f"Pinned Zig 0.17.1 targeted test passed at source commit {COMMIT}; direct test: {TEST}. "
            f"{description} Evidence covers the runtime-neutral serialization contract and does not claim a JavaScript engine's structured-clone implementation."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["tests"] = [TEST]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    package = progress["packages"]["runtime"]
    package["checkpoint"] = COMMIT
    package["scope_review"] += (
        " QuotaExceededError serialization batch delegates DOMException data, preserves nullable "
        "quota/requested slots, enforces requested >= quota, and cleans up exactly once; "
        "full engine structured-clone integration remains outside this contract."
    )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
