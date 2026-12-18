#!/usr/bin/env python3
"""Independent audit of the P1 Core Parity/Conformance blocked rows.

This is an evidence and contract validator, not a WPT runner.  It never treats
an exit code, a mock adapter, or an absent checkout as PASS.  The report uses a
small three-state vocabulary for this audit:

* PASS: the checked contract or lock is internally valid;
* FAIL: an observed lock, anchor, or result contract is inconsistent;
* BLOCKED: the contract is valid, but the pinned external source/engine is not
  available for execution in this repository.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
P1 = ROOT / "conformance" / "p1"
DEFAULT_CORE_ROOT = ROOT.parent / "koko-core"
TARGET_GROUPS = {"Core Parity", "Conformance"}
AUDIT_STATUSES = {"PASS", "FAIL", "BLOCKED"}
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
STATUS_ALIASES = {
    "PASS": "PASS",
    "PASSED": "PASS",
    "OK": "PASS",
    "FAIL": "FAIL",
    "FAILED": "FAIL",
    "BLOCKED": "BLOCKED",
    "NOT_RUN": "BLOCKED",
    "NOT-RUN": "BLOCKED",
    "UNSUPPORTED": "BLOCKED",
    "SKIP": "BLOCKED",
}


def load(path: Path) -> Any:
    return json.loads(path.read_text(encoding="utf-8"))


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


def safe_relative(value: Any) -> Path | None:
    if not isinstance(value, str) or not value:
        return None
    path = Path(value)
    if path.is_absolute() or any(part == ".." for part in path.parts):
        return None
    return path


def normalize_status(value: Any) -> str | None:
    """Normalize only explicitly known aliases; never infer PASS from silence."""

    if value is None:
        return None
    key = str(value).strip().upper().replace(" ", "_")
    return STATUS_ALIASES.get(key)


def validate_normalized_result(raw: Any) -> dict[str, Any]:
    """Validate one result record without executing an engine.

    A BLOCKED result must explain why it could not run.  PASS cannot carry a
    blocker/error, and unknown/richer engine statuses are rejected instead of
    being silently collapsed into one of the three audit states.
    """

    errors: list[str] = []
    if not isinstance(raw, dict):
        return {"status": "FAIL", "normalized": None, "errors": ["result is not an object"]}
    normalized = normalize_status(raw.get("status"))
    if normalized is None:
        errors.append(f"unknown status: {raw.get('status')!r}")
    has_error = raw.get("error") is not None or raw.get("failure") is not None
    has_blocker = any(raw.get(key) not in (None, "") for key in ("blocker", "blocked", "reason"))
    if normalized == "PASS" and (has_error or has_blocker):
        errors.append("PASS result cannot contain error or blocker evidence")
    if normalized == "BLOCKED" and not has_blocker:
        errors.append("BLOCKED result requires blocker/reason evidence")
    if normalized == "FAIL" and not (has_error or raw.get("subtests") or raw.get("failure")):
        errors.append("FAIL result requires failure, error, or subtest evidence")
    return {
        "status": normalized if not errors else "FAIL",
        "normalized": normalized,
        "errors": errors,
    }


def text_anchor_matches(target: Path, anchor: str) -> list[str]:
    """Find a literal anchor in a file or recursively in a small source tree."""

    needle = anchor.casefold()
    files = [target] if target.is_file() else sorted(
        path for path in target.rglob("*") if path.is_file() and ".git" not in path.parts
    )
    matches: list[str] = []
    for path in files:
        try:
            lines = path.read_text(encoding="utf-8", errors="replace").splitlines()
        except OSError:
            continue
        for line_number, line in enumerate(lines, 1):
            if needle in line.casefold():
                matches.append(f"{path.as_posix()}:{line_number}")
    return matches


def source_anchor_matches(target: Path, anchor: Any) -> list[str]:
    """Support the structured WPT-lock anchor without weakening source checks."""

    if not isinstance(anchor, str) or not anchor.strip():
        return []
    if anchor.casefold() == "wpt lock" and target.is_file():
        try:
            value = load(target)
        except (OSError, json.JSONDecodeError):
            return []
        if isinstance(value, dict) and isinstance(value.get("wptCommit"), str) and isinstance(value.get("wptTree"), str):
            return [f"{target.as_posix()}:wptCommit", f"{target.as_posix()}:wptTree"]
        return []
    return text_anchor_matches(target, anchor)


def audit_wpt_lock(core_root: Path, sources: dict[str, Any]) -> dict[str, Any]:
    manifest_path = core_root / "compatibility" / "wpt" / "webidl-smoke.json"
    errors: list[str] = []
    blockers: list[str] = []
    if not manifest_path.is_file():
        return {"status": "FAIL", "manifest": str(manifest_path), "errors": ["WPT smoke manifest is missing"], "blockers": []}
    try:
        manifest = load(manifest_path)
    except (OSError, json.JSONDecodeError) as error:
        return {"status": "FAIL", "manifest": str(manifest_path), "errors": [f"invalid WPT manifest: {error}"], "blockers": []}

    source = sources.get("wpt", {})
    expected_commit = source.get("commit")
    expected_tree = str(source.get("content_lock", "")).removeprefix("git-tree-sha1:")
    actual_commit = manifest.get("wptCommit")
    actual_tree = manifest.get("wptTree")
    if not SHA_RE.fullmatch(str(expected_commit)) or actual_commit != expected_commit:
        errors.append("WPT commit differs from the pinned sources.json commit")
    if not SHA_RE.fullmatch(expected_tree) or actual_tree != expected_tree:
        errors.append("WPT tree differs from the pinned sources.json content_lock")
    ids = manifest.get("ids")
    if not isinstance(ids, list) or not ids or any(not isinstance(item, str) or not item.startswith("/") for item in ids):
        errors.append("WPT manifest ids must be a non-empty list of rooted paths")
    elif len(ids) != len(set(ids)):
        errors.append("WPT manifest contains duplicate test ids")

    wpt_root = core_root / "compatibility" / "upstream" / "wpt"
    checkout = {"path": str(wpt_root), "available": wpt_root.is_dir()}
    if not wpt_root.is_dir():
        blockers.append("pinned WPT checkout is absent; no WPT source or engine result can be verified")
    else:
        head = git_value(wpt_root, "rev-parse", "HEAD")
        tree = git_value(wpt_root, "rev-parse", "HEAD^{tree}")
        dirty = git_value(wpt_root, "status", "--porcelain", "--untracked-files=all") or ""
        checkout.update({"head": head, "tree": tree, "dirty": bool(dirty)})
        if head != actual_commit or tree != actual_tree:
            errors.append("WPT checkout does not match the manifest commit/tree lock")
        if dirty:
            errors.append("WPT checkout is dirty")
        if not errors:
            for test_id in ids:
                if not (wpt_root / test_id.lstrip("/")).exists():
                    errors.append(f"WPT source is missing: {test_id}")

    status = "FAIL" if errors else "BLOCKED" if blockers else "PASS"
    return {
        "status": status,
        "manifest": str(manifest_path),
        "lock": {"commit": actual_commit, "tree": actual_tree, "expected_commit": expected_commit, "expected_tree": expected_tree, "ids": len(ids) if isinstance(ids, list) else 0},
        "checkout": checkout,
        "errors": errors,
        "blockers": blockers,
    }


def audit_source_anchors(rows: list[dict[str, Any]], core_root: Path, wpt_root: Path) -> dict[str, Any]:
    errors: list[str] = []
    blockers: list[str] = []
    reports: list[dict[str, Any]] = []
    for row in rows:
        for source in row.get("source", []):
            source_id = source.get("source_id")
            relative = safe_relative(source.get("path"))
            if relative is None:
                errors.append(f"{row.get('id')}: unsafe source path {source.get('path')!r}")
                reports.append({"row": row.get("id"), "source_id": source_id, "path": source.get("path"), "status": "FAIL", "matches": []})
                continue
            if source_id == "koko-core":
                base = core_root
            elif source_id == "wpt":
                base = wpt_root
                if not wpt_root.is_dir():
                    blockers.append(f"{row.get('id')}: WPT source unavailable: {source.get('path')}")
                    reports.append({"row": row.get("id"), "source_id": source_id, "path": source.get("path"), "status": "BLOCKED", "matches": []})
                    continue
            else:
                errors.append(f"{row.get('id')}: unsupported audit source {source_id!r}")
                continue
            target = base / relative
            if not target.exists():
                errors.append(f"{row.get('id')}: source path missing: {source_id}:{relative.as_posix()}")
                reports.append({"row": row.get("id"), "source_id": source_id, "path": source.get("path"), "status": "FAIL", "matches": []})
                continue
            matches = source_anchor_matches(target, source.get("anchor"))
            state = "PASS" if matches else "FAIL"
            if not matches:
                errors.append(f"{row.get('id')}: source anchor missing: {source_id}:{relative.as_posix()}#{source.get('anchor')}")
            reports.append({"row": row.get("id"), "source_id": source_id, "path": source.get("path"), "anchor": source.get("anchor"), "status": state, "matches": matches[:20]})
    status = "FAIL" if errors else "BLOCKED" if blockers else "PASS"
    return {"status": status, "reports": reports, "errors": errors, "blockers": blockers}


def audit(
    *,
    core_root: Path = DEFAULT_CORE_ROOT,
    inventory_path: Path = P1 / "inventory.json",
    sources_path: Path = P1 / "sources.json",
) -> dict[str, Any]:
    errors: list[str] = []
    blockers: list[str] = []
    inventory = load(inventory_path)
    sources = load(sources_path)
    rows = [row for row in inventory.get("entries", []) if row.get("group") in TARGET_GROUPS]
    blocked_rows = [row for row in rows if row.get("status") == "BLOCKED"]
    row_reports: list[dict[str, Any]] = []
    for row in rows:
        row_errors: list[str] = []
        if row.get("status") == "BLOCKED":
            normalized = validate_normalized_result({"status": row.get("status"), "blocker": row.get("blocker")})
            if row.get("verification") != "BLOCKED":
                row_errors.append("BLOCKED row must have verification=BLOCKED")
            if row.get("implementation_status") != "BLOCKED":
                row_errors.append("BLOCKED row must have implementation_status=BLOCKED")
            if not row.get("blocker"):
                row_errors.append("BLOCKED row must explain its blocker")
            if row.get("test_evidence"):
                row_errors.append("BLOCKED row cannot carry PASS test evidence")
            if normalized["errors"]:
                row_errors.extend(normalized["errors"])
        elif row.get("status") == "VERIFIED" and row.get("verification") != "PASS":
            row_errors.append("VERIFIED row must have verification=PASS")
        elif row.get("status") not in {"VERIFIED", "PASS", "FAIL", "BLOCKED"}:
            row_errors.append(f"unsupported inventory status: {row.get('status')!r}")
        if row_errors:
            errors.extend(f"{row.get('id')}: {message}" for message in row_errors)
        row_reports.append({"id": row.get("id"), "group": row.get("group"), "status": row.get("status"), "valid": not row_errors, "errors": row_errors})

    normalization = {"status": "FAIL" if errors else "PASS", "blocked_rows": [row.get("id") for row in blocked_rows], "rows": row_reports, "errors": list(errors)}
    wpt_lock = audit_wpt_lock(core_root, sources)
    wpt_root = core_root / "compatibility" / "upstream" / "wpt"
    anchors = audit_source_anchors(blocked_rows, core_root, wpt_root)
    errors.extend(wpt_lock["errors"])
    errors.extend(anchors["errors"])
    blockers.extend(wpt_lock["blockers"])
    blockers.extend(anchors["blockers"])
    status = "FAIL" if errors else "BLOCKED" if blockers else "PASS"
    return {
        "schema_version": 1,
        "status": status,
        "scope": {"groups": sorted(TARGET_GROUPS), "rows": len(rows), "blocked_rows": len(blocked_rows)},
        "normalization": normalization,
        "wpt_lock": wpt_lock,
        "source_anchors": anchors,
        "errors": errors,
        "blockers": blockers,
        "engine_execution": {"performed": False, "reason": "This validator never runs or emulates a JavaScript engine."},
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--core-root", type=Path, default=DEFAULT_CORE_ROOT)
    parser.add_argument("--inventory", type=Path, default=P1 / "inventory.json")
    parser.add_argument("--sources", type=Path, default=P1 / "sources.json")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    result = audit(core_root=args.core_root.resolve(), inventory_path=args.inventory.resolve(), sources_path=args.sources.resolve())
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False, sort_keys=True))
    else:
        print(f"blocked conformance audit: {result['status']}")
        print(f"rows: {result['scope']['blocked_rows']} BLOCKED / {result['scope']['rows']} audited")
        for blocker in result["blockers"]:
            print(f"  BLOCKED: {blocker}")
        for error in result["errors"]:
            print(f"  FAIL: {error}")
    return {"PASS": 0, "FAIL": 1, "BLOCKED": 2}[result["status"]]


if __name__ == "__main__":
    raise SystemExit(main())
