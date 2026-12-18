#!/usr/bin/env python3
"""Verify the checked-in generated binding metadata with the real generator.

This gate deliberately tests metadata generation, not browser behavior. It
regenerates koko-core's committed spa-core metadata in a temporary directory,
compares the result byte-for-byte, checks the generator's manual-review
predicate for every reviewed entry, and runs the existing generator tests.
"""

from __future__ import annotations

import hashlib
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
CORE = (ROOT.parent / "koko-core").resolve()
WEBIDL = CORE / "compatibility/reports/spa-core/webidl.json"
METADATA = CORE / "compatibility/reports/spa-core/bindings.json"
GENERATOR = CORE / "compatibility/cli.mjs"
TEST = CORE / "compatibility/tests/binding-metadata.test.mjs"
EXPECTED_MANUAL_REVIEW = 66


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def has_type_annotations(value: Any) -> bool:
    if isinstance(value, list):
        return any(has_type_annotations(item) for item in value)
    return bool(value) and (
        bool(value.get("extendedAttributes"))
        or any(has_type_annotations(child) for child in value.get("children", []))
    )


def requires_manual_review(binding: dict[str, Any]) -> bool:
    signatures = binding["signatures"]
    if len(signatures) > 1:
        return True
    for signature in signatures:
        if has_type_annotations(signature.get("typeAnnotations")):
            return True
        for argument in signature.get("arguments", []):
            if argument.get("variadic") or argument.get("extendedAttributes"):
                return True
            if has_type_annotations(argument.get("typeAnnotations")):
                return True
            if re.search(r"[<(]", argument.get("type", "")):
                return True
    return False


def run(command: list[str], cwd: Path = ROOT) -> str:
    result = subprocess.run(command, cwd=cwd, check=False, capture_output=True, text=True, encoding="utf-8", errors="replace")
    output = result.stdout + result.stderr
    if result.returncode:
        raise AssertionError(f"command failed ({result.returncode}): {' '.join(command)}\n{output[-4000:]}")
    return output


def main() -> int:
    node = shutil.which("node")
    if not node:
        raise AssertionError("node executable is required")
    for path in (WEBIDL, METADATA, GENERATOR, TEST):
        if not path.is_file():
            raise AssertionError(f"required generator artifact is missing: {path}")

    with tempfile.TemporaryDirectory(prefix="koko-idl-binding-metadata-") as directory:
        regenerated = Path(directory) / "bindings.json"
        generator_command = [node, str(GENERATOR), "binding-metadata", "--inventory", str(WEBIDL), "--output", str(regenerated)]
        generator_output = run(generator_command)
        if regenerated.read_bytes() != METADATA.read_bytes():
            raise AssertionError("binding metadata generator output differs from checked-in spa-core/bindings.json")
        test_output = run([node, "--test", str(TEST)])

    result = json.loads(METADATA.read_text(encoding="utf-8"))
    bindings = result.get("bindings", [])
    reviewed = [binding for binding in bindings if binding.get("requiresManualReview")]
    if len(reviewed) != EXPECTED_MANUAL_REVIEW:
        raise AssertionError(f"expected {EXPECTED_MANUAL_REVIEW} manual-review entries, found {len(reviewed)}")
    if any(not requires_manual_review(binding) for binding in reviewed):
        raise AssertionError("a manual-review flag is not justified by the generator predicate")
    if any(binding.get("requiresManualReview") != requires_manual_review(binding) for binding in bindings):
        raise AssertionError("generator manual-review predicate is inconsistent with generated metadata")
    keys = [(binding.get("interface"), binding.get("kind"), binding.get("name"), binding.get("static")) for binding in bindings]
    if len(keys) != len(set(keys)):
        raise AssertionError("generated metadata contains duplicate binding keys")

    print(json.dumps({
        "status": "PASS",
        "generator": "koko-core/compatibility/cli.mjs binding-metadata",
        "generator_output": generator_output.strip().splitlines()[-1:] ,
        "generator_test": "koko-core/compatibility/tests/binding-metadata.test.mjs",
        "generator_test_output": test_output.strip().splitlines()[-1:],
        "webidl_sha256": sha256(WEBIDL),
        "metadata_sha256": sha256(METADATA),
        "bindings": len(bindings),
        "manual_review_verified": len(reviewed),
        "byte_identical": True,
    }, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
