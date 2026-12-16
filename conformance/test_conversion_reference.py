#!/usr/bin/env python3
"""Run the runtime-neutral scalar conversion oracle tests independently."""
from pathlib import Path
import shutil
import subprocess


ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    zig = shutil.which("zig")
    if zig is None:
        raise SystemExit("zig is required; use the pinned Zig 0.17.1 toolchain from AGENTS.md")
    for source in ("src/conversion.zig", "src/strings.zig"):
        result = subprocess.run([zig, "test", source], cwd=ROOT, check=False)
        if result.returncode:
            raise SystemExit(result.returncode)
    print("scalar conversion reference tests passed: conversion and strings")


if __name__ == "__main__":
    main()
