# Implementation status — 2026-12-14

## Verification

- Repository bootstrapped through GitHub API.
- Zig compiler **not available** in the authoring environment; no build, test or CLI execution has been verified.
- Source files and tests have been added but remain **IMPLEMENTED_UNVERIFIED**.
- Compiler targets Zig 0.17.1; Zig 0.17's build and I/O APIs must be checked in actual native builds.

## Feature matrix

| Component | Status | Notes |
| --- | --- | --- |
| Repository initialization | IMPLEMENTED_UNVERIFIED | build and manifest authored |
| Lexer | IMPLEMENTED_UNVERIFIED | identifiers, integer tokens, comments, punctuation, strings without escapes |
| Parser | IMPLEMENTED_UNVERIFIED | limited interface/attribute/operation subset only |
| AST | NOT_STARTED | parser returns summary counters |
| Semantic analyzer | NOT_STARTED | no symbol table or resolution |
| Interface IR | NOT_STARTED | no IR representation yet |
| Zig generator | NOT_STARTED | no codegen yet |
| Conversion runtime | NOT_STARTED | existing koko-core algorithms require license review |
| V8 adapter | NOT_STARTED | optional, separate |
| Conformance testing | NOT_STARTED | small unit tests are not conformance |
| Differential testing | NOT_STARTED | no reference oracle connected |
| Benchmarking | NOT_STARTED | no measurements |
| Koko-core integration | NOT_STARTED | dependency direction not yet changed |

## Known limitations

- The current frontend is intentionally a narrow validation slice, not a complete WebIDL compiler.
- String escape sequences, extended attributes, dictionaries, callbacks, unions, inheritance, mixins, overload semantics, named interface types and many additional constructs are not supported.
- Parser errors do not yet carry structured source diagnostics.
- This milestone does not generate bindings.
- License of the new repository has not been selected by the rights holder.

## Next required verification

```sh
zig version
zig fmt --check build.zig src
zig build
zig build test
zig build run -- check examples/calculator.idl
```

After native verification, prioritize complete source-spanned AST, semantic checks and a typed IR, before production binding generation.
