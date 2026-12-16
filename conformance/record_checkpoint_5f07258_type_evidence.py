"""Record the direct primitive and async-iterable semantic matrix evidence."""

from __future__ import annotations

import json
import os
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parent
COMMIT = "5f07258"
COMMAND = "zig test src/semantic.zig"
TEST = "src/semantic.zig#whatwg.types.idl-undefined boolean numeric strings object symbol and async-iterable-type matrix"
REQUIREMENTS = (
    "whatwg.types.idl-undefined",
    "whatwg.types.idl-boolean",
    "whatwg.types.idl-byte",
    "whatwg.types.idl-octet",
    "whatwg.types.idl-short",
    "whatwg.types.idl-unsigned-short",
    "whatwg.types.idl-long",
    "whatwg.types.idl-unsigned-long",
    "whatwg.types.idl-long-long",
    "whatwg.types.idl-unsigned-long-long",
    "whatwg.types.idl-float",
    "whatwg.types.idl-unrestricted-float",
    "whatwg.types.idl-double",
    "whatwg.types.idl-unrestricted-double",
    "whatwg.types.idl-DOMString",
    "whatwg.types.idl-ByteString",
    "whatwg.types.idl-USVString",
    "whatwg.types.idl-object",
    "whatwg.types.idl-symbol",
    "whatwg.types.idl-async-iterable-type",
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
    evidence = f"Direct targeted Zig 0.17.1 semantic test passed at source commit {COMMIT}: {TEST}."

    for requirement in REQUIREMENTS:
        if requirement not in entries or requirement not in mapping["requirements"]:
            raise RuntimeError(f"missing inventory or implementation-map row: {requirement}")
        row = progress["requirements"][requirement]
        if row.get("status") == "PASS":
            raise RuntimeError(f"refusing to overwrite existing PASS: {requirement}")
        entries[requirement]["verification"] = "PASS"
        entries[requirement]["tests"] = [{"id": TEST, "result": "PASS", "evidence": evidence}]
        if TEST not in mapping["requirements"][requirement]["tests"]:
            mapping["requirements"][requirement]["tests"].append(TEST)
        row.update(status="PASS", command=COMMAND, commit=COMMIT, evidence=evidence)

    inventory["audited_commit"] = COMMIT
    save(inventory_path, inventory)
    save(progress_path, progress)
    save(mapping_path, mapping)
    print(f"recorded {len(REQUIREMENTS)} direct requirements at {COMMIT}")


if __name__ == "__main__":
    main()
