#!/usr/bin/env python3
"""Reproducible, read-only audit of the local V8/real-engine boundary.

This probe deliberately does not update any conformance ledger.  It reports
three different things separately:

* capabilities observable in the local process (for example Node's V8 and
  Promise scheduler);
* the engine-neutral generated binding ABI smoke test; and
* the missing evidence required for a real WebIDL/V8 bridge.

The presence of Node, or the presence of a V8 source revision, is never
promoted to real-engine WebIDL evidence.  koko-core is inspected only through
read-only Git and file operations; it is never built or imported.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Any


ROOT = Path(__file__).resolve().parents[2]
CORE_ROOT = ROOT.parent / "koko-core"
PROTECTED = {
    "conformance/inventory.json",
    "conformance/implementation-map.json",
    "conformance/progress.json",
    "conformance/spec-inventory.json",
    "conformance/p1/inventory.json",
    "conformance/p1/implementation-map.json",
    "conformance/p1/progress.json",
    "conformance/p1/report.json",
}
SHA_RE = re.compile(r"^[0-9a-f]{40}$")


def run(command: list[str], cwd: Path = ROOT, timeout: int = 30) -> tuple[int, str]:
    try:
        result = subprocess.run(
            command,
            cwd=cwd,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as error:
        return 127, str(error)
    return result.returncode, (result.stdout + result.stderr).strip()


def git(root: Path, *args: str) -> tuple[int, str]:
    return run(["git", "-C", str(root), *args], cwd=ROOT)


def git_value(root: Path, *args: str) -> str | None:
    code, output = git(root, *args)
    return output if code == 0 else None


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


def capability(
    identifier: str,
    status: str,
    evidence: str,
    *,
    blocker: str | None = None,
    commands: list[str] | None = None,
) -> dict[str, Any]:
    result: dict[str, Any] = {
        "id": identifier,
        "status": status,
        "evidence": evidence,
    }
    if blocker:
        result["blocker"] = blocker
    if commands:
        result["commands"] = commands
    return result


def probe_node() -> tuple[dict[str, Any], list[dict[str, Any]]]:
    executable = os.environ.get("KOKO_REAL_ENGINE") or shutil.which("node")
    if not executable:
        return (
            {"status": "BLOCKED", "detail": "No Node.js executable was found."},
            [
                capability(
                    "node_javascript_runtime",
                    "BLOCKED",
                    "No local Node.js executable.",
                    blocker="Install or configure Node.js only for the scheduler probe; this still will not provide browser WebIDL conformance.",
                )
            ],
        )

    script = r"""
const names = ["WebIDL", "DOMException", "Event", "HTMLElement", "document", "navigator", "fetch"];
const globals = Object.fromEntries(names.map((name) => [name, typeof globalThis[name]]));
const events = [];
Promise.resolve().then(() => events.push("microtask"));
events.push("turn-end");
setImmediate(() => console.log(JSON.stringify({
  node: process.version,
  v8: process.versions.v8,
  globals,
  promise: typeof Promise === "function",
  async_iterator: typeof Symbol.asyncIterator === "symbol",
  events
})));
"""
    code, version_output = run([executable, "--version"])
    if code != 0:
        return (
            {"status": "BLOCKED", "executable": executable, "version_error": version_output},
            [
                capability(
                    "node_javascript_runtime",
                    "BLOCKED",
                    f"{executable} --version failed.",
                    blocker="The configured engine cannot be inspected.",
                )
            ],
        )

    code, output = run([executable, "-e", script])
    if code != 0:
        return (
            {"status": "BLOCKED", "executable": executable, "version": version_output, "probe_error": output},
            [
                capability(
                    "node_javascript_runtime",
                    "BLOCKED",
                    "The Node capability probe failed.",
                    blocker="The configured engine did not execute the probe script.",
                )
            ],
        )

    try:
        observed = json.loads(output.splitlines()[-1])
    except (json.JSONDecodeError, IndexError):
        observed = {"raw": output}

    globals_observed = observed.get("globals", {})
    browser_host = all(
        globals_observed.get(name) not in (None, "undefined")
        for name in ("WebIDL", "HTMLElement", "document")
    )
    capabilities = [
        capability(
            "node_javascript_runtime",
            "OBSERVED",
            f"{executable} reported {observed.get('node', version_output)}.",
            commands=["node --version"],
        ),
        capability(
            "node_v8_runtime",
            "OBSERVED",
            f"Node reported V8 {observed.get('v8', 'unknown')}.",
            commands=["node -p process.versions.v8"],
        ),
        capability(
            "node_promise_async_scheduler",
            "OBSERVED",
            f"Promise and Symbol.asyncIterator exist; event order was {observed.get('events', [])!r}.",
            commands=["node -e <Promise/async-iterator probe>"],
        ),
    ]
    if browser_host:
        capabilities.append(
            capability(
                "browser_webidl_host_in_node",
                "NOT_PROVEN",
                "Node exposed the checked browser globals, but this probe still does not establish a pinned WebIDL host.",
                blocker="A pinned browser/WebIDL harness is still required for conformance evidence.",
            )
        )
    else:
        capabilities.append(
            capability(
                "browser_webidl_host_in_node",
                "BLOCKED",
                f"Node globals: {globals_observed!r}; WebIDL/browser host objects are not present.",
                blocker="Node's V8 runtime is not a browser WebIDL host and cannot execute the generated bindings as browser objects.",
                commands=["node -e <globalThis.WebIDL/document/HTMLElement probe>"],
            )
        )
    return (
        {
            "status": "OBSERVED",
            "executable": executable,
            "version": version_output,
            "observed": observed,
        },
        capabilities,
    )


def probe_zig() -> dict[str, Any]:
    candidates = []
    if os.environ.get("KOKO_ZIG"):
        candidates.append(os.environ["KOKO_ZIG"])
    located = shutil.which("zig")
    if located:
        candidates.append(located)
    candidates.extend(str(path) for path in (ROOT.parent / ".tools").glob("zig-*/zig.exe"))
    for candidate in candidates:
        if not Path(candidate).is_file():
            continue
        code, output = run([candidate, "version"])
        if code == 0:
            return {"status": "OBSERVED", "executable": candidate, "version": output}
    return {"status": "BLOCKED", "detail": "Pinned Zig 0.17.1 executable was not found."}


def probe_source_locks() -> tuple[dict[str, Any], list[dict[str, Any]]]:
    build = CORE_ROOT / "vendor" / "v8-wrapper" / "build.zig"
    release_lock = CORE_ROOT / "scripts" / "koko-v8-lock.json"
    upstream = CORE_ROOT / "compatibility" / "upstream" / "manifest.json"
    wrapper_text = build.read_text(encoding="utf-8", errors="replace") if build.is_file() else ""
    version = re.search(r'V8_VERSION:\s*\[\]const u8 = "([^"]+)"', wrapper_text)
    revision = re.search(r'V8_REVISION:\s*\[\]const u8 = "([0-9a-f]{40})"', wrapper_text)
    source = {
        "core_root": str(CORE_ROOT),
        "core_commit": git_value(CORE_ROOT, "rev-parse", "HEAD"),
        "core_dirty": bool(git_value(CORE_ROOT, "status", "--porcelain", "--untracked-files=all") or ""),
        "v8_wrapper_file": str(build),
        "v8_version": version.group(1) if version else None,
        "v8_revision": revision.group(1) if revision else None,
        "release_lock": json.loads(release_lock.read_text(encoding="utf-8")) if release_lock.is_file() else None,
        "upstream_manifest": json.loads(upstream.read_text(encoding="utf-8")) if upstream.is_file() else None,
    }
    valid_revision = bool(revision and SHA_RE.fullmatch(revision.group(1)))
    capabilities = [
        capability(
            "koko_core_v8_source_lock",
            "PINNED_SOURCE_ONLY" if valid_revision else "BLOCKED",
            f"vendor/v8-wrapper/build.zig pins V8 {source['v8_version']} at {source['v8_revision']}.",
            blocker=None if valid_revision else "The V8 wrapper revision could not be read.",
            commands=["Get-Content koko-core/vendor/v8-wrapper/build.zig"],
        ),
        capability(
            "koko_core_v8_native_artifact",
            "BLOCKED",
            "The release lock contains no Windows artifact; the local probe does not build V8 or koko-core.",
            blocker="No runnable host-matching V8 artifact and no external adapter manifest were supplied.",
            commands=["Get-Content koko-core/scripts/koko-v8-lock.json"],
        ),
    ]
    return source, capabilities


def probe_local_abi(run_abi_smoke: bool) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    required = [ROOT / "src" / "binding.zig", ROOT / "src" / "binding_codegen.zig", ROOT / "src" / "runtime.zig"]
    present = all(path.is_file() for path in required)
    capabilities = [
        capability(
            "koko_idl_engine_neutral_binding_abi",
            "SOURCE_PRESENT" if present else "BLOCKED",
            "The opaque Value/Host ABI, generated wrapper backend and runtime adapter contracts are present.",
            blocker=None if present else "One or more engine-neutral ABI sources are missing.",
            commands=["src/binding.zig", "src/binding_codegen.zig", "src/runtime.zig"],
        )
    ]
    smoke: dict[str, Any] = {"requested": run_abi_smoke, "status": "NOT_RUN"}
    if run_abi_smoke:
        command = [sys.executable, str(ROOT / "conformance" / "test_binding_codegen.py")]
        code, output = run(command, timeout=180)
        smoke = {
            "requested": True,
            "status": "OBSERVED_PASS" if code == 0 else "FAIL",
            "command": "py -3 conformance/test_binding_codegen.py",
            "exit_code": code,
            "output_tail": output[-2000:],
        }
        capabilities.append(
            capability(
                "koko_idl_generated_native_abi_smoke",
                "OBSERVED_PASS" if code == 0 else "FAIL",
                "Generated wrapper was compiled and invoked with explicit native host callbacks.",
                blocker=None if code == 0 else "The engine-neutral ABI smoke test failed.",
                commands=["py -3 conformance/test_binding_codegen.py"],
            )
        )
    capabilities.extend(
        [
            capability(
                "koko_idl_v8_callback_bridge",
                "BLOCKED",
                "Generated bindings accept an engine-neutral Host; no V8 FunctionCallback registration adapter is present in koko-idl.",
                blocker="A real V8 callback bridge must live outside the V8-free compiler core.",
                commands=["rg -n 'FunctionCallback|v8__|Isolate|Context' src"],
            ),
            capability(
                "koko_idl_real_engine_async_scheduler",
                "BLOCKED",
                "Promise/async contracts are represented by neutral callbacks only.",
                blocker="Real Promise settlement, realm teardown, GC and async-iterator ordering require a pinned engine adapter.",
                commands=["rg -n 'Promise|AsyncIterator|asyncIterator' src/runtime.zig"],
            ),
        ]
    )
    return smoke, capabilities


def probe_differential() -> list[dict[str, Any]]:
    manifest = CORE_ROOT / "compatibility" / "upstream" / "manifest.json"
    wpt_smoke = CORE_ROOT / "compatibility" / "wpt" / "webidl-smoke.json"
    manifest_data = json.loads(manifest.read_text(encoding="utf-8")) if manifest.is_file() else {}
    repositories = manifest_data.get("repositories", {})
    chromium = repositories.get("chromium-blink", {})
    wpt = repositories.get("wpt", {})
    return [
        capability(
            "pinned_chromium_blink_checkout",
            "BLOCKED" if not chromium.get("commit") or not chromium.get("contentHash") else "PINNED",
            f"Chromium manifest entry: commit={chromium.get('commit')!r}, contentHash={chromium.get('contentHash')!r}.",
            blocker="No materialized Chromium/Blink checkout with canonical tree lock is available locally.",
            commands=["Get-Content koko-core/compatibility/upstream/manifest.json"],
        ),
        capability(
            "pinned_wpt_real_execution",
            "BLOCKED" if not wpt.get("commit") or not wpt.get("contentHash") else "PINNED_ONLY",
            f"WPT manifest entry: commit={wpt.get('commit')!r}, contentHash={wpt.get('contentHash')!r}; smoke file exists={wpt_smoke.is_file()}.",
            blocker="A WPT checkout, browser/CDP adapter and running server are required; the smoke manifest alone is not execution evidence.",
            commands=["Get-Content koko-core/compatibility/wpt/webidl-smoke.json"],
        ),
        capability(
            "real_engine_differential_bridge",
            "BLOCKED",
            "No KOKO_REAL_ENGINE bridge or external adapter manifest is configured.",
            blocker="A detected executable must be paired with a pinned WebIDL test bridge and independent differential results.",
            commands=["py -3 conformance/p1/probe_v8_bridge.py --run-abi-smoke"],
        ),
    ]


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run-abi-smoke", action="store_true", help="run the engine-neutral generated binding smoke test")
    args = parser.parse_args()

    node, node_capabilities = probe_node()
    source, source_capabilities = probe_source_locks()
    smoke, abi_capabilities = probe_local_abi(args.run_abi_smoke)
    capabilities = node_capabilities + source_capabilities + abi_capabilities + probe_differential()
    changed_protected = sorted(set(changed_paths()) & PROTECTED)
    if changed_protected:
        capabilities.append(
            capability(
                "protected_ledgers_unchanged",
                "FAIL",
                f"Protected files changed: {changed_protected!r}.",
                blocker="The probe refuses to treat a dirty inventory state as an audit baseline.",
            )
        )
    else:
        capabilities.append(
            capability(
                "protected_ledgers_unchanged",
                "OBSERVED",
                "No protected inventory/progress/implementation-map path is modified in the current worktree.",
            )
        )

    blocking = [item for item in capabilities if item["status"] in {"BLOCKED", "FAIL"}]
    payload = {
        "schema": "koko-idl-p1-v8-bridge-probe-v1",
        "status": "BLOCKED" if blocking else "OBSERVED_ONLY",
        "scope": "local V8/real-engine feasibility; no ledger mutation and no koko-core build",
        "repository": {
            "root": str(ROOT),
            "commit": git_value(ROOT, "rev-parse", "HEAD"),
            "dirty": bool(git_value(ROOT, "status", "--porcelain", "--untracked-files=all") or ""),
        },
        "node": node,
        "zig": probe_zig(),
        "source_locks": source,
        "abi_smoke": smoke,
        "capabilities": capabilities,
        "blockers": [item for item in blocking if item.get("blocker")],
        "commands": [
            "py -3 conformance/p1/probe_v8_bridge.py",
            "py -3 conformance/p1/probe_v8_bridge.py --run-abi-smoke",
        ],
    }
    print(json.dumps(payload, indent=2, ensure_ascii=False, sort_keys=True))
    return 1 if blocking else 0


if __name__ == "__main__":
    raise SystemExit(main())
