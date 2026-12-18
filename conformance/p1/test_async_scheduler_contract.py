#!/usr/bin/env python3
"""Run the standalone async scheduler contract harness.

The Zig harness verifies only runtime-neutral cancellation, thread-affinity,
and settlement-ordering contracts. The runner requires an explicit BLOCKED
engine-bound marker; it never converts the absence of a JavaScript engine into
conformance evidence and never writes the P1 ledgers.
"""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
HARNESS = ROOT / "tests" / "async_scheduler_contract.zig"
PINNED_ZIG = ROOT.parent / ".tools" / "zig-x86_64-windows-0.17.1" / "zig.exe"


def zig_path() -> Path:
    configured = os.environ.get("KOKO_ZIG")
    candidates = [Path(configured)] if configured else []
    candidates.extend((PINNED_ZIG, Path(shutil.which("zig") or "")))
    for candidate in candidates:
        if candidate.is_file():
            version = subprocess.run(
                [str(candidate), "version"],
                check=False,
                capture_output=True,
                text=True,
            )
            if version.returncode == 0 and version.stdout.strip() == "0.17.1":
                return candidate.resolve()
    raise SystemExit("Zig 0.17.1 is required; set KOKO_ZIG")


def run_mode(zig: Path, mode: str) -> str:
    if not HARNESS.is_file():
        raise AssertionError(f"harness is missing: {HARNESS}")
    with tempfile.TemporaryDirectory(prefix="koko-idl-async-contract-") as cache:
        command = [
            str(zig),
            "test",
            "--dep",
            "koko_runtime",
            "-Mroot=tests/async_scheduler_contract.zig",
            "-Mkoko_runtime=src/runtime.zig",
            "-O",
            mode,
            "--cache-dir",
            cache,
        ]
        result = subprocess.run(
            command,
            cwd=ROOT,
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=120,
        )
        output = result.stdout + result.stderr
        if result.returncode:
            raise AssertionError(f"{mode} harness failed ({result.returncode})\n{output[-4000:]}")
        if "All 4 tests passed." not in output:
            raise AssertionError(f"{mode} harness did not run all four tests\n{output[-4000:]}")
        if output.count("BLOCKED engine-bound:") != 1:
            raise AssertionError(f"{mode} engine-bound boundary marker missing or duplicated")
        return output


def main() -> int:
    zig = zig_path()
    for mode in ("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall"):
        run_mode(zig, mode)
    print(
        "async scheduler contract passed: "
        "neutral_tests=3 modes=Debug,ReleaseSafe,ReleaseFast,ReleaseSmall engine_bound=BLOCKED"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
