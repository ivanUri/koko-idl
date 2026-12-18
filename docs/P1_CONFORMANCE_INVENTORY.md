# Koko-IDL P1 conformance inventory

This document describes the machine-readable P1 baseline in
`conformance/p1/`. It is a capability inventory, not a count of Blink files,
functions, or classes. The extractor normalizes related implementation details
into independently acceptable requirements and retains every upstream source
anchor on each row.

## Commands

Run from the repository root:

```text
py -3 conformance/p1/workflow_p1.py extract
py -3 conformance/p1/workflow_p1.py validate
py -3 conformance/p1/workflow_p1.py status
py -3 conformance/p1/workflow_p1.py next
py -3 conformance/p1/workflow_p1.py test
py -3 conformance/p1/workflow_p1.py checkpoint --package canonical_ir --note "..."
```

`test` records command, commit, exit code and an output digest in
`conformance/p1/test-evidence.json`, then refreshes the inventory. A row is
`VERIFIED` only when its mapped command actually exits zero and the evidence
record points to an existing commit. `PARTIAL` means that the standalone
implementation or adapter covers only a bounded subset. `BLOCKED` means that a
real-engine/WPT bridge is required and is not silently replaced by a mock.
`NOT_APPLICABLE` is reserved for V8 ownership that intentionally does not
belong in the V8-free compiler core. `MISSING`, `STUB`, and `FAILED` are kept as
explicit audit states even when their current count is zero.

## Baseline scope

The extracted baseline contains 48 capabilities: four rows in each of the
twelve requested groups — Canonical IR, Type Mapping, Codegen, Overload,
Object Binding, Runtime, Memory, Async, V8 Adapter, Core Parity, Conformance,
and Stability. The number is an extractor result from the normalized taxonomy,
not a target chosen to imply completion. The scope hash is locked in
`baseline.lock.json`; changing a requirement, source anchor, dependency or
acceptance criterion requires an explicit scope-lock update and a recorded
scope-change entry.

The current executable run recorded in `test-evidence.json` produced the
following real status counts: **35 VERIFIED, 3 PARTIAL, 6 BLOCKED, 1 MISSING,
3 NOT_APPLICABLE, 0 FAILED, and 0 STUB**. Thus 10 applicable rows remain
outside VERIFIED after excluding the three intentionally NOT_APPLICABLE
V8-core rows. Group progress is: Canonical IR 4/4, Type Mapping 4/4, Codegen
4/4, Overload 4/4, Object Binding 4/4, Runtime 3/4, Memory 4/4, Async 0/4,
V8 Adapter 0/4 (three NOT_APPLICABLE), Core Parity 3/4, Conformance 2/4, and
Stability 3/4. The additional standalone, core-parity and semantic gates are
recorded with commit and output digests; no engine-only row was promoted.

The executable P1 commands all exited zero under the pinned Zig 0.17.1
toolchain: inventory, conversion, runtime, IR/codegen, generated binding
smoke, standalone Type/Memory gates, core-parity audit, semantic reference
cases, and stability. The real-engine and WPT rows remain blocked because no
pinned bridge was available; the test runner records that state explicitly.

P0 remains separate and unchanged: its `inventory.json` has 719 concrete
entries and its `progress.json` retains the 724-row denominator. P1 files never
replace or rewrite those ledgers.

## Source locks

| Source | Revision | Lock state |
| --- | --- | --- |
| WHATWG WebIDL | `99ebca57cfef5f0e751c4171e46bff011b52278d` | pinned |
| Gecko | `e2c6354c87ff8366ceaea959a7726221ca630341` | pinned reference |
| Chromium Blink/V8 bindings | `6058f1126da77b5ea995ee87c8c1d0b3ca9d180e` | revision locked; tree unavailable locally |
| WebRef | `fbf4756ee9a95eedf4ef55a3286b6f8b1c7d8731` | commit + tree locked |
| WPT WebIDL smoke | `8443715216f9912d4269ee388b216f279a308a1f` | commit + tree locked; smoke only |
| WebIDL2.js | `e6d8ab852ec4e76596f6e308eb7f2efc8b613bfd` | pinned reference bundle |
| koko-v8/V8 wrapper | `83c15b5eaa4150e2ea9151923c0cb917be0e5d2a` (producer `b1dd66f857c91b70cbf1858fc301c8ac4e1ac69a`) | wrapper revision pinned; native artifact not executed |
| koko-core | `1921dc28a91e22722d02b853260889c759c39e30` | read-only local parity pin |

Chromium/Blink/V8 has no materialized checkout or canonical tree lock in the
current workspace. That is deliberately represented as `REVISION_LOCKED_ONLY`
and is a P1 source-integrity blocker, not a fabricated PASS. The same rule
applies to WPT execution: the smoke manifest is pinned, but a real WPT runner,
engine binary and differential bridge are still required.

## Parallel work packages and exit criteria

The dependency graph is in `conformance/p1/work-packages.json`. The independent
starting packages are Canonical IR, Type Mapping and Core Parity. Codegen and
Overload can proceed once their local prerequisites are reviewed; Memory can
proceed with Type Mapping. Object Binding, Runtime, Async, external V8 and
WPT/differential conformance follow their actual boundaries. Stability can run
against every bounded standalone package without building koko-core.

P1 ends only when every row is either VERIFIED with reproducible evidence or
explicitly accepted as NOT_APPLICABLE by the ownership boundary, and no
BLOCKED/PARTIAL/MISSING/FAILED row remains in the declared release scope.
The final acceptance additionally requires a pinned real-engine bridge,
generated wrapper execution, WPT/idlharness results, allocation/leak checks,
deterministic output, and CI integrity. No koko-core build is part of the
standalone P1 inventory baseline.
