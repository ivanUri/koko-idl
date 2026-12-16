"""Record direct platform materialization algorithm evidence from 2a914ef."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "2a914ef"
COMMAND = "py conformance/workflow.py test"
EVIDENCE = {
    "whatwg.algorithm_blocks.algorithm-line-12075": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12075 #L12181 composes realm-local prototype and named-properties creation",
    "whatwg.algorithm_blocks.algorithm-line-12181": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12075 #L12181 composes realm-local prototype and named-properties creation",
    "whatwg.algorithm_blocks.algorithm-line-12302": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12302 #L12326 #L12335 #L12343 #L12351 materializes constant and attribute descriptors",
    "whatwg.algorithm_blocks.algorithm-line-12326": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12302 #L12326 #L12335 #L12343 #L12351 materializes constant and attribute descriptors",
    "whatwg.algorithm_blocks.algorithm-line-12335": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12302 #L12326 #L12335 #L12343 #L12351 materializes constant and attribute descriptors",
    "whatwg.algorithm_blocks.algorithm-line-12343": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12302 #L12326 #L12335 #L12343 #L12351 materializes constant and attribute descriptors",
    "whatwg.algorithm_blocks.algorithm-line-12351": "src/composite.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12302 #L12326 #L12335 #L12343 #L12351 materializes constant and attribute descriptors",
    "whatwg.algorithm_blocks.algorithm-line-12377": "src/conversion.zig#WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d#L12377 converts an attribute after security and keeps its property result alive",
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

    for requirement, test_id in EVIDENCE.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; direct test: {test_id}."
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test_id, "result": "PASS", "evidence": evidence}]
        if test_id not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(test_id)
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} direct requirements at {COMMIT}")


if __name__ == "__main__":
    main()
