"""Record direct evidence for the legacy/observable internal-method batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "f7aa7bd"
COMMAND = "zig test src/runtime.zig"
TEST = (
    "src/runtime.zig#runtime WHATWG "
    "99ebca57cfef5f0e751c4171e46bff011b52278d#L13996 #L14225 #L14306 "
    "#L14530 #L14549 #L14572 #L14590 legacy and observable array invariants "
    "stay explicit at the adapter boundary"
)
EVIDENCE = {
    "whatwg.algorithm_blocks.algorithm-line-13996": "global platform SetPrototypeOf validates prototype shape and host ownership",
    "whatwg.algorithm_blocks.algorithm-line-14225": "legacy named-property visibility preserves the explicit policy boundary",
    "whatwg.algorithm_blocks.algorithm-line-14572": "observable-array indexed descriptor invariants reject malformed traps and clean results",
    "whatwg.algorithm_blocks.algorithm-line-14590": "observable-array length descriptor invariants reject malformed traps and clean results",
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
        if row["status"] == "PASS" and row.get("commit") == COMMIT:
            continue
        evidence = (
            f"Pinned Zig 0.17.1 targeted test passed at source commit {COMMIT}; "
            f"direct test: {TEST}. {description}. Evidence is limited to the "
            "runtime-neutral adapter contract and does not claim engine-defined "
            "JavaScript synthesis or backing-list mutation."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["tests"] = [TEST]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    package = progress["packages"]["runtime"]
    package["checkpoint"] = COMMIT
    package["scope_review"] += (
        " Legacy/observable internal-method batch validates named-property "
        "visibility, global SetPrototypeOf shape, indexed/length descriptor "
        "invariants and malformed-trap cleanup; host backing-list mutation and "
        "full engine prototype policy remain outside this adapter evidence."
    )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
