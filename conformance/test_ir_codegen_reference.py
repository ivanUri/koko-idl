#!/usr/bin/env python3
"""Run IR metadata and generated-contract compilation tests independently."""
from pathlib import Path
import shutil
import subprocess


ROOT = Path(__file__).resolve().parent.parent


def main() -> None:
    zig = shutil.which("zig")
    if zig is None:
        raise SystemExit("zig is required; use the pinned Zig 0.17.1 toolchain from AGENTS.md")
    for source in ("src/ir.zig", "src/codegen.zig"):
        result = subprocess.run([zig, "test", source], cwd=ROOT, check=False)
        if result.returncode:
            raise SystemExit(result.returncode)
    print("IR/codegen reference tests passed: metadata and generated Zig contract")


if __name__ == "__main__":
    main()
