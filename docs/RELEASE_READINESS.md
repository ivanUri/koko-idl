# Release readiness

Date: 2026-12-15 (Asia/Bangkok)

This document is a release gate, not a declaration of production readiness.
The standalone compiler is not production-ready while any gate below remains
`BLOCKED` or `PARTIAL`.

| Gate | Requirement | Status | Evidence / blocker |
| --- | --- | --- | --- |
| A | Reproducible build and tests | PARTIAL | Zig 0.17.1 and Debug pass with the toolchain on `PATH`; the current Windows ReleaseSafe/ReleaseFast root suites each expose one runtime failure, and ReleaseSmall root status still needs a clean CI run |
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

The generated-contract gate regenerates `calculator`, `web-platform`, and
`web-platform-full` twice, compares the raw artifacts for determinism,
normalizes and checks Zig formatting, then compiles each artifact as a
standalone test in Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall (12
compiled variants). Normalization is applied only to temporary CI files; the
raw comparison still detects nondeterministic generator output.

## Current local release-matrix result

On 2026-12-17 (Windows x86_64, Zig 0.17.1), the direct codegen suite passed
168/168 and the generated-contract stability gate passed all 12 variants.
The full root test suite passed in Debug, but ReleaseSafe and ReleaseFast each
failed one existing runtime assertion:

```text
runtime.test.collection dispatch validates forEach callability and setlike entries
expected error.TypeError, found collection result
```

The focused `src/runtime.zig` suite passes in ReleaseSmall (68/68), but the
root `zig build test -Doptimize=ReleaseSmall` command still exits non-zero and
needs a separate runtime-owner investigation. These results are recorded as a
release blocker; this stability/CI batch does not alter `src/runtime.zig`.
