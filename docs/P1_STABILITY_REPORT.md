# Koko-IDL P1 Stability Report

## Scope

This report covers the P1 release-readiness gates only. The checks do not
modify `conformance/progress.json`, `inventory.json`, or
`implementation-map.json`, and they do not build koko-core.

The executable gate is:

```text
python3 conformance/test_p1_stability.py
# Windows Python launcher: py -3 conformance/test_p1_stability.py
```

It runs the following checks:

- deterministic malformed-input stress and mutation corpus in Debug,
  ReleaseSafe, ReleaseFast, and ReleaseSmall;
- full `zig build test` regression with the required stability summaries;
- deterministic generated Zig output plus standalone compilation of all
  configured example fixtures in all four optimization modes;
- CLI-generated executable binding wrappers compiled and invoked against a
  native callback harness;
- two ReleaseFast benchmark runs with stable stage and suite checksums;
- an explicitly separate real-JavaScript-engine differential status.

## Status policy

`PASS` is used only for an executable check that ran and satisfied its
assertions. `FAIL` means an executable check ran and failed. `BLOCKED` means
the check could not provide independent evidence in this environment.

In particular, finding Node, Deno, QuickJS, or another JavaScript executable is
not a Web IDL conformance result. Unless a pinned differential bridge exists,
the real-engine check remains `BLOCKED`. Missing engine support is never turned
into a fake `PASS`.

## Latest execution

| Check | Status | Evidence |
| --- | --- | --- |
| Pinned Zig toolchain | PASS | Zig 0.17.1 |
| Stress determinism | PASS | 2,000 malformed-input iterations and 256 mutation cases, identical classification across four optimization modes |
| Full Zig regression | PASS | `zig build test`; when Zig served cached output, the gate reran `zig test src/root.zig -O Debug` with an isolated cache and observed the required stability summaries |
| Generated contracts | PASS | Deterministic output and standalone compilation in Debug, ReleaseSafe, ReleaseFast, and ReleaseSmall |
| Generated bindings | PASS | `test_binding_codegen.py` generated the calculator wrapper, formatted it, compiled it, and invoked its native method callback |
| Benchmark repeatability | PASS | Two ReleaseFast runs; all six stages and suite checksum stable |
| Real-engine differential | BLOCKED | Node v22.23.5 was detected, but no pinned Web IDL JavaScript differential bridge is part of this repository |

The `BLOCKED` engine status is an explicit limitation of the current
runtime-neutral project boundary. It does not change the conformance ledger or
claim browser/JavaScript-engine behavior.

The latest machine-readable run also recorded:

```text
malformed: iterations=2000 accepted=2 rejected=1998 digest=14666642370916543341
mutation: cases=256 accepted=1 rejected=255 digest=3604720962414799471
generated: fixtures=3 compiled_variants=12
benchmark: iterations=1000 samples=7 runs=2 suite_checksum=10196430346256113016
```

## Reproduction and handoff

Use the command above with the pinned Zig 0.17.1 toolchain available either
through `KOKO_ZIG` or the repository's standard `.tools` location. The script
prints a machine-readable JSON result with per-check status, metrics, and
blocked reasons. A nonzero exit code means at least one executable gate failed;
an engine-only `BLOCKED` status is reported but does not itself create a fake
failure or PASS.
