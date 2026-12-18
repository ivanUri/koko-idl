#!/usr/bin/env python3
"""Extract a deterministic, source-derived P2 integration inventory.

The inventory is intentionally an observation ledger.  It does not contain a
hand-authored denominator: every entry comes from a tracked source file, a
checked-in WebIDL/report artifact, or a checked-in test/benchmark surface in
the current koko-idl or koko-core checkout.
"""

from __future__ import annotations

import argparse
from bisect import bisect_right
import hashlib
import json
import re
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Iterable


P2_ROOT = Path(__file__).resolve().parent
REPO = P2_ROOT.parents[1]
CORE = (REPO.parent / "koko-core").resolve()
SCHEMA_VERSION = 1

GROUPS = {
    "01": "P2.01: Inventory & Conformance Infrastructure",
    "02": "P2.02: Compiler Integration",
    "03": "P2.03: Binding Migration",
    "04": "P2.04: V8 Runtime Integration",
    "05": "P2.05: Automated Web API Binding Generation",
    "06": "P2.06: Browser Compatibility & Differential Testing",
    "07": "P2.07: Performance & Resource Optimization",
    "08": "P2.08: Stability & Release Readiness",
}
ALLOWED_STATUS = {"MISSING", "STUB", "PARTIAL", "IMPLEMENTED", "FAILED", "VERIFIED", "BLOCKED", "NOT_APPLICABLE"}
ID_RE = re.compile(r"^P2-(0[1-8])-[0-9a-f]{12}$")

PACKAGE_DEFS = [
    ("p2_01_inventory", [], "01", "conformance", "Keep the discovered source and comparison ledger complete and reproducible."),
    ("p2_02_compiler", ["p2_01_inventory"], "02", "compiler", "Integrate canonical WebIDL compiler inputs, IR, diagnostics and build dependencies."),
    ("p2_03_migration", ["p2_01_inventory", "p2_02_compiler"], "03", "binding migration", "Classify existing native/manual surfaces and gate migration and rollback."),
    ("p2_04_v8_runtime", ["p2_01_inventory", "p2_03_migration"], "04", "runtime integration", "Track the V8/native boundary, identity, ownership, realms and async behavior."),
    ("p2_05_codegen", ["p2_02_compiler", "p2_03_migration"], "05", "code generation", "Track generated binding declarations and native implementation prerequisites."),
    ("p2_06_browser_compat", ["p2_01_inventory", "p2_03_migration", "p2_04_v8_runtime"], "06", "compatibility", "Track differential, compatibility and real-engine verification surfaces."),
    ("p2_07_performance", ["p2_02_compiler", "p2_03_migration", "p2_04_v8_runtime"], "07", "performance", "Track build, dispatch, allocation, memory and benchmark surfaces."),
    ("p2_08_release", ["p2_01_inventory", "p2_02_compiler", "p2_03_migration", "p2_04_v8_runtime", "p2_06_browser_compat", "p2_07_performance"], "08", "release", "Keep deterministic validation, CI and release evidence honest."),
]

SOURCE_SCOPES = {
    "koko-idl": (REPO, ("src/", "tests/", "conformance/", "compatibility/", "build.zig", "build.zig.zon", ".github/workflows/")),
    "koko-core": (CORE, ("src/core/", "src/runtime/", "compatibility/", "tests/", "bench/", "scripts/", "build.zig", "build.zig.zon", ".github/workflows/")),
}

SURFACE_RULES = [
    ("type-conversion", "02", re.compile(r"WebIDL|DOMString|USVString|ByteString|conversion|coerc", re.I)),
    ("runtime-adapter", "04", re.compile(r"Adapter|bridge|Caller|Env|Context|Host|Realm", re.I)),
    ("v8-bridge", "04", re.compile(r"\bV8\b|v8|Isolate|HandleScope|Persistent|Local", re.I)),
    ("callback", "04", re.compile(r"callback|Callback", re.I)),
    ("promise", "04", re.compile(r"promise|Promise", re.I)),
    ("iterator", "04", re.compile(r"iterator|Iterator|iterable|Iterable|maplike|setlike", re.I)),
    ("ownership-lifetime", "04", re.compile(r"ownership|owner|retain|release|deinit|destroy|arena|allocator|lifetime", re.I)),
    ("exposure-realm-security", "04", re.compile(r"Exposed|exposure|realm|Realm|security|SecureContext|global", re.I)),
    ("binding-registration", "05", re.compile(r"ApiRegistry|register|registration|JsApi|defineGlobal", re.I)),
    ("generated-binding", "05", re.compile(r"BEGIN GENERATED WEBIDL BINDINGS|Generated WebIDL|binding-metadata", re.I)),
]


def json_write(path: Path, value: Any) -> None:
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")


def json_read(path: Path, default: Any = None) -> Any:
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes()) if path.exists() else "MISSING"


def git(repo: Path, *args: str) -> str | None:
    try:
        return subprocess.check_output(["git", "-C", str(repo), *args], text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def git_head(repo: Path) -> str | None:
    return git(repo, "rev-parse", "HEAD")


def git_tree(repo: Path) -> str | None:
    return git(repo, "rev-parse", "HEAD^{tree}")


def git_time(repo: Path) -> str | None:
    return git(repo, "show", "-s", "--format=%cI", "HEAD")


def git_dirty(repo: Path) -> bool:
    return bool(git(repo, "status", "--porcelain", "--untracked-files=all"))


def git_remote(repo: Path) -> str | None:
    return git(repo, "remote", "get-url", "origin")


def snapshot_at() -> str:
    return max(filter(None, (git_time(REPO), git_time(CORE))), default=datetime.now(timezone.utc).isoformat(timespec="seconds"))


def tracked_files(repo: Path) -> list[str]:
    raw = subprocess.check_output(["git", "-C", str(repo), "ls-files", "-z"], stderr=subprocess.DEVNULL)
    return sorted(item for item in raw.decode().split("\0") if item)


def selected(path: str, prefixes: tuple[str, ...]) -> bool:
    return any(path == prefix or path.startswith(prefix) for prefix in prefixes)


def file_lines(path: Path) -> int:
    data = path.read_bytes()
    return data.count(b"\n") + (1 if data and not data.endswith(b"\n") else 0)


def source_scan() -> list[dict[str, Any]]:
    found: list[dict[str, Any]] = []
    for source_id, (root, prefixes) in SOURCE_SCOPES.items():
        for relative in tracked_files(root):
            if not selected(relative, prefixes):
                continue
            path = root / relative
            if not path.is_file():
                continue
            if source_id == "koko-idl" and relative.startswith("conformance/p2/"):
                continue
            suffix = path.suffix.lower()
            if suffix not in {".zig", ".mjs", ".js", ".py", ".json", ".idl", ".webidl", ".md", ".toml", ".yaml", ".yml", ".zon", ".html", ".sh"} and path.name not in {"build.zig", "build.zig.zon"}:
                continue
            scope = classify_path(source_id, relative)
            found.append({"repository": source_id, "path": relative, "scope": scope, "sha256": sha256_file(path), "bytes": path.stat().st_size, "lines": file_lines(path)})
    return found


def classify_path(source_id: str, path: str) -> str:
    lower = path.lower()
    if "/reports/" in lower or lower.startswith("compatibility/reports/"):
        return "generated-report"
    if "benchmark" in lower or lower.startswith("bench/") or lower.startswith("tools/benchmark"):
        return "benchmark"
    if "/tests/" in lower or lower.startswith("tests/") or lower.startswith("conformance/") or "test" in Path(path).name.lower():
        return "test"
    if "webidl" in lower or lower.endswith((".idl", ".webidl")):
        return "webidl"
    if "binding" in lower:
        return "binding"
    if lower.startswith(".github/") or Path(path).name.startswith("build.") or lower.endswith((".toml", ".yaml", ".yml")):
        return "build-ci"
    if source_id == "koko-idl" and lower.startswith("src/"):
        return "compiler"
    if source_id == "koko-core" and (lower.startswith("src/core/") or lower.startswith("src/runtime/")):
        return "runtime-source"
    return "supporting-source"


def pin(source_id: str, path: str, anchor: str, role: str) -> dict[str, str]:
    return {"source_id": source_id, "path": path, "anchor": anchor, "role": role}


def source_pins() -> dict[str, Any]:
    pins: dict[str, Any] = {}
    for source_id, root in (("koko-idl", REPO), ("koko-core", CORE)):
        pins[source_id] = {
            "repository": git_remote(root) or str(root),
            "checkout": str(root),
            "commit": git_head(root),
            "tree": git_tree(root),
            "dirty": git_dirty(root),
            "status": "LOCAL_CHECKOUT",
        }

    manifest = json_read(CORE / "compatibility/upstream/manifest.json", {}) or {}
    repositories = manifest.get("repositories", {})
    for key, manifest_key in (("webref", "webref"), ("wpt", "wpt"), ("chromium-blink", "chromium-blink"), ("mdn-browser-compat-data", "mdn-browser-compat-data")):
        entry = repositories.get(manifest_key, {})
        checkout = CORE / entry["checkout"] if entry.get("checkout") else None
        checkout_commit = git_head(checkout) if checkout and checkout.exists() else None
        checkout_tree = git_tree(checkout) if checkout and checkout.exists() else None
        pins[key] = {
            "repository": entry.get("url"),
            "checkout": str(checkout) if checkout else None,
            "commit": checkout_commit or entry.get("commit"),
            "tree": checkout_tree or entry.get("contentHash"),
            "dirty": git_dirty(checkout) if checkout and checkout.exists() else None,
            "status": "LOCAL_CHECKOUT" if checkout_commit else ("MANIFEST_LOCK" if entry.get("commit") else "UNAVAILABLE"),
            "note": entry.get("note"),
        }
    v8_lock = json_read(CORE / "scripts/koko-v8-lock.json", {}) or {}
    pins["koko-v8"] = {
        "repository": "https://github.com/" + v8_lock.get("repository", "ivanUri/koko-v8"),
        "commit": None,
        "producer_commit": v8_lock.get("producerCommit"),
        "tag": v8_lock.get("tag"),
        "status": "PUBLISHED_LOCK_ONLY" if v8_lock else "UNAVAILABLE",
        "note": "No koko-v8 Git checkout is available in this workspace; producer SHA is retained from the checked-in lock.",
    }
    pins["whatwg-webidl"] = {"repository": "https://github.com/whatwg/webidl.git", "commit": None, "tree": None, "status": "UNAVAILABLE", "note": "No local WHATWG WebIDL checkout was found."}
    pins["gecko"] = {"repository": "https://github.com/mozilla-firefox/firefox.git", "commit": None, "tree": None, "status": "UNAVAILABLE", "note": "No local Gecko checkout was found."}
    pins["webidl2"] = {"repository": "https://github.com/w3c/webidl2.js.git", "commit": None, "tree": None, "status": "UNAVAILABLE", "note": "No local WebIDL2 checkout was found."}
    return pins


def package_rows() -> list[dict[str, Any]]:
    return [{"id": ident, "depends_on": deps, "group_id": group_id, "group": GROUPS[group_id], "owner": owner, "goal": goal} for ident, deps, group_id, owner, goal in PACKAGE_DEFS]


def package_for(group_id: str) -> dict[str, Any]:
    return next(item for item in package_rows() if item["group_id"] == group_id)


def stable_id(group_id: str, kind: str, repository: str, path: str, anchor: str) -> str:
    key = "\0".join((group_id, kind, repository, path, anchor))
    return f"P2-{group_id}-{hashlib.sha256(key.encode()).hexdigest()[:12]}"


def read_text(root: Path, path: str) -> str:
    try:
        return (root / path).read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def line_offsets(text: str) -> list[int]:
    return [0, *[match.start() + 1 for match in re.finditer("\n", text)]]


def line_for(offsets: list[int], position: int) -> int:
    return bisect_right(offsets, position)


def file_observations(scan: list[dict[str, Any]]) -> list[dict[str, Any]]:
    observations: list[dict[str, Any]] = []
    for record in scan:
        source_id = record["repository"]
        root = SOURCE_SCOPES[source_id][0]
        text = read_text(root, record["path"])
        offsets = line_offsets(text)
        base_group = "02" if source_id == "koko-idl" and record["scope"] == "compiler" else "03" if source_id == "koko-core" and record["scope"] == "runtime-source" else "01" if record["scope"] in {"webidl", "binding", "build-ci"} else "06" if record["scope"] == "generated-report" else "08"
        observations.append({"kind": "source-artifact", "group_id": base_group, "repository": source_id, "path": record["path"], "anchor": "file", "name": record["path"], "implementation": [f"{source_id}:{record['path']}"], "tests": [f"{source_id}:tests"], "status": "IMPLEMENTED", "metadata": {"scope": record["scope"], "sha256": record["sha256"], "bytes": record["bytes"], "lines": record["lines"]}})
        for kind, group_id, pattern in SURFACE_RULES:
            matches = list(pattern.finditer(text))
            if not matches:
                continue
            anchor = f"line:{line_for(offsets, matches[0].start())}"
            observations.append({"kind": kind, "group_id": group_id, "repository": source_id, "path": record["path"], "anchor": anchor, "name": f"{kind} in {record['path']}", "implementation": [f"{source_id}:{record['path']}"], "tests": [f"{source_id}:tests"], "status": "IMPLEMENTED", "metadata": {"match_count": len(matches), "sample_lines": sorted({line_for(offsets, match.start()) for match in matches})[:20]}})
        if source_id == "koko-core" and record["scope"] in {"runtime-source", "test"}:
            tests = re.findall(r"(?:^|\n)\s*test\s+\"([^\"]+)\"", text)
            if tests:
                observations.append({"kind": "test-surface", "group_id": "06" if record["scope"] == "test" else "08", "repository": source_id, "path": record["path"], "anchor": "tests", "name": record["path"], "implementation": [f"{source_id}:{record['path']}"], "tests": [f"{source_id}:{record['path']}"], "status": "IMPLEMENTED", "metadata": {"test_count": len(tests), "test_names": sorted(tests)}})
        if record["scope"] == "benchmark":
            observations.append({"kind": "benchmark-surface", "group_id": "07", "repository": source_id, "path": record["path"], "anchor": "benchmark", "name": record["path"], "implementation": [f"{source_id}:{record['path']}"], "tests": [f"{source_id}:{record['path']}"], "status": "IMPLEMENTED", "metadata": {"sha256": record["sha256"]}})
    return observations


DEFINITION_RE = re.compile(r"(?m)^\s*(?:(partial)\s+)?(callback\s+interface|interface\s+mixin|interface|dictionary|enum|typedef|callback|namespace)\s+([A-Za-z_][A-Za-z0-9_]*)")


def webidl_definitions(scan: list[dict[str, Any]]) -> list[dict[str, Any]]:
    observations: list[dict[str, Any]] = []
    for record in scan:
        if record["repository"] != "koko-core" or record["scope"] != "webidl" or not record["path"].endswith((".idl", ".webidl")):
            continue
        text = read_text(CORE, record["path"])
        offsets = line_offsets(text)
        for match in DEFINITION_RE.finditer(text):
            kind = match.group(2).replace(" ", "-")
            name = match.group(3)
            line = line_for(offsets, match.start())
            observations.append({"kind": "webidl-definition", "group_id": "01", "repository": "koko-core", "path": record["path"], "anchor": f"{kind}:{name}", "name": name, "implementation": ["koko-core:" + record["path"]], "tests": ["koko-core:compatibility/tests"], "status": "IMPLEMENTED", "metadata": {"definition_kind": kind, "partial": bool(match.group(1)), "line": line}})
    return observations


def report_observations() -> tuple[list[dict[str, Any]], dict[str, Any]]:
    report_path = CORE / "compatibility/reports/spa-core/report.json"
    webidl_path = CORE / "compatibility/reports/spa-core/webidl.json"
    bindings_path = CORE / "compatibility/reports/spa-core/bindings.json"
    observations: list[dict[str, Any]] = []
    context: dict[str, Any] = {"profile": "spa-core", "report": str(report_path), "available": report_path.exists()}
    webidl = json_read(webidl_path, {}) or {}
    report = json_read(report_path, {}) or {}
    bindings = json_read(bindings_path, {}) or {}
    context["profile_scope"] = (report.get("metadata") or {}).get("profileScope", {})
    context["report_metrics"] = report.get("metrics", {})
    for definition in sorted(webidl.get("definitions", []), key=lambda item: (item.get("id", ""), item.get("name", ""))):
        source = definition.get("source", {})
        observations.append({"kind": "webidl-profile-definition", "group_id": "01", "repository": "koko-core", "path": "compatibility/reports/spa-core/webidl.json", "anchor": definition.get("id", definition.get("name", "")), "name": definition.get("name"), "implementation": ["koko-core:compatibility/reports/spa-core/webidl.json"], "tests": ["koko-core:compatibility/tests"], "status": "IMPLEMENTED", "metadata": {"definition_kind": definition.get("kind"), "applicable": definition.get("applicable"), "source": source, "member_count": len(definition.get("members", []))}})
    ordered_bindings = sorted(bindings.get("bindings", []), key=lambda item: json.dumps(item, sort_keys=True, separators=(",", ":")))
    for binding in ordered_bindings:
        signature = hashlib.sha256(json.dumps(binding, sort_keys=True, separators=(",", ":")).encode()).hexdigest()[:12]
        anchor = "/".join(str(binding.get(key, "")) for key in ("interface", "kind", "name")) + f"#entry:{signature}"
        requires_review = bool(binding.get("requiresManualReview"))
        observations.append({"kind": "generated-binding-metadata", "group_id": "05", "repository": "koko-core", "path": "compatibility/reports/spa-core/bindings.json", "anchor": anchor, "name": anchor, "implementation": ["koko-core:compatibility/reports/spa-core/bindings.json"], "tests": ["koko-core:compatibility/bindings/generate.mjs", "koko-idl:conformance/p2/test_generated_binding_metadata.py"], "status": "PARTIAL" if requires_review else "IMPLEMENTED", "evidence_key": "generated_binding_metadata" if requires_review else None, "blocker": "Generated metadata requires manual review for extended attributes or complex types." if requires_review else None, "metadata": {"requires_manual_review": requires_review, "length": binding.get("length"), "signature_count": len(binding.get("signatures", []))}})
    for api in sorted(report.get("apis", []), key=lambda item: item.get("id", "")):
        raw_status = api.get("status", "UNKNOWN")
        status = {"IMPLEMENTED_UNVERIFIED": "IMPLEMENTED", "IMPLEMENTED_VERIFIED": "VERIFIED", "MISSING": "MISSING", "PARTIAL": "PARTIAL", "STUB": "STUB", "NOT_APPLICABLE": "NOT_APPLICABLE", "UNKNOWN": "BLOCKED"}.get(raw_status, "BLOCKED")
        evidence = api.get("evidence") or {}
        implementation = []
        binding_source = evidence.get("bindingSource")
        if isinstance(binding_source, dict) and binding_source.get("file"):
            implementation.append("koko-core:" + binding_source["file"])
        if not implementation and evidence.get("actual"):
            implementation.append("koko-core:compatibility/reports/spa-core/report.json#" + str(evidence["actual"]))
        blocker = None
        if status == "MISSING":
            blocker = "The current koko-core compatibility report has no native implementation for this API surface."
        elif status == "PARTIAL":
            blocker = "The current compatibility report marks this API surface partial; migration requires a capability or runtime decision."
        elif status == "BLOCKED":
            blocker = "The current report does not provide a conclusive implementation classification."
        observations.append({"kind": "api-surface", "group_id": "03", "repository": "koko-core", "path": "compatibility/reports/spa-core/report.json", "anchor": api.get("id", ""), "name": api.get("name", api.get("id")), "implementation": implementation, "tests": ["koko-core:compatibility/coverage", "koko-core:compatibility/tests"], "status": status, "verification": "PASS" if api.get("coverage") == "TESTED" and api.get("behavior") == "PASS" else "UNTESTED" if status not in {"BLOCKED", "NOT_APPLICABLE"} else "BLOCKED", "evidence_key": "runtime_koko_spa_core" if status == "VERIFIED" else None, "blocker": blocker, "metadata": {"raw_status": raw_status, "interface": api.get("interface"), "kind": api.get("kind"), "source": api.get("source"), "category": api.get("category"), "presence": api.get("presence"), "behavior": api.get("behavior"), "binding": api.get("binding"), "coverage": api.get("coverage")}})
    return observations, context


def test_evidence() -> dict[str, Any]:
    return json_read(P2_ROOT / "test-evidence.json", {"schema_version": SCHEMA_VERSION, "runs": {}}) or {"schema_version": SCHEMA_VERSION, "runs": {}}


def refresh_status(observation: dict[str, Any], evidence: dict[str, Any]) -> tuple[str, str, list[dict[str, Any]]]:
    base = observation.get("status", "IMPLEMENTED")
    if base == "NOT_APPLICABLE":
        return base, "NOT_APPLICABLE", []
    key = observation.get("evidence_key")
    run = evidence.get("runs", {}).get(key) if key else None
    if run and run.get("status") == "PASS" and (base in {"IMPLEMENTED", "VERIFIED"} or (base == "PARTIAL" and observation.get("kind") == "generated-binding-metadata")):
        return "VERIFIED", "PASS", [run]
    if base == "BLOCKED":
        return base, "BLOCKED", []
    return base, observation.get("verification", "UNTESTED"), []


def row_from_observation(observation: dict[str, Any], sources: dict[str, Any], evidence: dict[str, Any]) -> dict[str, Any]:
    group_id = observation["group_id"]
    ident = stable_id(group_id, observation["kind"], observation["repository"], observation["path"], observation["anchor"])
    package = package_for(group_id)
    source_refs = [pin(observation["repository"], observation["path"], observation["anchor"], "runtime-observation")]
    if observation["kind"] in {"webidl-profile-definition", "generated-binding-metadata", "api-surface"}:
        source_refs.append(pin("webref", "ed/idl", observation["anchor"], "comparison-source"))
    status, verification, test_runs = refresh_status(observation, evidence)
    implementation = observation.get("implementation") or [f"{observation['repository']}:{observation['path']}#{observation['anchor']}"]
    tests = observation.get("tests") or [f"{observation['repository']}:tests"]
    acceptance = [
        "The observed source identity, repository path and content hash remain reproducible at the pinned commits.",
        "The implementation mapping remains explicit; absence and partial coverage are not promoted without matching evidence.",
    ]
    if observation["kind"] == "generated-binding-metadata":
        acceptance.append("VERIFIED means the pinned metadata generator reproduces the checked-in artifact and its generator tests pass; it does not claim observable Web API runtime conformance.")
    elif observation["kind"] == "api-surface":
        acceptance.append("A real engine or explicit host integration test is required before claiming observable Web API conformance.")
    if observation["kind"] == "benchmark-surface":
        acceptance.append("Performance conclusions require a repeatable benchmark result; source presence alone is not an improvement claim.")
    return {
        "id": ident,
        "group_id": group_id,
        "group": GROUPS[group_id],
        "kind": observation["kind"],
        "name": observation.get("name"),
        "requirement": f"Track discovered {observation['kind']} {observation.get('name') or observation['path']}",
        "owner": package["owner"],
        "source": source_refs,
        "dependencies": package["depends_on"],
        "acceptance_criteria": acceptance,
        "implementation_mapping": implementation,
        "tests": tests,
        "evidence_key": observation.get("evidence_key"),
        "implementation_status": status,
        "blocker": observation.get("blocker") if status != "VERIFIED" else None,
        "verification": verification,
        "test_evidence": test_runs,
        "status": status,
        "observation": observation.get("metadata", {}),
    }


def source_scope(source_pins_data: dict[str, Any], packages: list[dict[str, Any]], rows: list[dict[str, Any]]) -> dict[str, Any]:
    stable_sources = {key: {field: value.get(field) for field in ("commit", "tree", "status") if field in value} for key, value in source_pins_data.items()}
    stable_rows = []
    for row in rows:
        stable_rows.append({key: row.get(key) for key in ("id", "group_id", "kind", "name", "requirement", "owner", "source", "dependencies", "acceptance_criteria", "implementation_mapping", "tests", "evidence_key", "implementation_status", "blocker")})
    return {"source_commits": stable_sources, "packages": packages, "requirements": stable_rows}


def scope_hash(scope: dict[str, Any]) -> str:
    return sha256_bytes(json.dumps(scope, sort_keys=True, separators=(",", ":")).encode())


def migration_rows(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for row in rows:
        if row["kind"] != "api-surface":
            continue
        status = row["implementation_status"]
        classification = {
            "IMPLEMENTED": "needs_real_engine_verification",
            "MISSING": "needs_native_web_api_implementation",
            "PARTIAL": "needs_capability_or_runtime_adapter",
            "STUB": "not_safe_to_replace",
            "BLOCKED": "needs_manual_review",
            "NOT_APPLICABLE": "not_applicable",
        }.get(status, "needs_manual_review")
        out.append({"id": row["id"], "api": row["name"], "source": row["source"], "current_status": row["status"], "classification": classification, "koko_core": row["implementation_mapping"], "koko_idl_target": ["koko-idl:src/binding.zig", "koko-idl:src/binding_codegen.zig"], "gate": ["Do not remove the existing manual/native path before acceptance tests pass.", "Do not call presence or generated metadata behavioral verification."], "rollback": "Retain the koko-core implementation until the real-engine gate is PASS."})
    return out


def dependency_graph(packages: list[dict[str, Any]], rows: list[dict[str, Any]]) -> dict[str, Any]:
    nodes = [{"id": package["id"], "kind": "work-package", "group_id": package["group_id"]} for package in packages]
    edges = [{"from": dependency, "to": package["id"], "kind": "requires"} for package in packages for dependency in package["depends_on"]]
    entry_dependencies = [{"from": row["id"], "to": row["dependencies"], "kind": "package-prerequisite"} for row in rows if row["dependencies"]]
    return {"schema_version": SCHEMA_VERSION, "nodes": nodes, "edges": edges, "entry_dependencies": entry_dependencies, "parallel_ready": [package["id"] for package in packages if not package["depends_on"]]}


def progress_data(packages: list[dict[str, Any]], rows: list[dict[str, Any]], commit: str | None) -> dict[str, Any]:
    progress_packages: dict[str, Any] = {}
    for package in packages:
        package_rows = [row for row in rows if row["group_id"] == package["group_id"]]
        verified = sum(row["status"] == "VERIFIED" for row in package_rows)
        remaining = [row["id"] for row in package_rows if row["status"] not in {"VERIFIED", "NOT_APPLICABLE"}]
        state = "DONE" if package_rows and not remaining else "IN_PROGRESS" if package_rows else "NOT_STARTED"
        progress_packages[package["id"]] = {"status": state, "mapped": len(package_rows), "verified": verified, "remaining": remaining, "dependencies": package["depends_on"]}
    return {"schema_version": SCHEMA_VERSION, "scope": "P2 source-derived integration inventory; denominator is generated from discovered current checkout artifacts.", "audited_commit": commit, "packages": progress_packages, "requirements": {row["id"]: {"status": row["status"], "verification": row["verification"], "evidence_key": row["evidence_key"], "commit": (row["test_evidence"][0].get("commit") if row["test_evidence"] else None), "command": (row["test_evidence"][0].get("command") if row["test_evidence"] else None), "evidence": (row["test_evidence"][0].get("evidence") if row["test_evidence"] else row.get("blocker"))} for row in rows}}


def report_seed(inventory: dict[str, Any], source_pins_data: dict[str, Any], rows: list[dict[str, Any]], errors: list[str] | None = None) -> dict[str, Any]:
    groups: dict[str, Any] = {}
    for group_id, group in GROUPS.items():
        group_rows = [row for row in rows if row["group_id"] == group_id]
        groups[group_id] = {"name": group, "total": len(group_rows), "status": {status: sum(row["status"] == status for row in group_rows) for status in sorted({row["status"] for row in group_rows})}, "verified": [row["id"] for row in group_rows if row["status"] == "VERIFIED"], "remaining": [row["id"] for row in group_rows if row["status"] not in {"VERIFIED", "NOT_APPLICABLE"}]}
    warnings = [f"{key}: {value.get('note', 'source is not locally checked out')}" for key, value in source_pins_data.items() if value.get("status") == "UNAVAILABLE"]
    return {"schema_version": SCHEMA_VERSION, "generated_at": inventory["generated_at"], "audited_commit": inventory.get("audited_commit"), "audited_core_commit": inventory.get("audited_core_commit"), "inventory": len(rows), "status": {status: sum(row["status"] == status for row in rows) for status in sorted({row["status"] for row in rows})}, "groups": groups, "source_pins": {key: value.get("commit") for key, value in source_pins_data.items()}, "warnings": warnings, "errors": errors or [], "valid": not errors}


def extract(lock: bool = False) -> dict[str, Any]:
    pins = source_pins()
    scan = source_scan()
    observations = file_observations(scan) + webidl_definitions(scan)
    report_rows, report_context = report_observations()
    observations.extend(report_rows)
    observations.sort(key=lambda item: (item["group_id"], item["kind"], item["repository"], item["path"], item["anchor"]))
    evidence = test_evidence()
    rows = [row_from_observation(item, pins, evidence) for item in observations]
    packages = package_rows()
    scope = source_scope(pins, packages, rows)
    current_scope_hash = scope_hash(scope)
    commit = git_head(REPO)
    core_commit = git_head(CORE)
    generated_at = snapshot_at()
    inventory = {"schema_version": SCHEMA_VERSION, "scope": "P2 source-derived integration inventory; denominator is generated from discovered current checkout artifacts.", "generated_at": generated_at, "audited_commit": commit, "audited_core_commit": core_commit, "source_pins": pins, "source_scan": scan, "discovery": {"denominator_policy": "all selected tracked files plus every parsed local/profile/report unit; no fixed requirement count", "selected_repositories": sorted(SOURCE_SCOPES), "profile": report_context}, "groups": GROUPS, "entries": rows}
    mapping = {"schema_version": SCHEMA_VERSION, "requirements": {row["id"]: {"package": package_for(row["group_id"])["id"], "kind": row["kind"], "source": row["source"], "implementation": row["implementation_mapping"], "tests": row["tests"], "acceptance": row["acceptance_criteria"], "dependencies": row["dependencies"], "status": row["status"], "verification": row["verification"]} for row in rows}}
    migration = {"schema_version": SCHEMA_VERSION, "source_profile": report_context, "rows": migration_rows(rows)}
    graph = dependency_graph(packages, rows)
    progress = progress_data(packages, rows, commit)
    evidence.setdefault("schema_version", SCHEMA_VERSION)
    evidence.setdefault("runs", {})
    baseline_path = P2_ROOT / "baseline.lock.json"
    previous = json_read(baseline_path)
    if lock and previous and previous.get("scope_hash") != current_scope_hash:
        scope_changes = json_read(P2_ROOT / "scope-changes.json", {"schema_version": SCHEMA_VERSION, "changes": []})
        scope_changes["changes"].append({"kind": "SCOPE_LOCK_UPDATED", "old_scope_hash": previous.get("scope_hash"), "new_scope_hash": current_scope_hash, "entry_count": len(rows), "reason": "The source-derived denominator changed after re-scanning the current checkout; no requirement was removed or renamed by hand.", "recorded_at": generated_at, "commit": commit, "core_commit": core_commit})
        json_write(P2_ROOT / "scope-changes.json", scope_changes)
    if not previous or lock:
        baseline = {"schema_version": SCHEMA_VERSION, "scope_hash": current_scope_hash, "entry_count": len(rows), "source_commits": {key: value.get("commit") for key, value in pins.items()}, "source_trees": {key: value.get("tree") for key, value in pins.items()}, "locked_at": generated_at, "locked_by_commit": commit, "locked_core_commit": core_commit}
        json_write(baseline_path, baseline)
    elif previous:
        baseline = previous
    else:
        baseline = {"schema_version": SCHEMA_VERSION, "scope_hash": current_scope_hash, "entry_count": len(rows), "source_commits": {key: value.get("commit") for key, value in pins.items()}, "source_trees": {key: value.get("tree") for key, value in pins.items()}, "locked_at": generated_at, "locked_by_commit": commit, "locked_core_commit": core_commit}
        json_write(baseline_path, baseline)
    if not (P2_ROOT / "scope-changes.json").exists():
        json_write(P2_ROOT / "scope-changes.json", {"schema_version": SCHEMA_VERSION, "changes": [{"kind": "BASELINE_LOCKED", "scope_hash": current_scope_hash, "entry_count": len(rows), "reason": "Initial P2 source-derived inventory lock.", "recorded_at": generated_at, "commit": commit, "core_commit": core_commit}]})
    if not (P2_ROOT / "checkpoints.json").exists():
        json_write(P2_ROOT / "checkpoints.json", {"schema_version": SCHEMA_VERSION, "checkpoints": []})
    json_write(P2_ROOT / "sources.lock.json", {"schema_version": SCHEMA_VERSION, "generated_at": generated_at, "sources": pins})
    json_write(P2_ROOT / "inventory.json", inventory)
    json_write(P2_ROOT / "implementation-map.json", mapping)
    json_write(P2_ROOT / "migration-matrix.json", migration)
    json_write(P2_ROOT / "dependency-graph.json", graph)
    json_write(P2_ROOT / "work-packages.json", {"schema_version": SCHEMA_VERSION, "packages": packages})
    json_write(P2_ROOT / "progress.json", progress)
    json_write(P2_ROOT / "test-evidence.json", evidence)
    json_write(P2_ROOT / "report.json", report_seed(inventory, pins, rows))
    return {"entries": len(rows), "scope_hash": current_scope_hash, "audited_commit": commit, "audited_core_commit": core_commit, "status_counts": {status: sum(row["status"] == status for row in rows) for status in sorted({row["status"] for row in rows})}, "source_files": len(scan), "migration_rows": len(migration["rows"])}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--lock", action="store_true", help="update the baseline lock and record a scope change when the discovered scope changed")
    result = extract(lock=parser.parse_args().lock)
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
