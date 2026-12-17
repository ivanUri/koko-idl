#!/usr/bin/env python3
"""Run the stability gates independently from the Zig implementation tests.

This harness deliberately treats the Zig tests and benchmark as external
processes.  It verifies the real exit status, runs the same failure-sensitive
cases in two optimization modes, and repeats the benchmark to check that its
semantic checksums are reproducible.  Timing values are observed, but are not
used as a correctness oracle because scheduler noise is expected.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile


ROOT = Path(__file__).resolve().parent.parent
PINNED_ZIG = ROOT.parent / ".tools" / "zig-x86_64-windows-0.17.1" / "zig.exe"
EXPECTED_STAGES = {
    "parse",
    "semantic",
    "conversion",
    "ir_lower",
    "codegen",
    "runtime_adapter_dispatch",
}
GENERATED_FIXTURES = (
    ROOT / "examples" / "calculator.idl",
    ROOT / "examples" / "web-platform.idl",
    ROOT / "examples" / "web-platform-full.idl",
)
GENERATED_MODES = ("Debug", "ReleaseSafe", "ReleaseFast", "ReleaseSmall")
SUMMARY_PATTERNS = {
    "malformed": re.compile(
        r"malformed-stress iterations=(?P<iterations>\d+) "
        r"accepted=(?P<accepted>\d+) rejected=(?P<rejected>\d+) "
        r"digest=(?P<digest>\d+)"
    ),
    "mutation": re.compile(
        r"mutation-corpus cases=(?P<cases>\d+) "
        r"accepted=(?P<accepted>\d+) rejected=(?P<rejected>\d+) "
        r"digest=(?P<digest>\d+)"
    ),
}


def zig_path() -> Path:
    configured = os.environ.get("KOKO_ZIG")
    candidates = [Path(configured)] if configured else []
    candidates.extend((PINNED_ZIG, Path(shutil.which("zig") or "")))
    for candidate in candidates:
        if candidate and candidate.is_file():
            version = subprocess.run(
                [str(candidate), "version"],
                check=False,
                capture_output=True,
                text=True,
            )
            if version.returncode == 0 and version.stdout.strip() == "0.17.1":
                return candidate.resolve()
    raise SystemExit(
        "Zig 0.17.1 is required; set KOKO_ZIG or install "
        f"{PINNED_ZIG}"
    )


def run(zig: Path, args: list[str], timeout: int = 180) -> str:
    environment = os.environ.copy()
    environment["PATH"] = str(zig.parent) + os.pathsep + environment.get("PATH", "")
    result = subprocess.run(
        [str(zig), *args],
        cwd=ROOT,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        env=environment,
        timeout=timeout,
    )
    output = result.stdout + result.stderr
    if result.returncode:
        tail = output[-4000:]
        raise AssertionError(
            f"command failed ({result.returncode}): {args}\n{tail}"
        )
    return output


def parse_summary(output: str, name: str) -> dict[str, int]:
    match = SUMMARY_PATTERNS[name].search(output)
    if match is None:
        raise AssertionError(f"missing {name} stability summary in Zig output")
    summary = {key: int(value) for key, value in match.groupdict().items()}
    if name == "malformed":
        if summary["iterations"] < 1000 or summary["rejected"] == 0:
            raise AssertionError(f"malformed stress was too small: {summary}")
    else:
        if summary["cases"] < 128 or summary["rejected"] == 0:
            raise AssertionError(f"mutation corpus was too small: {summary}")
    return summary


def require_test_marker(output: str, marker: str) -> None:
    if marker not in output:
        raise AssertionError(f"requested Zig test did not run: {marker}")


def run_failure_sensitive_matrix(zig: Path) -> tuple[dict[str, int], dict[str, int]]:
    modes = ("Debug", "ReleaseSafe")
    summaries: dict[str, dict[str, int]] = {}
    for mode in modes:
        stress = run(
            zig,
            [
                "test",
                "src/fuzz.zig",
                "-O",
                mode,
                "--test-filter",
                "deterministic malformed-input stress",
            ],
        )
        require_test_marker(output=stress, marker="fuzz.test.deterministic malformed-input stress")
        summaries[f"{mode}:malformed"] = parse_summary(stress, "malformed")

        mutation = run(
            zig,
            [
                "test",
                "src/fuzz.zig",
                "-O",
                mode,
                "--test-filter",
                "deterministic mutation corpus",
            ],
        )
        require_test_marker(output=mutation, marker="fuzz.test.deterministic mutation corpus")
        summaries[f"{mode}:mutation"] = parse_summary(mutation, "mutation")

        for test_filter, marker in (
            (
                "fuzz lexer parser and semantic analyzer",
                "fuzz.test.fuzz lexer parser and semantic analyzer",
            ),
            (
                "full compiler pipeline releases allocations",
                "fuzz.test.full compiler pipeline releases allocations",
            ),
            (
                "reference differential matrix",
                "fuzz.test.reference differential matrix",
            ),
        ):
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
            require_test_marker(output=output, marker=marker)

    if summaries["Debug:malformed"] != summaries["ReleaseSafe:malformed"]:
        raise AssertionError("malformed stress classification changed by optimization")
    if summaries["Debug:mutation"] != summaries["ReleaseSafe:mutation"]:
        raise AssertionError("mutation classification changed by optimization")
    return summaries["Debug:malformed"], summaries["Debug:mutation"]


def parse_benchmark(output: str) -> dict:
    for line in reversed(output.splitlines()):
        candidate = line.strip()
        if candidate.startswith("{") and '"schema"' in candidate:
            return json.loads(candidate)
    raise AssertionError("benchmark did not emit a JSON result")


def run_reproducible_benchmark(zig: Path) -> dict:
    first = parse_benchmark(run(zig, ["build", "bench", "-Doptimize=ReleaseFast"]))
    second = parse_benchmark(run(zig, ["build", "bench", "-Doptimize=ReleaseFast"]))
    for key, expected in (("schema", "koko-idl-stability-v2"), ("zig", "0.17.1")):
        if first.get(key) != expected or second.get(key) != expected:
            raise AssertionError(f"benchmark {key} mismatch: first={first.get(key)!r} second={second.get(key)!r}")
    for key, expected in (("iterations", 1000), ("samples", 7)):
        if first.get(key) != expected or second.get(key) != expected:
            raise AssertionError(f"benchmark workload mismatch for {key}: first={first.get(key)!r} second={second.get(key)!r}")
    for key in ("input_bytes", "input_checksum", "suite_checksum"):
        if not isinstance(first.get(key), int) or first[key] < 0:
            raise AssertionError(f"invalid benchmark {key}: {first.get(key)!r}")
        if first.get(key) != second.get(key):
            raise AssertionError(f"benchmark {key} changed between runs")
    if set(first.get("stages", {})) != EXPECTED_STAGES or set(second.get("stages", {})) != EXPECTED_STAGES:
        raise AssertionError("benchmark stage set changed or is incomplete")
    for stage in EXPECTED_STAGES:
        if stage not in first["stages"] or stage not in second["stages"]:
            raise AssertionError(f"benchmark missing stage: {stage}")
        first_stage = first["stages"][stage]
        second_stage = second["stages"][stage]
        for key in (
            "median_elapsed_ns",
            "median_ns_per_iteration",
            "min_elapsed_ns",
            "max_elapsed_ns",
            "checksum",
        ):
            if not isinstance(first_stage.get(key), int) or first_stage[key] < 0:
                raise AssertionError(f"invalid {stage}.{key}: {first_stage.get(key)}")
        if first_stage["checksum"] != second_stage["checksum"]:
            raise AssertionError(f"{stage} checksum changed between benchmark runs")
        if first_stage["min_elapsed_ns"] > first_stage["max_elapsed_ns"]:
            raise AssertionError(f"invalid timing range for {stage}")
    return first


def run_generated_contract_matrix(zig: Path) -> dict[str, int]:
    """Validate deterministic generated Zig across the supported build modes.

    Generation is repeated before compilation so a successful compile cannot
    hide nondeterministic output.  The generated source is then formatted and
    compiled as a standalone Zig test in every optimization mode supported by
    the release workflow.
    """

    generated_files = 0
    compiled_variants = 0
    with tempfile.TemporaryDirectory(prefix="koko-idl-generated-") as temp:
        temp_root = Path(temp)
        for source in GENERATED_FIXTURES:
            if not source.is_file():
                raise AssertionError(f"generated-code fixture is missing: {source}")
            stem = source.stem
            first = temp_root / f"{stem}.first.zig"
            second = temp_root / f"{stem}.second.zig"
            for output in (first, second):
                run(zig, ["build", "run", "--", "generate", str(source), str(output)])
            if first.read_bytes() != second.read_bytes():
                raise AssertionError(f"generated Zig is not deterministic for {source}")
            # The generator preserves source metadata as comments, and Zig's
            # formatter may normalize comment indentation.  Validate that the
            # artifact is format-able, then enforce the normalized result.
            run(zig, ["fmt", str(first)])
            run(zig, ["fmt", "--check", str(first)])
            generated_files += 1
            for mode in GENERATED_MODES:
                run(zig, ["test", str(first), "-O", mode])
                compiled_variants += 1
    return {"fixtures": generated_files, "compiled_variants": compiled_variants}


def main() -> None:
    zig = zig_path()
    malformed, mutation = run_failure_sensitive_matrix(zig)
    generated = run_generated_contract_matrix(zig)
    benchmark = run_reproducible_benchmark(zig)
    print(
        "stability reference checks passed: "
        f"zig={zig} platform={sys.platform}/{os.name} "
        f"matrix=Debug,ReleaseSafe "
        f"malformed={malformed['iterations']} "
        f"mutation={mutation['cases']} "
        f"generated={generated['fixtures']} "
        f"generated_variants={generated['compiled_variants']} "
        f"benchmark_runs=2 stages={len(benchmark['stages'])}"
    )


if __name__ == "__main__":
    try:
        main()
    except (AssertionError, OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        print(str(error), file=sys.stderr)
        raise SystemExit(1)
