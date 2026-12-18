#!/usr/bin/env python3
"""Run standalone P1 acceptance tests that are outside the root module.

These tests exercise the neutral compiler/host contracts directly.  They do
not claim JavaScript-engine or V8 conformance; those requirements remain
separate engine gates in the P1 inventory.
"""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess


ROOT = Path(__file__).resolve().parent.parent


def zig_executable() -> str:
    pinned = os.environ.get("KOKO_ZIG")
    if pinned and Path(pinned).is_file():
        return pinned
    zig = shutil.which("zig")
    if zig:
        return zig
    raise SystemExit("zig is required; use the pinned Zig 0.17.1 toolchain from AGENTS.md")


def run(zig: str, args: list[str]) -> None:
    cache = os.environ.get("ZIG_LOCAL_CACHE_DIR")
    command = [zig, *args]
    if cache:
        command.extend(["--cache-dir", cache])
    result = subprocess.run(command, cwd=ROOT, check=False, text=True)
    if result.returncode:
        raise SystemExit(result.returncode)


def main() -> int:
    zig = zig_executable()
    run(zig, ["test", "src/p1_runtime_memory_test.zig"])
    run(zig, [
        "test",
        "--dep",
        "koko_idl",
        "-Mroot=tests/p1_type_codegen.zig",
        "-Mkoko_idl=src/root.zig",
    ])
    print("P1 standalone acceptance tests passed: runtime/memory 72, type/codegen 5")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
