# koko-idl engineering report

## Executive summary

This repository is a runtime-independent WebIDL compiler and Zig contract
generator. The implementation was audited and hardened on Zig 0.17.1. The
current main branch has a verified parser/semantic/IR/CLI vertical slice,
structured diagnostics, multi-file compilation, deterministic IR inspection,
generated-contract compilation, allocation-failure coverage, fuzz coverage in
the toolchain's supported Linux mode, and reproducible benchmark execution.

It is not yet a complete browser binding runtime: full WHATWG conformance,
V8 wrapper bodies, and koko-core migration remain explicit blockers.

The parser now rejects non-string enum members, and semantic validation enforces
the required arity for sequence-like, Promise and record generic types.

## Baseline and architecture

Baseline HEAD was `9552ec7` on `main`, with a clean working tree, Zig 0.17.1,
basic WebIDL parsing, primitive IR/codegen, conversion helpers and a two-command
CLI. The architecture is:

```text
source -> allocation-free lexer -> source-backed AST -> semantic analyzer
       -> canonical IR -> deterministic Zig contract/JSON inspection
```

The compiler core imports no V8, Node.js or koko-core code. `runtime.Adapter`
defines the explicit host boundary for coercion, property access, calls and
engine-owned values.

## Defects found and fixed

- Parser initialization copied the scanner before advancing it; every token
  advance could therefore re-read the first token. The stored scanner is now
  advanced before the parser is returned.
- The original parser silently supported only a small interface subset. It now
  rejects unknown syntax explicitly and parses the documented definition/type
  slice.
- Generated enum output was semantically valid but not canonical Zig format;
  the emitter now produces formatter-stable output.
- Fixed-size formatting paths used `catch unreachable`; bounded formatting now
  propagates an error instead of introducing an avoidable panic path.
- The initial build did not expose the `llvm` option needed by the fuzz CI
  job. The test artifact now accepts `-Dllvm=true`.

## Implemented functionality

- Lexer: comments, source offsets, line/column, strings, escapes, decimal,
  exponent and hexadecimal numbers, ellipsis and punctuation.
- AST/parser: interfaces, inheritance, partials, mixins, dictionaries, enums,
  typedefs, callbacks, namespaces, includes, extended attributes, generics,
  unions, constructors, constants, iterable/maplike/setlike metadata and
  optional/variadic/default arguments.
- Semantics: cross-definition references, duplicate checks, basic union and
  generic validation, inheritance-cycle detection, overload signature checks,
  dictionary checks and argument ordering.
- Compiler facade: multiple source units, cross-file references and stable
  sorted symbol IDs.
- Diagnostics: structured codes, source token location and deterministic JSON.
- IR: typed composite values and deterministic JSON serialization.
- CLI: check/validate/parse/inspect/dump-ir/generate/version/help, with JSON
  validation and IR modes.
- Runtime-neutral adapter and numeric/string conversion primitives.

## Actual verification

Environment: Windows 10 Pro 10.0.19045, AMD Ryzen 9 5900X, 31.91 GiB RAM,
Zig 0.17.1, x86_64 Windows host.

Executed locally:

```text
zig build                         PASS
zig test src/root.zig             30/30 PASS, 1 fuzz test discovered
zig build test                    PASS
zig build test -Doptimize=ReleaseSafe  PASS
zig build test -Doptimize=ReleaseFast  PASS
zig build test -Doptimize=ReleaseSmall PASS
zig fmt --check build.zig build.zig.zon src tools PASS
zig build -Dtarget=x86_64-linux-gnu PASS
zig build -Dtarget=aarch64-linux-gnu PASS
zig build -Dtarget=x86_64-macos PASS
zig build bench -Doptimize=ReleaseFast PASS
```

The current local benchmark measured 1,000 parse+semantic iterations at
approximately 3.8 microseconds per document on the hardware above. No prior
benchmark was recorded, so no before/after improvement claim is made.

The Windows host cannot execute Zig's coverage-guided fuzz mode: Zig reports
`--fuzz not yet implemented for windows`. CI runs the same fuzz smoke on
Ubuntu. This is recorded as a platform limitation, not hidden as a pass.

## Safety and security

Input scanning is bounds-checked, parser input is capped by the CLI at 64 MiB,
and the parser caps definitions at 100,000. Arena ownership is documented and
an exhaustive allocation-failure test covers parser construction through
semantic input setup. Untrusted input still requires callers to select an
appropriate allocator and resource budget; full fuzz corpus retention and
multi-error recovery remain future work.

## Cross-platform and CI

CI runs Ubuntu native tests, cross-compiles Linux x86_64/Linux ARM64/macOS
x86_64, runs the Linux LLVM fuzz smoke and runs native Windows build/tests.
Successful cross-compilation is not represented as native execution on the
target OS.

## Classification and blockers

| Area | Result |
| --- | --- |
| Build, format, unit/integration smoke | VERIFIED |
| Parser/semantic/IR slice | PARTIAL but tested |
| Allocation-failure parser path | VERIFIED for covered path |
| Fuzzing | PARTIAL: Linux CI path, Windows toolchain blocked |
| Benchmark | VERIFIED as reproducible smoke; no baseline comparison |
| Full WebIDL conformance | NOT IMPLEMENTED |
| Executable V8 bindings | NOT IMPLEMENTED |
| koko-core migration | BLOCKED pending native V8 compatibility gates |

The repository is not labeled production-ready until the remaining conformance
and runtime integration gates are completed.
