#!/usr/bin/env python3
"""Read-only audit for the P1 koko-core parity matrix.

The parity matrix is intentionally separate from the P0 and P1 generated
ledgers.  This tool verifies the references and the ownership boundary without
building or importing koko-core.  It reports evidence from the checked-out
files; it never upgrades a parity row to VERIFIED.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import subprocess
import sys
from pathlib import Path, PureWindowsPath
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
P1 = ROOT / "conformance" / "p1"
DEFAULT_CORE_ROOT = ROOT.parent / "koko-core"
PROTECTED_PATHS = {
    "conformance/inventory.json",
    "conformance/implementation-map.json",
    "conformance/progress.json",
    "conformance/spec-inventory.json",
    "conformance/p1/inventory.json",
    "conformance/p1/implementation-map.json",
    "conformance/p1/progress.json",
    "conformance/p1/report.json",
}
CORE_PREFIXES = ("compatibility/", "src/core/", "WEBIDL_CORE_HANDOFF.md")
SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def load(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


def sha256(path: Path) -> str:
    # Line endings differ between Windows and Linux checkouts of the same commit.
    return hashlib.sha256(path.read_bytes().replace(b"\r\n", b"\n")).hexdigest()


def git(root: Path, *args: str) -> tuple[int, str]:
    result = subprocess.run(
        ["git", "-C", str(root), *args],
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        check=False,
    )
    return result.returncode, result.stdout.strip()


def git_value(root: Path, *args: str) -> str | None:
    code, output = git(root, *args)
    return output if code == 0 else None


def relative_path(value: str) -> Path | None:
    """Return a safe repository-relative path, rejecting traversal."""

    candidate = Path(value)
    # A drive or root in either path style escapes the repository on some host.
    if candidate.is_absolute() or PureWindowsPath(value).anchor or any(part == ".." for part in candidate.parts):
        return None
    return candidate


def anchor_lines(path: Path, anchor: str) -> list[int]:
    needle = anchor.casefold()
    return [
        number
        for number, line in enumerate(path.read_text(encoding="utf-8", errors="replace").splitlines(), 1)
        if needle in line.casefold()
    ]


def changed_paths() -> list[str]:
    code, output = git(ROOT, "status", "--porcelain=v1", "--untracked-files=all")
    if code != 0:
        return []
    paths: list[str] = []
    for line in output.splitlines():
        if len(line) < 4:
            continue
        value = line[3:]
        if " -> " in value:
            value = value.split(" -> ", 1)[1]
        paths.append(value.replace("\\", "/"))
    return paths


def audit(
    *,
    core_root: Path = DEFAULT_CORE_ROOT,
    parity_path: Path = P1 / "core-parity.json",
    sources_path: Path = P1 / "sources.json",
    baseline_path: Path = P1 / "baseline.lock.json",
) -> dict[str, Any]:
    errors: list[str] = []
    warnings: list[str] = []
    parity = load(parity_path)
    sources = load(sources_path)
    baseline = load(baseline_path)
    rows = parity.get("rows", [])

    core_commit = git_value(core_root, "rev-parse", "HEAD")
    core_dirty = git_value(core_root, "status", "--porcelain", "--untracked-files=all") or ""
    core_lock = parity.get("core_commit")
    source_lock = sources.get("koko-core", {}).get("commit")

    if not core_root.is_dir():
        errors.append(f"koko-core checkout is missing: {core_root}")
    if not SHA_RE.fullmatch(str(core_lock)):
        errors.append("core-parity.json has no full 40-character core_commit")
    if not SHA_RE.fullmatch(str(source_lock)):
        errors.append("sources.json has no full koko-core commit")
    if core_commit is None:
        errors.append("cannot read koko-core HEAD")
    elif core_commit != core_lock:
        errors.append(f"koko-core HEAD {core_commit} differs from parity lock {core_lock}")
    if source_lock != core_lock:
        errors.append("sources.json and core-parity.json disagree on koko-core commit")
    if core_dirty:
        errors.append("koko-core checkout is dirty; parity anchors are not reproducible")

    ids = [row.get("id") for row in rows]
    if len(ids) != len(set(ids)):
        errors.append("core parity contains duplicate row IDs")

    row_reports: list[dict[str, Any]] = []
    for row in rows:
        row_errors: list[str] = []
        references = row.get("koko_core", [])
        if not references:
            row_errors.append("row has no koko-core references")
        reference_reports: list[dict[str, Any]] = []
        for reference in references:
            path_value = reference.get("path")
            safe_path = relative_path(path_value) if isinstance(path_value, str) else None
            path_ok = bool(safe_path and any(
                str(safe_path).replace("\\", "/").startswith(prefix) for prefix in CORE_PREFIXES
            ))
            if not path_ok:
                row_errors.append(f"unsafe or out-of-bound core path: {path_value!r}")
            target = core_root / safe_path if safe_path else core_root / "__invalid__"
            exists = target.is_file()
            if path_ok and not exists:
                row_errors.append(f"missing core anchor file: {path_value}")
            anchor = reference.get("anchor")
            matches = anchor_lines(target, anchor) if exists and isinstance(anchor, str) and anchor else []
            if not isinstance(anchor, str) or not anchor.strip():
                row_errors.append(f"{path_value}: missing anchor text")
            elif exists and not matches:
                row_errors.append(f"{path_value}: anchor not found: {anchor!r}")
            source_id = reference.get("source_id")
            if source_id != "koko-core":
                row_errors.append(f"{path_value}: source_id must be koko-core")
            reference_reports.append({
                "source_id": source_id,
                "path": path_value,
                "anchor": anchor,
                "exists": exists,
                "anchor_lines": matches,
                "role": reference.get("role"),
            })
        row_reports.append({
            "id": row.get("id"),
            "declared_status": row.get("status"),
            "references": reference_reports,
            "valid": not row_errors,
            "errors": row_errors,
        })
        errors.extend(f"{row.get('id')}: {message}" for message in row_errors)

    protected_hashes: dict[str, dict[str, str | None]] = {}
    for name, expected in baseline.get("p0_baseline_sha256", {}).items():
        path = ROOT / "conformance" / name
        actual = sha256(path) if path.is_file() else None
        protected_hashes[name] = {"expected": expected, "actual": actual}
        if actual != expected:
            errors.append(f"P0 baseline changed or missing: {name}")

    modified_protected = sorted(set(changed_paths()) & PROTECTED_PATHS)
    if modified_protected:
        errors.append("protected inventory/report files changed: " + ", ".join(modified_protected))

    if not core_root.is_dir():
        warnings.append("core checks were limited because the sibling checkout is absent")

    valid_rows = sum(report["valid"] for report in row_reports)
    return {
        "schema_version": 1,
        "valid": not errors,
        "repository": {
            "idl_root": str(ROOT),
            "idl_commit": git_value(ROOT, "rev-parse", "HEAD"),
            "core_root": str(core_root),
            "core_commit": core_commit,
            "core_lock": core_lock,
            "core_dirty": bool(core_dirty),
        },
        "matrix": {
            "path": str(parity_path),
            "rows": len(rows),
            "valid_rows": valid_rows,
            "row_reports": row_reports,
        },
        "ownership": {
            "allowed_core_prefixes": list(CORE_PREFIXES),
            "protected_files": sorted(PROTECTED_PATHS),
            "modified_protected_files": modified_protected,
            "p0_hashes": protected_hashes,
        },
        "errors": errors,
        "warnings": warnings,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core-root", type=Path, default=DEFAULT_CORE_ROOT)
    parser.add_argument("--parity", type=Path, default=P1 / "core-parity.json")
    parser.add_argument("--sources", type=Path, default=P1 / "sources.json")
    parser.add_argument("--baseline", type=Path, default=P1 / "baseline.lock.json")
    parser.add_argument("--json", action="store_true", help="print the complete machine-readable report")
    parser.add_argument("--output", type=Path, help="write a new report file; existing files are rejected")
    args = parser.parse_args()
    result = audit(
        core_root=args.core_root.resolve(),
        parity_path=args.parity.resolve(),
        sources_path=args.sources.resolve(),
        baseline_path=args.baseline.resolve(),
    )
    encoded = json.dumps(result, indent=2, ensure_ascii=False, sort_keys=True) + "\n"
    if args.output:
        if args.output.exists():
            parser.error(f"refusing to overwrite existing report: {args.output}")
        args.output.parent.mkdir(parents=True, exist_ok=True)
        args.output.write_text(encoded, encoding="utf-8")
    if args.json or args.output:
        print(encoded, end="")
    else:
        state = "PASS" if result["valid"] else "FAIL"
        matrix = result["matrix"]
        print(f"core parity audit: {state}")
        print(f"rows: {matrix['valid_rows']}/{matrix['rows']} valid")
        print(f"core: {result['repository']['core_commit']} (locked {result['repository']['core_lock']})")
        if result["errors"]:
            print("errors:")
            for error in result["errors"]:
                print(f"  - {error}")
        if result["warnings"]:
            print("warnings:")
            for warning in result["warnings"]:
                print(f"  - {warning}")
    return 0 if result["valid"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
