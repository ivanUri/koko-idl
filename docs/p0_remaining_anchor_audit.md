# P0 remaining-anchor audit

This bounded audit records the 27 P0 entries that remain `UNTESTED`. It does
not edit `conformance/inventory.json`, `conformance/progress.json`, or
`conformance/implementation-map.json`, and it does not promote any entry to
`PASS`.

Reference source: WHATWG WebIDL commit
`99ebca57cfef5f0e751c4171e46bff011b52278d`.

## Scope-only section anchors

These entries identify specification sections, not independently executable
algorithms. They record scope and the closest local coverage without treating
a section-level test as conformance evidence.

| ID | Pinned line | Audit result | Local coverage / limitation |
|---|---:|---|---|
| `whatwg.sections.introduction` | 230 | `STRUCTURAL_SCOPE_ONLY` | Specification scope; no executable requirement by itself. |
| `whatwg.sections.idl` | 249 | `STRUCTURAL_SCOPE_ONLY` | Grammar and semantic coverage is distributed across parser and semantic tests. |
| `whatwg.sections.idl-exceptions` | 4979 | `STRUCTURAL_SCOPE_ONLY` | Exception declarations are covered by semantic/runtime tests; the section is not one assertion. |
| `whatwg.sections.idl-DOMException-error-names` | 5074 | `STRUCTURAL_SCOPE_ONLY` | Error-name definitions need host/engine integration for full binding evidence. |
| `whatwg.sections.javascript-binding` | 7169 | `ENGINE_BOUNDARY` | Runtime-neutral adapter contracts exist; no JavaScript engine is part of koko-idl. |
| `whatwg.sections.common` | 15082 | `STRUCTURAL_SCOPE_ONLY` | Common definitions are consumed by multiple implementation modules. |
| `whatwg.sections.idl-DOMException` | 15124 | `ENGINE_BOUNDARY` | Creation/serialization helpers are host contracts, not engine conformance. |
| `whatwg.sections.legacy-constructs` | 15250 | `STRUCTURAL_SCOPE_ONLY` | Legacy syntax and diagnostics are covered in parser/semantic suites. |
| `whatwg.sections.acknowledgements` | 15321 | `STRUCTURAL_SCOPE_ONLY` | Editorial section; no implementation behavior. |
| `whatwg.sections.idl-grammar` | 15424 | `STRUCTURAL_SCOPE_ONLY` | Grammar is tested by parser and grammar-alternative suites. |
| `whatwg.sections.conventions` | 15529 | `STRUCTURAL_SCOPE_ONLY` | Editorial conventions; no executable requirement by itself. |
| `whatwg.sections.conformance` | 15600 | `STRUCTURAL_SCOPE_ONLY` | Conformance policy section; it cannot be verified by a standalone parser test. |

## Algorithm-line anchors

These are grouped by the neutral implementation boundary exercised by
`tests/p0_algorithm_anchors.zig`. Grouped contract coverage proves that a
local boundary is callable and deterministic; it is not proof of complete
JavaScript-engine behavior, so the ledger remains `UNTESTED`.

| ID | Pinned line | Audit result | Local boundary / limitation |
|---|---:|---|---|
| `whatwg.algorithm_blocks.algorithm-line-707` | 707 | `COVERED_BY_NEUTRAL_CONTRACT` | Interface membership and qualified-name helpers; no engine object synthesis. |
| `whatwg.algorithm_blocks.algorithm-line-802` | 802 | `COVERED_BY_NEUTRAL_CONTRACT` | Qualified interface-name helper; no engine realm/prototype validation. |
| `whatwg.algorithm_blocks.algorithm-line-2388` | 2388 | `PARTIAL_LOCAL_COVERAGE` | toJSON metadata/semantic paths exist; generated invocation still needs engine evidence. |
| `whatwg.algorithm_blocks.algorithm-line-3825` | 3825 | `PARTIAL_LOCAL_COVERAGE` | Overload/async iterable contracts exist; host callback and promise behavior remain boundary-scoped. |
| `whatwg.algorithm_blocks.algorithm-line-3843` | 3843 | `PARTIAL_LOCAL_COVERAGE` | Optional-argument overload paths exist; engine dispatch is not claimed. |
| `whatwg.algorithm_blocks.algorithm-line-5348` | 5348 | `PARTIAL_LOCAL_COVERAGE` | DOMException-derived semantic/runtime helpers exist; native exception identity is host-owned. |
| `whatwg.algorithm_blocks.algorithm-line-10079` | 10079 | `COVERED_BY_NEUTRAL_CONTRACT` | Exposure-set intersection is tested; realm installation is outside this repo. |
| `whatwg.algorithm_blocks.algorithm-line-10094` | 10094 | `COVERED_BY_NEUTRAL_CONTRACT` | Exposure wildcard/name distinction is tested; engine exposure is not claimed. |
| `whatwg.algorithm_blocks.algorithm-line-11904` | 11904 | `ENGINE_BOUNDARY` | Interface-object creation requires JavaScript engine object semantics. |
| `whatwg.algorithm_blocks.algorithm-line-12648` | 12648 | `PARTIAL_LOCAL_COVERAGE` | Default-toJSON collection exists; property enumeration/invocation remain host-bound. |
| `whatwg.algorithm_blocks.algorithm-line-13912` | 13912 | `ENGINE_BOUNDARY` | Platform-object internal methods require engine internal slots. |
| `whatwg.algorithm_blocks.algorithm-line-13970` | 13970 | `ENGINE_BOUNDARY` | Platform-object prototype behavior requires a real engine realm. |
| `whatwg.algorithm_blocks.algorithm-line-14264` | 14264 | `PARTIAL_LOCAL_COVERAGE` | Legacy property dispatch is explicit at the adapter boundary; fallback is host-owned. |
| `whatwg.algorithm_blocks.algorithm-line-14286` | 14286 | `PARTIAL_LOCAL_COVERAGE` | Legacy indexed/named contracts exist; engine property invariants are not independently proven. |
| `whatwg.algorithm_blocks.algorithm-line-14385` | 14385 | `ENGINE_BOUNDARY` | Observable-array proxy traps require JavaScript proxy/internal-method execution. |

## Anchor-integrity blocker

The inventory records source lines through 15600, while the raw file for the
same pinned commit has a shorter line stream. The line numbers are therefore
stable inventory IDs but are not sufficient fresh executable source anchors
until the extractor is refreshed against the exact pinned artifact. This
observation is not converted into `PASS` or `FAIL`.

## Reproduction

```text
Zig 0.17.1
tests/p0_algorithm_anchors.zig: 2/2 passed
conformance/release_gate.py: 697 PASS, 27 UNTESTED, strict_ready=false
```

The standalone tests exercise runtime-neutral contracts only and intentionally
do not claim real-engine JavaScript conformance.
