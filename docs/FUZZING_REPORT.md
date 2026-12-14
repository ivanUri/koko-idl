# Fuzzing and failure-injection report

Date: 2026-12-15 (Asia/Bangkok)

## Evidence

The parser package contains a Zig fuzz target that generates arbitrary bytes,
parses them, and runs semantic analysis when parsing succeeds. The same module
also executes 2,000 deterministic malformed-input cases. Allocation-failure
injection covers the parser arena path through
`std.testing.checkAllAllocationFailures`.

Verified on the Windows x86_64 checkout with Zig 0.17.1:

```text
zig test src/root.zig                         PASS (48/48)
zig build test -Doptimize=Debug               PASS
zig build test -Doptimize=ReleaseSafe         PASS
zig build test -Doptimize=ReleaseFast         PASS
zig build test -Doptimize=ReleaseSmall        PASS
zig build test -Dllvm=true --fuzz=10K         NOT RUN locally (LLVM fuzzing is CI-only)
```

The GitHub Actions fuzz job for commit `9fb7ccc47deaf2c7bade22c960f39adcd92a060b`
completed successfully in run `49356402858` (workflow run 44). The Linux
coverage-guided parser smoke is evidence that the configured fuzz job ran; it
is not a coverage percentage or proof of complete grammar coverage.

## Current limits

- The fuzz target exercises lexer/parser/semantic analysis, not generated
  executable bindings, V8 handles, callbacks, promises, or koko-core.
- Allocation-failure tests do not yet cover every conversion and codegen path.
- No corpus, sanitizer summary, crash minimization report, or coverage artifact
  is checked in from the current CI run.
- Windows Zig 0.17.1 reports coverage-guided fuzzing as unsupported; the local
  deterministic stress test is the fallback on this host.

Status: `PARTIALLY_VERIFIED`.

