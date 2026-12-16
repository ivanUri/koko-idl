"""Record one already-executed conformance batch in the reviewed ledgers.

This is intentionally data-only: it never runs the implementation or infers
PASS from symbol presence. The caller must provide the tested source commit
and exact independent test anchors for a batch that has already passed.
"""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "8484ea5"
COMMAND = "py conformance/workflow.py test"

EVIDENCE = {
    "whatwg.sections.idl-iterable": (
        "src/semantic.zig#enforce value and pair iterable indexed-property contracts",
        "value and pair iterable indexed-property contracts",
    ),
    "whatwg.sections.js-type-mapping": (
        "src/conversion.zig#general type mappings preserve identity and require explicit host capabilities",
        "unified type mapping and scalar/composite conversion contracts",
    ),
    "whatwg.algorithm_blocks.dictionary-to-js": (
        "src/composite.zig#dictionary and record conversion keep host property results alive through conversion",
        "dictionary property-result lifetime and cleanup",
    ),
    "whatwg.sections.js-operations": (
        "src/runtime.zig#runtime large batch callback and operation dispatch preserve exception identity",
        "operation dispatch, callability and exception identity",
    ),
    "whatwg.sections.js-platform-objects": (
        "src/runtime.zig#host boundary validates descriptor prototype promise and engine-only capabilities",
        "host-defined platform-object capability boundaries",
    ),
    "whatwg.sections.js-legacy-platform-objects": (
        "src/runtime.zig#runtime large batch unified legacy property dispatch preserves indexed and named boundaries",
        "unified indexed/named legacy property dispatch",
    ),
    "whatwg.sections.legacy-platform-object-set": (
        "src/runtime.zig#runtime large batch unified legacy property dispatch preserves indexed and named boundaries",
        "legacy set operation shape and boundaries",
    ),
    "whatwg.sections.legacy-platform-object-delete": (
        "src/runtime.zig#runtime large batch unified legacy property dispatch preserves indexed and named boundaries",
        "legacy delete operation shape and boundaries",
    ),
    "whatwg.sections.js-observable-arrays": (
        "src/runtime.zig#runtime large batch observable array traps validate shapes and clean malformed keys",
        "observable-array trap dispatch and cleanup",
    ),
    "whatwg.sections.js-invoking-callback-functions": (
        "src/runtime.zig#runtime large batch callback and operation dispatch preserve exception identity",
        "callback callability and exception identity",
    ),
}

for line, name in (
    (14416, "defineProperty"),
    (14453, "deleteProperty"),
    (14473, "get"),
    (14492, "getOwnPropertyDescriptor"),
    (14516, "has"),
    (14532, "ownKeys"),
    (14549, "preventExtensions"),
    (14558, "set"),
):
    EVIDENCE[f"whatwg.algorithm_blocks.algorithm-line-{line}"] = (
        "src/runtime.zig#runtime large batch observable array traps validate shapes and clean malformed keys",
        f"observable-array {name} trap",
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
    inventory = json.loads(inventory_path.read_text(encoding="utf-8"))
    progress = json.loads(progress_path.read_text(encoding="utf-8"))
    entries = {entry["id"]: entry for entry in inventory["entries"]}
    for requirement, (test_id, description) in EVIDENCE.items():
        entry = entries[requirement]
        entry["verification"] = "PASS"
        entry["tests"] = [{
            "id": test_id,
            "result": "PASS",
            "evidence": f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; direct test covers {description}.",
        }]
        row = progress["requirements"][requirement]
        row.update(
            status="PASS",
            command=COMMAND,
            commit=COMMIT,
            evidence=(
                f"Pinned Zig 0.17.1 full workflow passed at source commit {COMMIT}; "
                f"direct test: {test_id}."
            ),
        )
    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    print(f"recorded {len(EVIDENCE)} independently tested requirements at {COMMIT}")


if __name__ == "__main__":
    main()
