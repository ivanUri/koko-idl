"""Record direct semantic evidence for DOMException-derived declarations."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "9a8f27a"
COMMAND = "zig test src/semantic.zig"
TEST = (
    "src/semantic.zig#semantic WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
    "DOMException-derived-interfaces and DOMException-derived-predefineds"
)
EVIDENCE = {
    "whatwg.sections.idl-DOMException-derived-interfaces":
        "[Serializable] is restricted to interfaces and derived DOMException names require the Error suffix and valid constructor/message shape",
    "whatwg.sections.idl-DOMException-derived-predefineds":
        "Pinned QuotaExceededError declaration validates DOMException inheritance, [Exposed=*], [Serializable], constructor defaults, and nullable quota/requested attributes",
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
            f"direct test: {TEST}. {description}. Evidence covers declaration-level "
            "semantic rules only; JavaScript exception construction and serialization remain host/runtime concerns."
        )
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["tests"] = [TEST]
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    package = progress["packages"]["semantic"]
    package["checkpoint"] = COMMIT
    package["scope_review"] += (
        " DOMException-derived declaration batch validates Serializable applicability, "
        "derived-name/constructor/message rules, and the pinned QuotaExceededError fragment; "
        "runtime creation and serialization remain outside semantic evidence."
    )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} semantic requirements at {COMMIT}")


if __name__ == "__main__":
    main()
