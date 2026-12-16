"""Record direct runtime-neutral object-boundary evidence for legacy methods."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "1df6dc8"
COMMAND = r"F:\koko-project\.tools\zig-x86_64-windows-0.17.1\zig.exe test src/runtime.zig"
TEST = "src/runtime.zig#runtime WHATWG legacy and observable internal methods reject primitive targets before host dispatch"
REQUIREMENTS = (
    "whatwg.algorithm_blocks.algorithm-line-14087",
    "whatwg.algorithm_blocks.algorithm-line-14182",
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
        f"Pinned Zig 0.17.1 targeted runtime test passed at source commit {COMMIT}: {TEST}. "
        "The generated internal-method boundary rejects primitive targets before any host callback "
        "is invoked; the test does not claim host-defined property synthesis, ordering, or engine behavior."
    )
    implementations = {
        REQUIREMENTS[0]: ["src/runtime.zig:legacyDefineOwnProperty", "src/runtime.zig:requireObject"],
        REQUIREMENTS[1]: ["src/runtime.zig:legacyOwnPropertyKeys", "src/runtime.zig:requireObject"],
    }
    for requirement in REQUIREMENTS:
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing conformance row: {requirement}")
        if progress["requirements"][requirement]["status"] == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        mapping["requirements"][requirement]["implementation"] = implementations[requirement]
        if TEST not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(TEST)
        progress["requirements"][requirement].update(
            status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence
        )

    inventory["audited_commit"] = COMMIT
    progress["packages"]["runtime"]["checkpoint"] = COMMIT
    progress["packages"]["runtime"]["scope_review"] += (
        " Primitive targets are rejected before legacy DefineOwnProperty and OwnPropertyKeys host dispatch; "
        "full engine-defined synthesis and ordering remain outside this adapter evidence."
    )
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(REQUIREMENTS)} internal-method boundary requirements at {COMMIT}")


if __name__ == "__main__":
    main()
