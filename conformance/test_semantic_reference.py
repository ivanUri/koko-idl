#!/usr/bin/env python3
"""Run shared semantic rules against pinned-reference-derived cases."""
import json
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parent.parent
CASES = json.loads((ROOT / "conformance" / "semantic-reference-cases.json").read_text(encoding="utf-8"))


def run_cases(cases, expect_success):
    with tempfile.TemporaryDirectory(prefix="koko-idl-semantic-") as temp:
        for index, source in enumerate(cases):
            path = Path(temp) / f"case-{index}.idl"
            path.write_text(source, encoding="utf-8")
            result = subprocess.run(
                ["zig", "build", "run", "--", "validate", str(path)],
                cwd=ROOT,
                capture_output=True,
                text=True,
            )
            if (result.returncode == 0) != expect_success:
                raise AssertionError(
                    f"unexpected semantic result for case {index}: exit={result.returncode}\n"
                    f"source={source}\nstdout={result.stdout}\nstderr={result.stderr}"
                )


def main():
    if shutil.which("zig") is None:
        raise SystemExit("zig is required; use the pinned Zig 0.17.1 toolchain from AGENTS.md")
    run_cases(CASES["accepted"], True)
    run_cases(CASES["rejected"], False)
    print(f"semantic reference corpus passed: {len(CASES['accepted'])} accepted, {len(CASES['rejected'])} rejected")


if __name__ == "__main__":
    main()
