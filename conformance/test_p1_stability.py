#!/usr/bin/env python3
"""P1 release-readiness gates for deterministic, stress, and engine checks.

This file deliberately does not update the conformance ledger.  It reports
executable checks and keeps real JavaScript-engine differential testing
separate from the runtime-neutral Zig adapter tests.  A detected engine is not
evidence by itself: without a pinned Web IDL bridge the engine gate remains
BLOCKED.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from typing import Any, Callable

from test_stability_reference import (
    EXPECTED_STAGES,
    parse_benchmark,
    parse_summary,
    require_test_marker,
    run,
    run_generated_contract_matrix,
    run_reproducible_benchmark,
    zig_path,
)


ROOT = Path(__file__).resolve().parent.parent
STRESS_MODES = ("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall")
STRESS_CASES = (
    (
        "malformed",
        "deterministic malformed-input stress",
        "fuzz.test.deterministic malformed-input stress",
    ),
    (
        "mutation",
        "deterministic mutation corpus",
        "fuzz.test.deterministic mutation corpus",
    ),
)


def result(status: str, detail: str, **metrics: Any) -> dict[str, Any]:
    return {"status": status, "detail": detail, "metrics": metrics}


def run_stress_matrix(zig: Path) -> dict[str, Any]:
    summaries: dict[str, dict[str, int]] = {}
    for mode in STRESS_MODES:
        for name, test_filter, marker in STRESS_CASES:
            output = run(
                zig,
                [
                    "test",
                    "src/fuzz.zig",
                    "-O",
                    mode,
                    "--test-filter",
                    test_filter,
                ],
            )
            require_test_marker(output, marker)
            summaries[f"{mode}:{name}"] = parse_summary(output, name)

    debug_malformed = summaries["Debug:malformed"]
    debug_mutation = summaries["Debug:mutation"]
    for mode in STRESS_MODES[1:]:
        if summaries[f"{mode}:malformed"] != debug_malformed:
            raise AssertionError(f"malformed classification changed in {mode}")
        if summaries[f"{mode}:mutation"] != debug_mutation:
            raise AssertionError(f"mutation classification changed in {mode}")

    if debug_malformed["iterations"] < 2000 or debug_malformed["rejected"] == 0:
        raise AssertionError(f"malformed stress below gate: {debug_malformed}")
    if debug_mutation["cases"] < 256 or debug_mutation["rejected"] == 0:
        raise AssertionError(f"mutation stress below gate: {debug_mutation}")
    return {"modes": list(STRESS_MODES), "summaries": summaries}


def run_regression(zig: Path) -> dict[str, Any]:
    output = run(zig, ["build", "test"])
    if "malformed-stress" not in output or "mutation-corpus" not in output:
        # Zig is allowed to satisfy `build test` from its cache without
        # replaying test stdout. That is a successful build, but it is not
        # evidence for the stability summaries required by this gate. Re-run
        # the complete root suite with an isolated cache so the test process
        # executes and emits its deterministic stress markers.
        with tempfile.TemporaryDirectory(prefix="koko-idl-p1-regression-") as cache_dir:
            output = run(
                zig,
                ["test", "src/root.zig", "-O", "Debug", "--cache-dir", cache_dir],
            )
        if "malformed-stress" not in output or "mutation-corpus" not in output:
            raise AssertionError("full Zig regression did not emit stability summaries")
        return {"command": "zig build test + isolated zig test src/root.zig", "stability_summaries": True}
    return {"command": "zig build test", "stability_summaries": True}


def run_benchmark_gate(zig: Path) -> dict[str, Any]:
    first = run_reproducible_benchmark(zig)
    if set(first["stages"]) != EXPECTED_STAGES:
        raise AssertionError("benchmark stage inventory is incomplete")
    return {
        "schema": first["schema"],
        "iterations": first["iterations"],
        "samples": first["samples"],
        "stages": sorted(first["stages"]),
        "suite_checksum": first["suite_checksum"],
        "runs": 2,
    }


def run_binding_codegen_gate(zig: Path) -> dict[str, Any]:
    environment = os.environ.copy()
    environment["KOKO_ZIG"] = str(zig)
    result = subprocess.run(
        [sys.executable, str(ROOT / "conformance" / "test_binding_codegen.py")],
        cwd=ROOT,
        env=environment,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=180,
    )
    output = result.stdout + result.stderr
    if result.returncode:
        raise AssertionError(f"generated binding smoke failed ({result.returncode})\n{output[-4000:]}")
    if "binding codegen smoke passed" not in output:
        raise AssertionError("generated binding smoke did not emit its success marker")
    return {"command": "conformance/test_binding_codegen.py", "executed": True}


def run_external_corpus_gate(zig: Path) -> dict[str, Any]:
    """Replay the checked-in external corpus through the real CLI.

    This is deliberately separate from ``src/fuzz.zig``: each fixture is
    parsed, compiled, diagnosed and (for accepted inputs) generated in fresh
    CLI processes.  It proves bounded replay/cleanup determinism without
    pretending to be a JavaScript-engine or WPT result.
    """
    environment = os.environ.copy()
    environment["KOKO_ZIG"] = str(zig)
    completed = subprocess.run(
        [sys.executable, str(ROOT / "conformance" / "p1" / "replay_external_corpus.py")],
        cwd=ROOT,
        env=environment,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=600,
    )
    output = completed.stdout + completed.stderr
    if completed.returncode:
        raise AssertionError(f"external corpus replay failed ({completed.returncode})\n{output[-4000:]}")
    payload: Any = None
    decoder = json.JSONDecoder()
    for index, character in enumerate(output):
        if character not in "[{":
            continue
        try:
            payload, _ = decoder.raw_decode(output[index:])
            break
        except json.JSONDecodeError:
            continue
    if not isinstance(payload, dict) or payload.get("status") != "PASS":
        raise AssertionError(f"external corpus replay did not report PASS: {output[-4000:]}")
    modes = payload.get("modes")
    if not isinstance(modes, dict) or set(modes) != {"Debug", "ReleaseSafe"}:
        raise AssertionError(f"external corpus mode set is incomplete: {modes!r}")
    debug = modes["Debug"]
    safe = modes["ReleaseSafe"]
    if debug != safe or debug.get("cases") != 8 or debug.get("rejections") != 5:
        raise AssertionError(f"external corpus result is not stable: {modes!r}")
    return {
        "command": "conformance/p1/replay_external_corpus.py",
        "cases": debug["cases"],
        "rejections": debug["rejections"],
        "generated": debug["generated"],
        "cleanup_probes": debug["cleanup_probes"],
        "digest": debug["digest"],
        "modes": sorted(modes),
    }


def real_engine_status() -> dict[str, Any]:
    configured = os.environ.get("KOKO_REAL_ENGINE")
    candidates = [Path(configured)] if configured else []
    for name in ("node", "deno", "qjs", "quickjs", "js"):
        located = shutil.which(name)
        if located:
            candidates.append(Path(located))

    engine = next((candidate for candidate in candidates if candidate.is_file()), None)
    if engine is None:
        return result(
            "BLOCKED",
            "No supported real JavaScript engine was found; no differential PASS is claimed.",
        )

    version = subprocess.run(
        [str(engine), "--version"],
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    detected = (version.stdout + version.stderr).strip().splitlines()
    return result(
        "BLOCKED",
        "A JavaScript engine was detected, but this repository has no pinned Web IDL differential bridge; detection is not conformance evidence.",
        executable=str(engine),
        version=detected[-1] if detected else "unknown",
    )


def execute(operation: Callable[[], dict[str, Any]]) -> dict[str, Any]:
    try:
        return result("PASS", "executable gate passed", **operation())
    except (AssertionError, OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        return result("FAIL", str(error))


def main() -> int:
    checks: dict[str, dict[str, Any]] = {}
    try:
        zig = zig_path()
    except SystemExit as error:
        checks["zig_toolchain"] = result("BLOCKED", str(error))
        checks["real_engine_differential"] = real_engine_status()
        print(json.dumps({"schema": "koko-idl-p1-stability-v1", "checks": checks}, sort_keys=True))
        return 1

    checks["zig_toolchain"] = result("PASS", "pinned Zig toolchain is available", zig=str(zig), version="0.17.1")
    checks["stress_determinism"] = execute(lambda: run_stress_matrix(zig))
    checks["full_regression"] = execute(lambda: run_regression(zig))
    checks["generated_contracts"] = execute(lambda: run_generated_contract_matrix(zig))
    checks["generated_bindings"] = execute(lambda: run_binding_codegen_gate(zig))
    checks["external_corpus"] = execute(lambda: run_external_corpus_gate(zig))
    checks["benchmark_repeatability"] = execute(lambda: run_benchmark_gate(zig))
    checks["real_engine_differential"] = real_engine_status()

    failed = [name for name, check in checks.items() if check["status"] == "FAIL"]
    blocked = [name for name, check in checks.items() if check["status"] == "BLOCKED"]
    payload = {
        "schema": "koko-idl-p1-stability-v1",
        "checks": checks,
        "summary": {
            "failed": failed,
            "blocked": blocked,
            "passed": [name for name, check in checks.items() if check["status"] == "PASS"],
        },
    }
    print(json.dumps(payload, sort_keys=True))
    return 1 if failed else 0


if __name__ == "__main__":
    raise SystemExit(main())
