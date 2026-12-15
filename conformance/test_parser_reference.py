#!/usr/bin/env python3
"""Run the checked-in parser corpus against the built CLI.

The accepted/rejected cases were compared with the pinned WebIDL2.js parser;
this test intentionally keeps the reference as data so CI does not need Node
or network access.
"""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent
CASES = json.loads((ROOT / "conformance" / "parser-reference-cases.json").read_text(encoding="utf-8"))


def run_batch(cases, expect_success):
    with tempfile.TemporaryDirectory(prefix="koko-idl-reference-") as temp:
        for index, source in enumerate(cases):
            path = Path(temp) / f"case-{index}.idl"
            path.write_text(source, encoding="utf-8")
            action = "parse" if expect_success else "validate"
            result = subprocess.run(["zig", "build", "run", "--", action, str(path)], cwd=ROOT, capture_output=True, text=True)
            if (result.returncode == 0) != expect_success:
                raise AssertionError(
                    f"unexpected result for {'accepted' if expect_success else 'rejected'} corpus case {index}: "
                    f"exit={result.returncode}\nsource={source}\nstdout={result.stdout}\nstderr={result.stderr}"
                )


def main():
    if shutil.which("zig") is None:
        raise SystemExit("zig is required; use the pinned Zig 0.17.1 toolchain from AGENTS.md")
    run_batch(CASES["accepted"], True)
    for case in CASES["rejected"]:
        run_batch([case], False)
    print(f"parser reference corpus passed: {len(CASES['accepted'])} accepted, {len(CASES['rejected'])} rejected")


if __name__ == "__main__":
    main()
