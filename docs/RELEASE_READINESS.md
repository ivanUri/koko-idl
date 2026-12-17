# Release readiness

Date: 2026-12-15 (Asia/Bangkok)

This document is a release gate, not a declaration of production readiness.
The standalone compiler is not production-ready while any gate below remains
`BLOCKED` or `PARTIAL`.

| Gate | Requirement | Status | Evidence / blocker |
| --- | --- | --- | --- |
| A | Reproducible build and tests | PASS | Zig 0.17.1; four optimization modes, format, cross-builds, CLI smoke, and GitHub Actions run 44 pass on Linux and Windows |
| B | WebIDL grammar and semantic correctness | PARTIAL | 48 local tests; dictionary defaults and empty aggregate literals are covered, but current grammar and overload distinguishability remain incomplete |
| C | Conversion and ownership correctness | PARTIAL | integer/string helpers plus sequence destruction/IteratorClose and dictionary order/default/required/transaction contracts are tested; complete buffer, callback, promise, and engine lifetime behavior pending |
| D | Executable generated bindings | BLOCKED | generator emits deterministic contracts/declarations, not callable V8/koko-core wrappers |
| E | koko-core/V8 integration | BLOCKED | requires an integration branch, native V8 build, representative consumer, and runtime tests |
| F | Differential/WPT and fuzz evidence | PARTIAL | parser fuzz CI is green in run 44; pinned WebIDL2.js differential and WPT runtime suites have not run in this checkout |

## Release decision

`NO-GO` for a production release. The current branch is suitable for continued
compiler/runtime-contract development and review. It must not be described as
WebIDL-conformant or browser-runtime complete.

## Exit evidence still required

1. Complete grammar, type resolution, overload/union algorithms, and diagnostic
   recovery with upstream differential fixtures.
2. A real executable backend with receiver/brand checks, conversion, exception
   mapping, ownership, and invocation tests.
3. A koko-core integration branch with at least one migrated interface and a
   native V8 test run.
4. Pinned WebIDL2.js/WebRef/WPT runs, minimized fuzz corpus and coverage report,
   plus allocation-failure tests for all conversion paths.

## Automated stability gate

GitHub Actions runs `conformance/test_stability_reference.py` in the separate
`stability-reference` job with Zig 0.17.1. The gate compares Debug/ReleaseSafe
failure classifications and two ReleaseFast benchmark runs, including the
workload metadata, complete stage set, input checksum, stage checksums, and
suite checksum. Missing tools, failed subprocesses, or nondeterminism fail the
job with a diagnostic; they are not reported as PASS.
