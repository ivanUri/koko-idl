"""Record direct runtime evidence for global references and key invariants."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "0d27ade"
COMMAND = "zig test src/runtime.zig"
TEST = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
    "#L12033 #L12676 #L12692 realm-local global references preserve creation order and identity; "
    "legacy OwnPropertyKeys keeps strings before symbols and rejects duplicates"
)
EVIDENCE = {
    "whatwg.algorithm_blocks.algorithm-line-12033":
        "realm-local global property references validate object results, preserve creation order, and reject cross-realm identity",
    "whatwg.algorithm_blocks.algorithm-line-12676":
        "legacy/global property lookup preserves the host-created global object identity and rejects malformed primitive results",
    "whatwg.algorithm_blocks.algorithm-line-12692":
        "legacy OwnPropertyKeys preserves string-before-symbol ordering, rejects duplicate keys, and releases malformed host storage",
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
            f"Pinned Zig 0.17.1 targeted test passed at source commit {COMMIT}; "
            f"direct test: {TEST}. {description}. Evidence is limited to the "
            "runtime-neutral adapter contract; no JavaScript engine object synthesis is claimed."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["tests"] = [TEST]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    package = progress["packages"]["runtime"]
    package["checkpoint"] = COMMIT
    package["scope_review"] += (
        " Global-reference and legacy-key invariant batch preserves realm-local identity, "
        "creation order, string-before-symbol ordering, duplicate rejection, and cleanup; "
        "full JavaScript global/prototype synthesis remains outside the adapter contract."
    )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
