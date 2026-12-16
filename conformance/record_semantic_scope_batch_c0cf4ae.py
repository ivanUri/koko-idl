"""Record the final directly tested Semantic scope anchors in this batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "c0cf4ae"
COMMAND = r'F:\koko-project\.tools\zig-x86_64-windows-0.17.1\zig.exe test src/semantic.zig --test-filter "whatwg semantic section behavior matrix"'
TEST = "src/semantic.zig#whatwg semantic section behavior matrix"
REQUIREMENTS = {
    "whatwg.sections.idl-names": "source-backed reserved-definition identifier rejection",
    "whatwg.sections.extensibility": "partial-interface and interface-mixin includes behavior",
    "whatwg.sections.priv-sec": "SecureContext and CrossOriginIsolated target validation",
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
    for requirement, description in REQUIREMENTS.items():
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        if progress["requirements"][requirement]["status"] == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = (
            f"Pinned WHATWG WebIDL commit 99ebca57cfef5f0e751c4171e46bff011b52278d; "
            f"targeted Zig 0.17.1 test passed at source commit {COMMIT}: {TEST}. "
            f"The labeled case directly covers {description}; it does not claim prose-only "
            "or JavaScript-engine method-step behavior."
        )
        entries[requirement].update(
            implementation_status="IMPLEMENTED",
            verification="PASS",
            review="SCOPE_ANCHOR",
            tests=[{"id": TEST, "result": "PASS", "evidence": evidence}],
        )
        mapping["requirements"][requirement]["implementation"] = [
            "src/semantic.zig:analyze",
            "src/semantic.zig:validateInterfaceDefinitionAttributes",
            "src/semantic.zig:validateConditionalAttributeTarget",
        ]
        mapping["requirements"][requirement]["review"] = "SCOPE_ANCHOR"
        if TEST not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    semantic = progress["packages"]["semantic"]
    semantic["checkpoint"] = COMMIT
    semantic["scope_review"] += (
        " Names, extensibility and privacy/security scope anchors now have "
        "labeled direct behavior cases; prose-only and AST-unsupported exception "
        "anchors remain unverified."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(REQUIREMENTS)} semantic scope requirements at {COMMIT}")


if __name__ == "__main__":
    main()
