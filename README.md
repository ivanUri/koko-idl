# koko-idl

Native-first Interface Definition Language compiler infrastructure, implemented in Zig.

**Status:** early development; not production ready. Initial milestone: independent WebIDL lexer, parser, semantic analysis and Zig declaration generation. No V8 or browser-engine dependency in the compiler core.

## Goals

- Correct, deterministic WebIDL processing with source-aware diagnostics.
- An independently testable Zig compiler and typed intermediate representation.
- Runtime-neutral binding generation; optional V8 adapters later.
- Evidence-based conformance and performance reporting.

## Origins and licensing

This project is informed by [koko-core](https://github.com/ivanUri/koko-core), which defaults to **AGPL-3.0-only**. No code is copied or relicensed from koko-core without a separate provenance and licensing review. The initial implementation is authored separately. The repository license remains to be selected by the rights holder; do not assume permissive licensing.

## Development

Target Zig version: **0.17.1**, matching koko-core. The compiler does not require Node.js or V8.

```sh
zig build
zig build test
zig build run -- check examples/calculator.idl
zig build run -- generate examples/calculator.idl calculator.generated.zig
```

These are intended commands; build and test success must be independently verified. See [implementation status](docs/IMPLEMENTATION_STATUS.md).

## Roadmap

1. Minimal scanner, AST, semantic checks, typed IR, Zig declaration output and executable CLI, with deterministic tests.
2. Standards-based WebIDL grammar, AST, diagnostics and semantic analysis.
3. Canonical Interface IR and Zig code generation.
4. WebIDL conversions and isolated runtime adapter contracts.
5. V8 integration with koko-core and conformance testing.
6. Verified cross-platform builds and performance engineering.
7. Additional interface formats only where use cases justify them.
