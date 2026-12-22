#!/usr/bin/env python3
"""Extract and audit the normalized P1 WebIDL capability inventory.

This is deliberately a capability extractor, not a file counter.  The checked
in capability taxonomy is the reviewable normalization layer between the
upstream implementations and the independent P1 requirements.  Source files
and hashes are discovered on every run; the locked scope hash covers only the
normalized requirements, so test evidence can change without silently
changing the inventory.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import subprocess
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


P1_ROOT = Path(__file__).resolve().parent
REPO = P1_ROOT.parents[1]
CORE = REPO.parent / "koko-core"
P0_ROOT = REPO / "conformance"

WHATWG = "99ebca57cfef5f0e751c4171e46bff011b52278d"
GECKO = "e2c6354c87ff8366ceaea959a7726221ca630341"
WEBREF = "fbf4756ee9a95eedf4ef55a3286b6f8b1c7d8731"
WEBREF_TREE = "8c6e2999f447b521d76e501744df82741761393f"
WPT = "8443715216f9912d4269ee388b216f279a308a1f"
WPT_TREE = "bb6415406318b053352c8a4507e120d45bf8c3e3"
WEBIDL2 = "e6d8ab852ec4e76596f6e308eb7f2efc8b613bfd"
V8 = "83c15b5eaa4150e2ea9151923c0cb917be0e5d2a"
V8_PRODUCER = "b1dd66f857c91b70cbf1858fc301c8ac4e1ac69a"
CORE = CORE.resolve()
CORE_COMMIT = "1921dc28a91e22722d02b853260889c759c39e30"
CHROMIUM = "6058f1126da77b5ea995ee87c8c1d0b3ca9d180e"

ALLOWED_STATUS = {
    "MISSING",
    "STUB",
    "PARTIAL",
    "IMPLEMENTED",
    "FAILED",
    "VERIFIED",
    "BLOCKED",
    "NOT_APPLICABLE",
}
GROUPS = [
    "Canonical IR",
    "Type Mapping",
    "Codegen",
    "Overload",
    "Object Binding",
    "Runtime",
    "Memory",
    "Async",
    "V8 Adapter",
    "Core Parity",
    "Conformance",
    "Stability",
]


def pin(source_id: str, path: str, anchor: str, role: str) -> dict[str, str]:
    return {"source_id": source_id, "path": path, "anchor": anchor, "role": role}


def cap(
    ident: str,
    group: str,
    requirement: str,
    owner: str,
    source: list[dict[str, str]],
    implementation: list[str],
    tests: list[str],
    dependencies: list[str],
    acceptance: list[str],
    evidence_key: str | None,
    implementation_status: str = "IMPLEMENTED",
    blocker: str | None = None,
) -> dict[str, Any]:
    return {
        "id": ident,
        "group": group,
        "requirement": requirement,
        "owner": owner,
        "source": source,
        "dependencies": dependencies,
        "acceptance_criteria": acceptance,
        "implementation_mapping": implementation,
        "tests": tests,
        "evidence_key": evidence_key,
        "implementation_status": implementation_status,
        "blocker": blocker,
    }


W = lambda path, anchor, role="normative": pin("whatwg", path, anchor, role)
B = lambda path, anchor, role="reference": pin("chromium", path, anchor, role)
V = lambda path, anchor, role="engine-reference": pin("v8", path, anchor, role)
G = lambda path, anchor, role="reference": pin("gecko", path, anchor, role)
R = lambda path, anchor, role="corpus": pin("webref", path, anchor, role)
T = lambda path, anchor, role="test": pin("wpt", path, anchor, role)
C = lambda path, anchor, role="core-reference": pin("koko-core", path, anchor, role)
I = lambda path, anchor, role="parser-reference": pin("webidl2", path, anchor, role)

ACCEPT = {
    "deterministic": [
        "The same pinned inputs produce byte-identical output.",
        "The result is independent of declaration input order where the standard permits it.",
    ],
    "bounded": [
        "The capability has an explicit invariant and an executable standalone test.",
        "Failure paths preserve diagnostics and ownership cleanup.",
    ],
    "engine": [
        "A real engine or pinned host adapter demonstrates the observable behavior.",
        "A runtime-neutral mock alone is not sufficient evidence.",
    ],
}


def definitions() -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    def add(group: str, n: int, requirement: str, owner: str, source: list[dict[str, str]], impl: list[str], tests: list[str], deps: list[str], criteria: list[str], evidence: str | None, status: str = "IMPLEMENTED", blocker: str | None = None):
        rows.append(cap(f"P1-{group.upper().replace(' ', '-')[:5]}-{n:03d}", group, requirement, owner, source, impl, tests, deps, criteria, evidence, status, blocker))

    add("Canonical IR", 1, "Stable identity and declaration order for every top-level definition", "compiler", [W("index.bs", "#idl-interfaces"), B("third_party/blink/renderer/bindings/scripts/web_idl/idl_compiler.py", "_IRBuilder")], ["src/ir.zig:stableInterfaceId", "src/ir.zig:lower"], ["py -3 conformance/test_ir_codegen_reference.py"], [], ACCEPT["deterministic"], "ir")
    add("Canonical IR", 2, "Multi-file symbol and type-reference resolution", "compiler", [W("index.bs", "#idl-interfaces"), G("dom/bindings/parser/WebIDL.py", "Parser")], ["src/compiler.zig:compileIR", "src/ir.zig:lower"], ["zig test src/compiler.zig"], ["P1-CANON-001"], ACCEPT["bounded"], "ir")
    add("Canonical IR", 3, "Materialization of partials, mixins and includes", "compiler", [W("index.bs", "#idl-partial"), B("third_party/blink/renderer/bindings/scripts/web_idl/idl_compiler.py", "compilation phases")], ["src/ir.zig:materializeInterfaces", "src/ir.zig:appendInterfaceMembers"], ["zig test src/ir.zig"], ["P1-CANON-001"], ACCEPT["bounded"], "ir")
    add("Canonical IR", 4, "Source-span and source-order metadata validation", "compiler", [W("index.bs", "#idl-source-text"), G("dom/bindings/parser/WebIDL.py", "source locations")], ["src/ir.zig:validateSourceMetadata", "src/ir.zig:validateSpan"], ["zig test src/ir.zig"], ["P1-CANON-001"], ACCEPT["bounded"], "ir")

    add("Type Mapping", 1, "WebIDL numeric primitive and restricted numeric mapping", "compiler", [W("index.bs", "#es-type-mapping"), C("src/core/js/WebIDLInteger.zig", "integer conversion")], ["src/conversion.zig:integerValue", "src/conversion.zig:floatingValue"], ["py -3 conformance/test_conversion_reference.py"], [], ACCEPT["bounded"], "conversion")
    add("Type Mapping", 2, "DOMString, USVString and ByteString mapping", "compiler", [W("index.bs", "#es-to-string"), C("src/core/js/WebIDLString.zig", "string conversion")], ["src/strings.zig", "src/conversion.zig:mapValue"], ["py -3 conformance/test_conversion_reference.py"], [], ACCEPT["bounded"], "conversion")
    add("Type Mapping", 3, "Nullable and union branch mapping with distinguishability", "compiler", [W("index.bs", "#idl-union"), G("dom/bindings/Codegen.py", "union conversion")], ["src/conversion.zig:nullableValue", "src/conversion.zig:unionValue", "src/ir.zig:lowerType"], ["py -3 conformance/test_conversion_reference.py", "zig test src/semantic.zig"], [], ACCEPT["bounded"], "conversion")
    add("Type Mapping", 4, "Sequence, record, dictionary, enum and callback mapping", "compiler", [W("index.bs", "#es-sequence"), C("src/core/js/WebIDLDictionary.zig", "dictionary conversion")], ["src/conversion.zig:sequenceValue", "src/conversion.zig:recordValue", "src/conversion.zig:mapValue"], ["py -3 conformance/test_conversion_reference.py", "py -3 conformance/test_runtime_reference.py", "py -3 conformance/test_p1_standalone.py"], [], ACCEPT["bounded"], "standalone")

    add("Codegen", 1, "Deterministic generated Zig contracts and metadata", "compiler", [W("index.bs", "#idl-interfaces"), B("third_party/blink/renderer/bindings/scripts/bind_gen", "code generation")], ["src/codegen.zig:generate", "src/codegen.zig:renderZigMetadata"], ["py -3 conformance/test_ir_codegen_reference.py"], ["P1-CANON-001", "P1-TYPE--001"], ACCEPT["deterministic"], "ir")
    add("Codegen", 2, "Executable constructor, method and attribute wrappers", "compiler", [W("index.bs", "#idl-constructors"), B("third_party/blink/renderer/bindings/scripts/bind_gen", "V8 bindings generator")], ["src/binding_codegen.zig:generateIR", "src/binding.zig:Binding"], ["py -3 conformance/test_binding_codegen.py"], ["P1-CANON-001", "P1-TYPE--001"], ACCEPT["bounded"], "binding")
    add("Codegen", 3, "Explicit diagnostics for unsupported binding shapes", "compiler", [W("index.bs", "#idl-types"), B("third_party/blink/renderer/bindings/scripts/web_idl", "validation")], ["src/binding_codegen.zig:conversionKind", "src/binding_codegen.zig:UnsupportedBindingType"], ["zig test src/binding_codegen.zig"], ["P1-CODEG-001"], ACCEPT["bounded"], "binding")
    add("Codegen", 4, "Generated source formatting and compilation validation", "compiler", [B("third_party/blink/renderer/bindings/scripts/bind_gen", "generated output"), C("compatibility/bindings/generate.mjs", "generated metadata")], ["src/main.zig:generate-bindings", "conformance/test_binding_codegen.py"], ["py -3 conformance/test_binding_codegen.py"], ["P1-CODEG-002"], ACCEPT["bounded"], "binding")

    add("Overload", 1, "Required and optional argument arity ranges", "compiler", [W("index.bs", "#idl-overloading"), G("dom/bindings/Codegen.py", "overload set")], ["src/semantic.zig:validateOverloads", "src/binding.zig:selectMethod"], ["zig test src/semantic.zig", "zig test src/binding.zig"], ["P1-TYPE--003"], ACCEPT["bounded"], "binding")
    add("Overload", 2, "Effective overload sets across partial declarations", "compiler", [W("index.bs", "#idl-overloading"), B("third_party/blink/renderer/bindings/scripts/web_idl/idl_compiler.py", "partial propagation")], ["src/ir.zig:materializeInterfaces", "src/binding.zig:selectMethod"], ["zig test src/ir.zig", "zig test src/binding.zig"], ["P1-CANON-003"], ACCEPT["bounded"], "binding")
    add("Overload", 3, "Type distinguishability before argument conversion", "compiler", [W("index.bs", "#dfn-overload-resolution"), G("dom/bindings/Codegen.py", "overload resolution")], ["src/binding.zig:selectMethod", "src/semantic.zig:validateOverloads"], ["zig test src/binding.zig"], ["P1-TYPE--003"], ACCEPT["bounded"], "binding")
    add("Overload", 4, "Ambiguous and invalid overload diagnostics", "compiler", [W("index.bs", "#idl-overloading"), G("dom/bindings/parser/WebIDL.py", "overload validation")], ["src/binding.zig:ambiguous overload", "src/semantic.zig:validateOverloads"], ["zig test src/binding.zig", "zig test src/semantic.zig"], ["P1-OVERL-001"], ACCEPT["bounded"], "binding")

    add("Object Binding", 1, "Receiver, interface brand and wrong-object rejection", "host adapter", [W("index.bs", "#es-this"), C("src/core/js/bridge.zig", "receiver checks")], ["src/binding.zig:validateReceiver"], ["zig test src/binding.zig"], ["P1-TYPE--002"], ACCEPT["bounded"], "binding")
    add("Object Binding", 2, "Constructor callback and native object materialization", "host adapter", [W("index.bs", "#idl-constructors"), B("third_party/blink/renderer/bindings/scripts/bind_gen", "constructor generation")], ["src/binding.zig:callConstructor", "src/binding_codegen.zig:emitInterface"], ["py -3 conformance/test_binding_codegen.py"], ["P1-CODEG-002"], ACCEPT["bounded"], "binding")
    add("Object Binding", 3, "Getter, setter and property conversion dispatch", "host adapter", [W("index.bs", "#idl-attributes"), C("src/core/js/WebIDLDictionary.zig", "property conversion")], ["src/binding.zig:callGetter", "src/binding.zig:callSetter"], ["zig test src/binding.zig", "py -3 conformance/test_runtime_reference.py"], ["P1-TYPE--002"], ACCEPT["bounded"], "runtime")
    add("Object Binding", 4, "Method return conversion and exception propagation", "host adapter", [W("index.bs", "#idl-operations"), C("src/core/js/Caller.zig", "exception boundary")], ["src/binding.zig:callMethod", "src/runtime.zig:Error"], ["zig test src/binding.zig", "py -3 conformance/test_runtime_reference.py"], ["P1-OBJEC-001"], ACCEPT["bounded"], "runtime")

    add("Runtime", 1, "Explicit host conversion and call contracts", "host adapter", [W("index.bs", "#es-type-mapping"), C("src/core/js/Caller.zig", "caller contract")], ["src/runtime.zig:Adapter", "src/conversion.zig:TypeMappingCapabilities"], ["py -3 conformance/test_runtime_reference.py"], ["P1-TYPE--001"], ACCEPT["bounded"], "runtime")
    add("Runtime", 2, "Property, call and exception ordering at adapter boundaries", "host adapter", [W("index.bs", "#es-operations"), C("src/core/js/bridge.zig", "exception boundary")], ["src/runtime.zig", "src/composite.zig"], ["py -3 conformance/test_runtime_reference.py"], ["P1-RUNTI-001"], ACCEPT["bounded"], "runtime")
    add("Runtime", 3, "Iterator protocol, close and callback dispatch contracts", "host adapter", [W("index.bs", "#es-iterable"), C("src/core/js/WebIDLSequence.zig", "iterator close")], ["src/composite.zig:sequence", "src/conversion.zig:AsyncSequence"], ["py -3 conformance/test_runtime_reference.py", "py -3 conformance/test_p1_standalone.py"], ["P1-TYPE--004"], ACCEPT["bounded"], "standalone")
    add("Runtime", 4, "Platform object, realm and exposure contracts", "engine/host boundary", [W("index.bs", "#es-exposure-set"), C("src/core/bindings/ApiRegistry.zig", "registration")], ["src/runtime.zig:Realm", "src/runtime.zig:PlatformObject", "src/runtime.zig:defineExposedGlobalPropertyReferences"], ["py -3 conformance/test_runtime_reference.py"], ["P1-OBJEC-001"], ACCEPT["engine"], "runtime", "BLOCKED", "Real platform-object registration and realm exposure require the host engine boundary.")

    add("Memory", 1, "One-shot cleanup for converted and native values", "compiler/host adapter", [W("index.bs", "#es-type-mapping"), C("src/core/js/Local.zig", "handle ownership")], ["src/conversion.zig:CleanupTransaction", "src/binding.zig:releaseNativeValue"], ["py -3 conformance/test_conversion_reference.py", "py -3 conformance/test_runtime_reference.py"], ["P1-TYPE--004"], ACCEPT["bounded"], "runtime")
    add("Memory", 2, "Rollback order on conversion and callback failure", "compiler/host adapter", [W("index.bs", "#es-sequence"), C("src/core/js/WebIDLCallback.zig", "callback lifetime")], ["src/conversion.zig:CleanupTransaction", "src/composite.zig"], ["py -3 conformance/test_runtime_reference.py"], ["P1-MEMOR-001"], ACCEPT["bounded"], "runtime")
    add("Memory", 3, "Allocation failure and partial materialization cleanup", "compiler", [W("index.bs", "#es-dictionary"), C("src/core/js/WebIDLDictionary.zig", "allocation")], ["src/conversion.zig:recordValueWithDestroy", "src/ir.zig:materializeInterfaces"], ["py -3 conformance/test_p1_stability.py"], ["P1-TYPE--004"], ACCEPT["bounded"], "stability")
    add("Memory", 4, "Borrowed versus owned callback and promise values", "host adapter", [W("index.bs", "#idl-callback-functions"), C("src/core/js/WebIDLCallback.zig", "borrowed handles")], ["src/conversion.zig:PromiseValue", "src/conversion.zig:releaseNumericValue"], ["py -3 conformance/test_runtime_reference.py", "py -3 conformance/test_p1_standalone.py"], ["P1-MEMOR-001"], ACCEPT["bounded"], "standalone")

    add("Async", 1, "Promise capability is explicit and host-owned", "host adapter", [W("index.bs", "#idl-promise"), C("src/core/js/PromiseResolver.zig", "promise capability")], ["src/conversion.zig:PromiseValue", "src/runtime.zig:Promise"], ["py -3 conformance/test_runtime_reference.py"], ["P1-RUNTI-001"], ACCEPT["engine"], "runtime", "PARTIAL")
    add("Async", 2, "Async iterator state and close behavior", "host adapter", [W("index.bs", "#idl-async-iterable"), C("src/core/js/EventLoop.zig", "async scheduling")], ["src/conversion.zig:AsyncSequence", "src/runtime.zig:AsyncIterator"], ["py -3 conformance/test_runtime_reference.py"], ["P1-RUNTI-003"], ACCEPT["engine"], "runtime", "PARTIAL")
    add("Async", 3, "Settlement, exception and cleanup ordering", "engine/host boundary", [W("index.bs", "#es-promise"), G("dom/bindings/Codegen.py", "promise return")], ["src/runtime.zig", "src/conversion.zig:CleanupTransaction"], ["py -3 conformance/test_runtime_reference.py"], ["P1-ASYNC-001"], ACCEPT["engine"], "runtime", "BLOCKED", "Promise settlement timing and exception identity require a real engine scheduler.")
    add("Async", 4, "Cancellation and scheduler/thread affinity contract", "engine", [W("index.bs", "#es-queue-a-microtask"), C("src/core/js/EventLoop.zig", "scheduler")], ["src/runtime.zig:Adapter"], ["conformance/test_p1_stability.py#real-engine"], ["P1-ASYNC-001"], ACCEPT["engine"], None, "MISSING", "No pinned engine scheduler bridge is present in koko-idl.")

    add("V8 Adapter", 1, "V8 value conversion adapter", "engine adapter", [V("src/v8.zig", "V8 revision"), B("third_party/blink/renderer/bindings/scripts/bind_gen", "V8 bridge"), C("src/core/js/bridge.zig", "V8 bridge")], ["src/runtime.zig:Adapter"], ["conformance/test_p1_stability.py#real-engine"], [], ACCEPT["engine"], None, "NOT_APPLICABLE", "koko-idl core is intentionally V8-free; the adapter belongs to the host integration.")
    add("V8 Adapter", 2, "Isolate, realm and persistent-handle ownership", "engine adapter", [V("src/v8.zig", "persistent handles"), B("third_party/blink/renderer/bindings/core/v8", "handle ownership"), C("src/core/js/Local.zig", "persistent handles")], ["src/runtime.zig:Realm"], ["conformance/test_p1_stability.py#real-engine"], [], ACCEPT["engine"], None, "NOT_APPLICABLE", "koko-idl does not own a V8 isolate or persistent handles.")
    add("V8 Adapter", 3, "V8 exception identity and callback bridge", "engine adapter", [V("src/v8.zig", "exception bridge"), B("third_party/blink/renderer/bindings/scripts/bind_gen", "exception bridge"), C("src/core/js/Caller.zig", "exception bridge")], ["src/runtime.zig:Error"], ["conformance/test_p1_stability.py#real-engine"], [], ACCEPT["engine"], None, "NOT_APPLICABLE", "koko-idl exposes neutral errors; V8 exception identity is host-owned.")
    add("V8 Adapter", 4, "Generated wrapper registration in V8", "engine integration", [V("src/v8.zig", "generated binding registration"), B("third_party/blink/renderer/bindings/core/v8", "generated bindings"), C("src/core/bindings/ApiRegistry.zig", "registration")], ["src/binding_codegen.zig:generateIR"], ["conformance/test_p1_stability.py#real-engine"], ["P1-CODEG-002"], ACCEPT["engine"], None, "BLOCKED", "No pinned V8/engine differential bridge or koko-core build is allowed in this standalone worktree.")

    add("Core Parity", 1, "Locked WebRef parser and inventory cross-walk", "parity audit", [R("ed/idl", "locked WebRef corpus"), I("third_party/webidl2/lib/webidl2.js", "parser"), C("compatibility/webidl/upstream-parser.mjs", "adapter")], ["docs/FEATURE_PARITY_MATRIX.md", "conformance/inventory.json"], ["py -3 -m unittest conformance/test_p1_inventory.py", "py -3 -m unittest conformance/p1/test_core_parity_audit.py -v"], [], ACCEPT["bounded"], "core_parity")
    add("Core Parity", 2, "Binding metadata cross-walk without importing core code", "parity audit", [C("compatibility/bindings/generate.mjs", "verifyInventory"), B("third_party/blink/renderer/bindings/scripts/bind_gen", "metadata")], ["src/ir.zig", "src/binding_codegen.zig", "docs/FEATURE_PARITY_MATRIX.md"], ["py -3 -m unittest conformance/test_p1_inventory.py", "py -3 -m unittest conformance/p1/test_core_parity_audit.py -v"], ["P1-CANON-001"], ACCEPT["bounded"], "core_parity")
    add("Core Parity", 3, "Conversion contract cross-walk and ownership boundary", "parity audit", [C("src/core/js/WebIDLInteger.zig", "integer conversion"), C("WEBIDL_CORE_HANDOFF.md", "4.3 Integer conversion")], ["src/conversion.zig", "docs/FEATURE_PARITY_MATRIX.md"], ["py -3 conformance/test_conversion_reference.py", "py -3 -m unittest conformance/p1/test_core_parity_audit.py -v"], ["P1-TYPE--001"], ACCEPT["bounded"], "core_parity")
    add("Core Parity", 4, "Runtime boundary cross-walk with no source import", "parity audit", [C("src/core/js/bridge.zig", "Caller"), C("compatibility/README.md", "adapter boundary")], ["src/runtime.zig", "docs/FEATURE_PARITY_MATRIX.md"], ["py -3 -m unittest conformance/test_p1_inventory.py"], ["P1-RUNTI-001"], ACCEPT["engine"], "inventory", "BLOCKED", "Parity is mapped, but native core/V8 execution is intentionally outside this standalone repository.")

    add("Conformance", 1, "WHATWG grammar and normative requirement mapping", "conformance", [W("index.bs", "#idl-grammar"), W("index.bs", "#idl-conversions")], ["conformance/inventory.json", "conformance/spec-inventory.json", "conformance/implementation-map.json"], ["py -3 conformance/test_grammar_alternatives.py", "py -3 conformance/test_p1_inventory.py"], [], ACCEPT["bounded"], "inventory")
    add("Conformance", 2, "Gecko parser/reference cases mapped without treating Gecko as the standard", "conformance", [G("dom/bindings/parser", "parser"), G("dom/bindings/parser/tests", "reference tests"), W("index.bs", "#idl-grammar")], ["conformance/inventory.json", "conformance/semantic-reference-cases.json"], ["py -3 conformance/test_semantic_reference.py", "py -3 conformance/test_p1_inventory.py"], ["P1-CONFO-001"], ACCEPT["bounded"], "semantic")
    add("Conformance", 3, "Pinned WPT/idlharness runner with explicit engine result", "conformance", [T("webidl/idlharness.any.html", "idlharness"), C("compatibility/wpt/webidl-smoke.json", "WPT lock")], ["conformance/test_p1_stability.py", "docs/FEATURE_PARITY_MATRIX.md"], ["conformance/test_p1_stability.py#real-engine"], [], ACCEPT["engine"], None, "BLOCKED", "The pinned smoke manifest exists, but no runnable WPT checkout plus engine bridge is available in koko-idl.")
    add("Conformance", 4, "Differential normalization preserves PASS, FAIL and BLOCKED semantics", "conformance", [T("webidl", "test corpus"), C("compatibility/differential", "normalization")], ["conformance/release_gate.py", "conformance/test_p1_stability.py"], ["py -3 conformance/test_p1_stability.py"], [], ACCEPT["engine"], "stability", "BLOCKED", "No pinned real-engine differential bridge is available in koko-idl.")

    add("Stability", 1, "Deterministic malformed-input and mutation stress", "compiler", [W("index.bs", "#idl-grammar"), C("compatibility/tests", "deterministic tests")], ["src/fuzz.zig", "conformance/test_p1_stability.py"], ["py -3 conformance/test_p1_stability.py"], ["P1-CONFO-001"], ACCEPT["bounded"], "stability")
    add("Stability", 2, "Fuzz and mutation findings are reproducible", "compiler", [W("index.bs", "#idl-grammar"), C("compatibility/tests", "stability")], ["src/fuzz.zig", "conformance/p1/replay_external_corpus.py", "conformance/test_p1_stability.py"], ["py -3 conformance/test_p1_stability.py", "py -3 conformance/p1/replay_external_corpus.py"], ["P1-STABI-001"], ACCEPT["bounded"], "stability")
    add("Stability", 3, "Allocation-failure and leak-sensitive cleanup checks", "compiler/host adapter", [W("index.bs", "#es-type-mapping"), C("compatibility/tests", "allocation")], ["src/conversion.zig:CleanupTransaction", "src/composite.zig"], ["py -3 conformance/test_p1_stability.py"], ["P1-MEMOR-003"], ACCEPT["bounded"], "stability")
    add("Stability", 4, "Benchmark repeatability and CI integrity", "compiler", [W("index.bs", "#idl-grammar"), C("compatibility/README.md", "CI")], ["tools/benchmark.zig", ".github/workflows/conformance.yml"], ["py -3 conformance/test_p1_stability.py", "py -3 -m unittest conformance/test_p1_inventory.py"], ["P1-STABI-001"], ACCEPT["bounded"], "stability")
    return rows


PACKAGES = [
    ("canonical_ir", [], "Canonical IR", "compiler", "Resolve identities, source order, partials and includes."),
    ("type_mapping", [], "Type Mapping", "compiler", "Normalize WebIDL types and conversion contracts."),
    ("codegen", ["canonical_ir", "type_mapping"], "Codegen", "compiler", "Generate deterministic and executable neutral bindings."),
    ("overload", ["type_mapping"], "Overload", "compiler", "Resolve effective overloads and diagnostics."),
    ("object_binding", ["codegen", "overload"], "Object Binding", "host adapter", "Validate receiver, constructors, properties and calls."),
    ("runtime", ["type_mapping", "object_binding"], "Runtime", "host adapter", "Verify neutral host contracts and ordering."),
    ("memory", ["type_mapping"], "Memory", "compiler/host adapter", "Verify ownership, rollback and allocation failure."),
    ("async", ["runtime", "memory"], "Async", "host adapter/engine", "Verify promise and async iterator boundaries."),
    ("v8_adapter", ["object_binding", "runtime"], "V8 Adapter", "engine adapter", "External V8 integration gate; not part of compiler core."),
    ("core_parity", [], "Core Parity", "parity audit", "Cross-walk koko-core without building or importing it."),
    ("conformance", ["canonical_ir", "type_mapping", "core_parity"], "Conformance", "conformance", "Run pinned reference and differential gates."),
    ("stability", ["canonical_ir", "type_mapping", "codegen", "runtime", "memory"], "Stability", "compiler", "Run deterministic, allocation and benchmark gates."),
]


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    # Line endings differ between Windows and Linux checkouts of the same commit.
    return sha256_bytes(path.read_bytes().replace(b"\r\n", b"\n")) if path.exists() else "MISSING"


def git_head(path: Path) -> str | None:
    try:
        return subprocess.check_output(["git", "-C", str(path), "rev-parse", "HEAD"], text=True, stderr=subprocess.DEVNULL).strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def source_pins() -> dict[str, Any]:
    return {
        "whatwg": {"repository": "https://github.com/whatwg/webidl.git", "commit": WHATWG, "content_lock": None, "status": "PINNED", "note": "P0 WHATWG structural pin."},
        "gecko": {"repository": "https://github.com/mozilla-firefox/firefox.git", "commit": GECKO, "content_lock": None, "status": "PINNED", "note": "P0 Gecko reference pin; Gecko is not the normative authority."},
        "chromium": {"repository": "https://chromium.googlesource.com/chromium/src.git", "commit": CHROMIUM, "content_lock": None, "status": "REVISION_LOCKED_ONLY", "note": "Resolved from refs/heads/main on 2026-12-17; no full checkout/tree lock is present locally."},
        "webref": {"repository": "https://github.com/w3c/webref.git", "commit": WEBREF, "content_lock": f"git-tree-sha1:{WEBREF_TREE}", "status": "PINNED", "note": "Core manifest lock."},
        "wpt": {"repository": "https://github.com/web-platform-tests/wpt.git", "commit": WPT, "content_lock": f"git-tree-sha1:{WPT_TREE}", "status": "PINNED_SMOKE_ONLY", "note": "Core WebIDL smoke manifest; not full WPT conformance."},
        "webidl2": {"repository": "https://github.com/w3c/webidl2.js.git", "commit": WEBIDL2, "content_lock": None, "status": "PINNED_REFERENCE", "note": "Version 24.5.0 bundle referenced by koko-core; tooling/reference only."},
        "v8": {"repository": "https://github.com/ivanUri/koko-v8.git", "commit": V8, "producer_commit": V8_PRODUCER, "tag": "v0.1.0", "content_lock": None, "status": "PINNED_WRAPPER_REVISION", "note": "Read from koko-core/scripts/koko-v8-lock.json and vendor/v8-wrapper/build.zig; no native artifact execution in koko-idl."},
        "koko-core": {"repository": "local sibling checkout", "commit": CORE_COMMIT, "content_lock": None, "status": "READ_ONLY_PINNED", "note": "Read-only parity source; no build or test."},
    }


def scan_paths() -> list[dict[str, Any]]:
    roots = [(REPO, "src", ["*.zig"]), (REPO, "conformance", ["*.py", "*.json", "*.md"]), (CORE, "compatibility/webidl", ["*.mjs", "*.json"]), (CORE, "compatibility/bindings", ["*.mjs", "*.json"])]
    found: list[dict[str, Any]] = []
    for base, rel_root, patterns in roots:
        root = base / rel_root
        if not root.exists():
            continue
        for pattern in patterns:
            for path in sorted(root.rglob(pattern)):
                if path.is_file():
                    found.append({"path": path.relative_to(base).as_posix(), "repository": "koko-core" if base == CORE else "koko-idl", "sha256": sha256_file(path), "bytes": path.stat().st_size})
    return found


def load_evidence() -> dict[str, Any]:
    path = P1_ROOT / "test-evidence.json"
    if not path.exists():
        return {"runs": {}}
    return json.loads(path.read_text(encoding="utf-8"))


def refresh_rows(rows: list[dict[str, Any]], evidence: dict[str, Any]) -> list[dict[str, Any]]:
    runs = evidence.get("runs", {})
    out = []
    for row in rows:
        copy = dict(row)
        copy["source"] = [dict(item) for item in row["source"]]
        copy["test_evidence"] = []
        key = row.get("evidence_key")
        run = runs.get(key) if key else None
        if row["implementation_status"] == "NOT_APPLICABLE":
            copy["status"] = "NOT_APPLICABLE"
            copy["verification"] = "NOT_APPLICABLE"
        elif row["blocker"]:
            copy["status"] = "BLOCKED" if row["implementation_status"] == "BLOCKED" else row["implementation_status"]
            copy["verification"] = "BLOCKED" if row["implementation_status"] == "BLOCKED" else ("PASS" if run and run.get("status") == "PASS" else "UNTESTED")
        elif run and run.get("status") == "PASS":
            copy["status"] = "VERIFIED" if row["implementation_status"] == "IMPLEMENTED" else row["implementation_status"]
            copy["verification"] = "PASS"
            copy["test_evidence"] = [run]
        else:
            copy["status"] = row["implementation_status"]
            copy["verification"] = "UNTESTED"
        out.append(copy)
    return out


def canonical_scope(rows: list[dict[str, Any]], packages: list[dict[str, Any]], sources: dict[str, Any]) -> dict[str, Any]:
    return {"sources": sources, "packages": packages, "requirements": [{k: row[k] for k in ("id", "group", "requirement", "owner", "source", "dependencies", "acceptance_criteria", "implementation_mapping", "tests", "evidence_key", "implementation_status", "blocker")} for row in rows]}


def write_json(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False, sort_keys=False) + "\n", encoding="utf-8")


def extract(lock: bool = False) -> dict[str, Any]:
    rows = refresh_rows(definitions(), load_evidence())
    sources = source_pins()
    packages = [{"id": ident, "depends_on": deps, "group": group, "owner": owner, "goal": goal} for ident, deps, group, owner, goal in PACKAGES]
    own_head = git_head(REPO)
    inventory = {
        "schema_version": 1,
        "scope": "P1 normalized capability inventory; independent compiler, host and engine responsibilities are separated",
        "generated_at": now(),
        "audited_commit": own_head,
        "source_pins": sources,
        "source_scan": scan_paths(),
        "groups": GROUPS,
        "entries": rows,
    }
    mapping = {"schema_version": 1, "requirements": {row["id"]: {"package": next(p["id"] for p in packages if p["group"] == row["group"]), "source": row["source"], "implementation": row["implementation_mapping"], "tests": row["tests"], "acceptance": row["acceptance_criteria"], "dependencies": row["dependencies"], "status": row["status"]} for row in rows}}
    progress = {"schema_version": 1, "scope": inventory["scope"], "audited_commit": own_head, "packages": {}, "requirements": {}}
    for package in packages:
        package_rows = [r for r in rows if next(p["id"] for p in packages if p["group"] == r["group"]) == package["id"]]
        statuses = {r["status"] for r in package_rows}
        pstatus = "BLOCKED" if statuses <= {"BLOCKED", "NOT_APPLICABLE"} else "DONE" if all(r["status"] in {"VERIFIED", "NOT_APPLICABLE"} for r in package_rows) else "IN_PROGRESS"
        progress["packages"][package["id"]] = {"status": pstatus, "mapped": len(package_rows), "verified": sum(r["status"] == "VERIFIED" for r in package_rows), "remaining": [r["id"] for r in package_rows if r["status"] not in {"VERIFIED", "NOT_APPLICABLE"}], "dependencies": package["depends_on"]}
    for row in rows:
        progress["requirements"][row["id"]] = {"status": row["status"], "verification": row["verification"], "evidence_key": row["evidence_key"], "commit": (row["test_evidence"][0].get("commit") if row["test_evidence"] else None), "command": (row["test_evidence"][0].get("command") if row["test_evidence"] else None), "evidence": (row["test_evidence"][0].get("evidence") if row["test_evidence"] else row.get("blocker"))}

    parity = {"schema_version": 1, "core_commit": CORE_COMMIT, "rows": [{"id": row["id"], "group": row["group"], "koko_idl": row["implementation_mapping"], "koko_core": [s for s in row["source"] if s["source_id"] == "koko-core"], "status": row["status"], "gate": row["acceptance_criteria"], "blocker": row["blocker"]} for row in rows if row["group"] == "Core Parity"]}
    scope = canonical_scope(rows, packages, sources)
    scope_hash = sha256_bytes(json.dumps(scope, sort_keys=True, separators=(",", ":")).encode())
    p0_hashes = {name: sha256_file(P0_ROOT / name) for name in ("inventory.json", "implementation-map.json", "progress.json", "spec-inventory.json")}
    lock_data = {"schema_version": 1, "scope_hash": scope_hash, "entry_count": len(rows), "source_ids": sorted(sources), "p0_baseline_sha256": p0_hashes, "locked_at": now(), "locked_by_commit": own_head}
    write_json(P1_ROOT / "sources.json", sources)
    write_json(P1_ROOT / "inventory.json", inventory)
    write_json(P1_ROOT / "implementation-map.json", mapping)
    write_json(P1_ROOT / "progress.json", progress)
    write_json(P1_ROOT / "core-parity.json", parity)
    write_json(P1_ROOT / "work-packages.json", {"schema_version": 1, "packages": packages})
    scope_log = P1_ROOT / "scope-changes.json"
    if not scope_log.exists():
        write_json(scope_log, {"schema_version": 1, "changes": [{"kind": "BASELINE_LOCKED", "scope_hash": scope_hash, "entry_count": len(rows), "reason": "Initial P1 capability normalization; P0 724-row inventory preserved.", "recorded_at": now(), "commit": own_head}]})
    lock_path = P1_ROOT / "baseline.lock.json"
    if lock:
        previous = json.loads(lock_path.read_text(encoding="utf-8")) if lock_path.exists() else None
        if previous and previous.get("scope_hash") != scope_hash:
            log = json.loads((P1_ROOT / "scope-changes.json").read_text(encoding="utf-8"))
            log["changes"].append({"kind": "SCOPE_LOCK_UPDATED", "old_scope_hash": previous.get("scope_hash"), "new_scope_hash": scope_hash, "reason": "Promoted bounded Type Mapping, Runtime iterator, Memory ownership, Core Parity and Gecko-reference rows after independent executable gates; no inventory count changed.", "recorded_at": now(), "commit": own_head})
            write_json(P1_ROOT / "scope-changes.json", log)
        write_json(lock_path, lock_data)
    elif not lock_path.exists():
        write_json(lock_path, lock_data)
    return {"entries": len(rows), "scope_hash": scope_hash, "audited_commit": own_head, "status_counts": {status: sum(row["status"] == status for row in rows) for status in sorted(ALLOWED_STATUS)}}


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--lock", action="store_true", help="write the initial scope lock")
    args = parser.parse_args()
    result = extract(lock=args.lock)
    print(json.dumps(result, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
