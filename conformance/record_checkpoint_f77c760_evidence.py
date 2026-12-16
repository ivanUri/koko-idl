"""Record direct Gecko and stateful map/set evidence from the f77c760 batch."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "f77c760"
COMMAND = "py conformance/workflow.py test"
WHATWG_COMMIT = "99ebca57cfef5f0e751c4171e46bff011b52278d"


EVIDENCE: dict[str, tuple[str, str]] = {}


def add(requirements: list[str], test_id: str, description: str) -> None:
    for requirement in requirements:
        EVIDENCE[requirement] = (test_id, description)


gecko_ids = [
    "gecko.parser.test_argument_keywords.py",
    "gecko.parser.test_empty_enum.py",
    "gecko.parser.test_enum.py",
    "gecko.parser.test_interface_const_identifier_conflicts.py",
    "gecko.parser.test_interfacemixin.py",
    "gecko.parser.test_method.py",
    "gecko.parser.test_nullable_equivalency.py",
    "gecko.parser.test_typedef.py",
    "gecko.parser.test_typedef_identifier_conflict.py",
    "gecko.parser.test_union_any.py",
    "gecko.parser.test_variadic_callback.py",
    "gecko.parser.test_variadic_constraints.py",
    "gecko.parser.test_interface.py",
    "gecko.parser.test_attr.py",
    "gecko.parser.test_reflected_attribute.py",
    "gecko.parser.test_observableArray.py",
]
add(
    gecko_ids,
    "src/semantic.zig#gecko parser fixture matrix keeps independent diagnostics",
    "fixture-level accepted/rejected Gecko cases with explicit diagnostics",
)

map_methods = ["size", "keys", "values", "get", "has", "set", "delete", "clear"]
set_methods = ["size", "entries", "keys", "has", "add", "delete", "clear"]
runtime_test = (
    "src/runtime.zig#runtime WHATWG 99ebca57cfef5f0e751c4171e46bff011b52278d "
    "maplike #L13321 #L13373 #L13391 #L13410 #L13452 #L13475 #L13498 #L13528 #L13559 "
    "and setlike #L13594 #L13644 #L13663 #L13672 #L13714 #L13737 #L13766 #L13795 methods "
    "preserve observable results, order, receiver identity, callback arguments, and cleanup"
)
add(
    [f"binding.maplike.{method}" for method in map_methods]
    + [f"binding.setlike.{method}" for method in set_methods],
    runtime_test,
    "stateful maplike/setlike method result, ordering, receiver, callback and cleanup contracts",
)
add(
    [f"whatwg.sections.js-map-{method}" for method in map_methods]
    + [f"whatwg.sections.js-set-{method}" for method in set_methods],
    runtime_test,
    "pinned WHATWG maplike/setlike method algorithms",
)


def save(path: Path, value: object) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", dir=path.parent, delete=False) as handle:
        json.dump(value, handle, indent=2)
        handle.write("\n")
        temporary = Path(handle.name)
    os.replace(temporary, path)


def pin_binding_source(row: dict, kind: str) -> None:
    line = 13313 if kind == "maplike" else 13588
    fragment = "#idl-maplike" if kind == "maplike" else "#idl-setlike"
    row["source"] = {
        "url": f"https://github.com/whatwg/webidl/blob/{WHATWG_COMMIT}/index.bs#L{line}",
        "commit": WHATWG_COMMIT,
        "line": line,
    }


def runtime_implementation(method: str) -> list[str]:
    names = {
        "size": "keyedCollectionSize",
        "keys": "keyedCollectionIterator",
        "values": "keyedCollectionIterator",
        "entries": "keyedCollectionIterator",
        "get": "keyedCollectionGet",
        "has": "keyedCollectionHas",
        "set": "keyedCollectionSet",
        "add": "keyedCollectionAdd",
        "delete": "keyedCollectionDelete",
        "clear": "keyedCollectionClear",
    }
    return [f"src/runtime.zig:{names[method]}"]


def main() -> None:
    inventory_path = ROOT / "inventory.json"
    progress_path = ROOT / "progress.json"
    mapping_path = ROOT / "implementation-map.json"
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    progress = json.loads(progress_path.read_text(encoding="utf-8"))
    mapping = json.loads(mapping_path.read_text(encoding="utf-8"))
    entries = {entry["id"]: entry for entry in inventory["entries"]}

    for requirement, (test_id, description) in EVIDENCE.items():
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS" and row.get("commit") != COMMIT:
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        evidence = f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; direct test: {test_id}."
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": test_id, "result": "PASS", "evidence": evidence}]
        map_row = mapping["requirements"][requirement]
        if test_id not in map_row["tests"]:
            map_row["tests"].append(test_id)
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

        if requirement.startswith("binding."):
            kind, method = requirement.split(".")[1:]
            pin_binding_source(entries[requirement], kind)
            pin_binding_source(map_row, kind)
            entries[requirement]["implementation"] = runtime_implementation(method)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(EVIDENCE)} direct requirements at {COMMIT}")


if __name__ == "__main__":
    main()
