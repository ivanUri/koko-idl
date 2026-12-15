#!/usr/bin/env python3
"""Run the generated corpus covering every pinned WHATWG grammar alternative."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent
CASES = json.loads((ROOT / "grammar-alternative-cases.json").read_text(encoding="utf-8"))
SPEC = json.loads((ROOT / "spec-inventory.json").read_text(encoding="utf-8"))


def main() -> None:
    if shutil.which("zig") is None:
        raise SystemExit("zig is required; use the pinned Zig 0.17.1 toolchain from AGENTS.md")
    expected = sum(row["alternative_count"] for row in SPEC["groups"]["grammar"])
    if CASES["reference"]["commit"] != SPEC["source"]["commit"]:
        raise AssertionError("grammar corpus source pin does not match spec inventory")
    if CASES["counts"]["productions"] != len(SPEC["groups"]["grammar"]):
        raise AssertionError("grammar corpus production count does not match spec inventory")
    if CASES["counts"]["alternatives"] != expected or len(CASES["cases"]) != expected:
        raise AssertionError(f"grammar corpus count mismatch: expected {expected}")

    source = "\n".join(f"/* grammar:{case['id']} */\n{case['source']}" for case in CASES["cases"])
    with tempfile.TemporaryDirectory(prefix="koko-idl-grammar-") as temp:
        path = Path(temp) / "all-grammar-alternatives.idl"
        path.write_text(source, encoding="utf-8")
        result = subprocess.run(
            ["zig", "build", "run", "--", "parse", str(path)],
            cwd=ROOT.parent,
            capture_output=True,
            text=True,
        )
        if result.returncode:
            raise AssertionError(
                f"grammar alternative corpus failed: exit={result.returncode}\n"
                f"stdout={result.stdout}\nstderr={result.stderr}"
            )
    print(f"grammar alternative corpus passed: {expected} alternatives across {CASES['counts']['productions']} productions")


if __name__ == "__main__":
    main()
