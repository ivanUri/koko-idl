"""Record direct behavior evidence for implemented Semantic section clusters."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "5104a34"
COMMAND = r'F:\koko-project\.tools\zig-x86_64-windows-0.17.1\zig.exe test src/semantic.zig --test-filter "whatwg semantic section behavior matrix"'
TEST = "src/semantic.zig#whatwg semantic section behavior matrix"
SECTIONS = (
    "idl-interfaces",
    "idl-interface-mixins",
    "using-mixins-and-partials",
    "idl-callback-interfaces",
    "idl-members",
    "idl-attributes",
    "idl-operations",
    "idl-tojson-operation",
    "idl-stringifiers",
    "idl-special-operations",
    "idl-indexed-properties",
    "idl-named-properties",
    "idl-static-attributes-and-operations",
    "idl-async-iterable-declaration",
    "idl-namespaces",
    "idl-dictionaries",
    "idl-enums",
    "idl-callback-functions",
    "idl-typedefs",
    "idl-types",
    "idl-extended-attributes",
    "ArrayBufferView",
    "BufferSource",
    "AllowSharedBufferSource",
    "Function",
    "VoidFunction",
    "referencing",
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
        f"Pinned WHATWG WebIDL commit 99ebca57cfef5f0e751c4171e46bff011b52278d; "
        f"targeted Zig 0.17.1 test passed at source commit {COMMIT}: {TEST}. "
        "The labeled matrix independently exercises declaration inheritance, mixins/includes, "
        "partials, callback interfaces/functions, member/attribute/operation rules, toJSON, "
        "stringifier and special/indexed/named/static operations, async iterables, namespaces, "
        "dictionaries, enums, typedefs, unions, extended attributes, buffer-source builtins, "
        "predefined Function/VoidFunction types and references."
    )
    for section in SECTIONS:
        requirement = f"whatwg.sections.{section}"
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        if progress["requirements"][requirement]["status"] == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement].update(
            implementation_status="IMPLEMENTED",
            verification="PASS",
            review="SCOPE_ANCHOR",
            tests=[{"id": TEST, "result": "PASS", "evidence": evidence}],
        )
        mapping["requirements"][requirement]["implementation"] = [
            "src/semantic.zig:analyze",
            "src/semantic.zig:validateType",
            "src/semantic.zig:validateMembers",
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
        " A labeled section behavior matrix now directly verifies 27 normative "
        "declaration/type/member clusters; prose-only sections, exception/DOMException "
        "definitions not represented by the current AST, and JavaScript method-step "
        "algorithms remain explicit."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(SECTIONS)} semantic section requirements at {COMMIT}")


if __name__ == "__main__":
    main()
