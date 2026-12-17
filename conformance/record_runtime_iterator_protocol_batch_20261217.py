"""Record direct iterator/callback protocol evidence for the runtime batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "3a614d3"
COMMAND = "zig test src/runtime.zig"
TEST = (
    "src/runtime.zig#runtime WHATWG "
    "99ebca57cfef5f0e751c4171e46bff011b52278d #L12792 #L12947 #L13009 "
    "#L13087 #L14632 property and iterator protocol dispatch preserves "
    "receiver, cleanup, and exception identity"
)
EVIDENCE = {
    "whatwg.algorithm_blocks.algorithm-line-12792": "toString lookup validates callability, receiver identity, cleanup, and exception propagation",
    "whatwg.algorithm_blocks.algorithm-line-12947": "iterator next property invocation validates object result and decodes the iterator step",
    "whatwg.algorithm_blocks.algorithm-line-13009": "iterator return property invocation distinguishes no-return, TypeError, and closed result",
    "whatwg.algorithm_blocks.algorithm-line-13087": "async iterator next property adoption preserves Promise ownership and receiver identity",
    "whatwg.algorithm_blocks.algorithm-line-14632": "async iterator close property adoption handles no-return and cleanup without awaiting the job queue",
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
            "runtime-neutral adapter contract; no JavaScript job queue or engine "
            "backing object is synthesized here."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["tests"] = [TEST]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    package = progress["packages"]["runtime"]
    package["checkpoint"] = COMMIT
    package["scope_review"] += (
        " Iterator/callback protocol batch adds property-based toString, sync "
        "and async next/return dispatch with receiver, callability, object-result, "
        "Promise ownership, no-return, cleanup and exception checks; engine job "
        "queue and backing-object synthesis remain outside the adapter contract."
    )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} runtime requirements at {COMMIT}")


if __name__ == "__main__":
    main()
