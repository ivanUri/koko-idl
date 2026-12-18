#!/usr/bin/env python3
"""Replay an external P1 parser/semantic/compiler corpus in fresh processes.

The corpus is intentionally independent from ``src/fuzz.zig``.  Each fixture
is sent through the real CLI in Debug and ReleaseSafe builds.  The harness
checks parser classification, compiler/semantic classification, structured
diagnostics, generated-code output, post-failure cleanup probes, and a stable
digest.  It does not invoke a JavaScript engine and does not update any P1
ledger.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
CORPUS = Path(__file__).resolve().parent / "corpus"
PINNED_ZIG = ROOT.parent / ".tools" / "zig-x86_64-windows-0.17.1" / "zig.exe"


def zig_path() -> Path:
    configured = os.environ.get("KOKO_ZIG")
    candidates = [Path(configured)] if configured else []
    candidates.extend((PINNED_ZIG, Path(shutil.which("zig") or "")))
    for candidate in candidates:
        if candidate and candidate.is_file():
            version = subprocess.run(
                [str(candidate), "version"],
                cwd=ROOT,
                check=False,
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            if version.returncode == 0 and version.stdout.strip() == "0.17.1":
                return candidate.resolve()
    raise SystemExit(f"Zig 0.17.1 is required; expected {PINNED_ZIG}")


def process(command: list[str], cwd: Path, environment: dict[str, str], timeout: int) -> tuple[int, str]:
    result = subprocess.run(
        command,
        cwd=cwd,
        env=environment,
        check=False,
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )
    return result.returncode, result.stdout + result.stderr


def extract_json(output: str) -> Any:
    decoder = json.JSONDecoder()
    for index, character in enumerate(output):
        if character not in "[{":
            continue
        try:
            value, _ = decoder.raw_decode(output[index:])
        except json.JSONDecodeError:
            continue
        return value
    raise AssertionError(f"compiler did not emit JSON diagnostics: {output[-2000:]}")


def build_cli(zig: Path, mode: str, temp_root: Path, environment: dict[str, str], timeout: int) -> Path:
    prefix = temp_root / f"{mode}-prefix"
    cache = temp_root / f"{mode}-cache"
    code, output = process(
        [
            str(zig),
            "build",
            f"-Doptimize={mode}",
            "--prefix",
            str(prefix),
            "--cache-dir",
            str(cache),
        ],
        ROOT,
        environment,
        timeout,
    )
    if code:
        raise AssertionError(f"CLI build failed in {mode} ({code})\n{output[-4000:]}")
    executable = prefix / "bin" / ("koko-idl.exe" if os.name == "nt" else "koko-idl")
    if not executable.is_file():
        raise AssertionError(f"CLI build did not produce {executable}")
    return executable


def validate_diagnostics(value: Any, case_id: str) -> None:
    if not isinstance(value, list) or not value:
        raise AssertionError(f"{case_id}: rejected compilation has no structured diagnostics: {value!r}")
    for diagnostic in value:
        if not isinstance(diagnostic, dict):
            raise AssertionError(f"{case_id}: malformed diagnostic: {diagnostic!r}")
        required = {"severity", "code", "message", "offset", "line", "column"}
        if not required <= set(diagnostic):
            raise AssertionError(f"{case_id}: incomplete diagnostic: {diagnostic!r}")
        if not isinstance(diagnostic["line"], int) or diagnostic["line"] < 1:
            raise AssertionError(f"{case_id}: invalid diagnostic line: {diagnostic!r}")


def run_suite(executable: Path, manifest: dict[str, Any], mode: str, replay: int, temp_root: Path, environment: dict[str, str], timeout: int) -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    replay_root = temp_root / f"{mode}-replay-{replay}"
    replay_root.mkdir(parents=True, exist_ok=True)
    for case in manifest["cases"]:
        case_id = case["id"]
        source = CORPUS / case["file"]
        if not source.is_file():
            raise AssertionError(f"missing corpus fixture: {source}")

        parse_code, parse_output = process([str(executable), "parse", str(source)], ROOT, environment, timeout)
        parse_ok = parse_code == 0
        if parse_ok != (case["parse"] == "accept"):
            raise AssertionError(f"{mode}/{case_id}: parser result mismatch ({parse_code})\n{parse_output}")

        check_code, check_output = process([str(executable), "check", "--json", str(source)], ROOT, environment, timeout)
        compile_ok = check_code == 0
        if compile_ok != (case["compile"] == "accept"):
            raise AssertionError(f"{mode}/{case_id}: compiler result mismatch ({check_code})\n{check_output}")

        diagnostics: Any = None
        if compile_ok:
            diagnostics = extract_json(check_output)
            if not isinstance(diagnostics, dict) or diagnostics.get("valid") is not True:
                raise AssertionError(f"{mode}/{case_id}: accepted compilation did not report valid=true: {diagnostics!r}")
        else:
            diagnostics = extract_json(check_output)
            validate_diagnostics(diagnostics, case_id)

        generated_digest: str | None = None
        if case["generate"]:
            output_dir = replay_root / case_id
            output_dir.mkdir(parents=True, exist_ok=True)
            generate_code, generate_output = process(
                [str(executable), "generate", str(source), "generated.zig"],
                output_dir,
                environment,
                timeout,
            )
            generated = output_dir / "generated.zig"
            if generate_code or not generated.is_file():
                raise AssertionError(f"{mode}/{case_id}: generation failed ({generate_code})\n{generate_output}")
            generated_digest = hashlib.sha256(generated.read_bytes()).hexdigest()

        cleanup_probe: bool | None = None
        if not compile_ok:
            probe_code, probe_output = process(
                [str(executable), "check", "--json", str(CORPUS / "valid-interface.idl")],
                ROOT,
                environment,
                timeout,
            )
            cleanup_probe = probe_code == 0
            if not cleanup_probe:
                raise AssertionError(f"{mode}/{case_id}: valid probe failed after rejection\n{probe_output}")

        records.append(
            {
                "id": case_id,
                "parse_ok": parse_ok,
                "compile_ok": compile_ok,
                "diagnostics": diagnostics,
                "diagnostic_output": json.dumps(diagnostics, sort_keys=True, separators=(",", ":"), ensure_ascii=False),
                "generated_sha256": generated_digest,
                "cleanup_probe": cleanup_probe,
            }
        )
    return records


def canonical_digest(records: list[dict[str, Any]]) -> str:
    payload = json.dumps(records, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--timeout", type=int, default=180)
    args = parser.parse_args()

    manifest = json.loads((CORPUS / "manifest.json").read_text(encoding="utf-8"))
    if manifest.get("schema") != "koko-idl-p1-external-corpus-v1":
        raise SystemExit("unexpected external corpus schema")
    zig = zig_path()
    environment = os.environ.copy()
    environment["PATH"] = str(zig.parent) + os.pathsep + environment.get("PATH", "")

    with tempfile.TemporaryDirectory(prefix="koko-idl-p1-replay-") as temp:
        temp_root = Path(temp)
        mode_results: dict[str, dict[str, Any]] = {}
        mode_records: dict[str, list[dict[str, Any]]] = {}
        for mode in ("Debug", "ReleaseSafe"):
            executable = build_cli(zig, mode, temp_root, environment, args.timeout)
            first = run_suite(executable, manifest, mode, 1, temp_root, environment, args.timeout)
            second = run_suite(executable, manifest, mode, 2, temp_root, environment, args.timeout)
            first_digest = canonical_digest(first)
            second_digest = canonical_digest(second)
            if first_digest != second_digest:
                raise AssertionError(f"{mode}: replay digest changed: {first_digest} != {second_digest}")
            mode_records[mode] = first
            mode_results[mode] = {
                "cases": len(first),
                "digest": first_digest,
                "replay_digest": second_digest,
                "generated": sum(record["generated_sha256"] is not None for record in first),
                "rejections": sum(not record["compile_ok"] for record in first),
                "cleanup_probes": sum(record["cleanup_probe"] is True for record in first),
            }

        if mode_results["Debug"]["digest"] != mode_results["ReleaseSafe"]["digest"]:
            differences = []
            for debug, safe in zip(mode_records["Debug"], mode_records["ReleaseSafe"]):
                if debug != safe:
                    differences.append({"id": debug["id"], "debug": debug, "release_safe": safe})
            raise AssertionError(f"Debug and ReleaseSafe external corpus digests differ: {json.dumps(differences, sort_keys=True)}")

    print(json.dumps({"schema": manifest["schema"], "zig": "0.17.1", "modes": mode_results, "status": "PASS"}, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
