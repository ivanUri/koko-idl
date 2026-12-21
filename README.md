# koko-idl

Native-first Interface Definition Language compiler infrastructure, implemented in Zig.

**Status:** independently usable, runtime-neutral WebIDL compiler slice. The parser now covers the main current definition/member/type grammar, including callback interfaces, mixins, extended attributes, asynchronous iterables, maplike/setlike declarations, special literals and source-backed diagnostics. Semantic validation and generated Zig contracts remain deliberately separate from JavaScript/V8 execution, so full WHATWG conformance still requires a pinned WebIDL2.js/WPT differential gate.

## Goals

- Correct, deterministic WebIDL processing with source-backed tokens and AST spans.
- An independently testable Zig compiler and typed intermediate representation.
- Runtime-neutral binding generation and explicit adapter contracts; V8 remains outside the core.
- Evidence-based conformance and performance reporting.

The public package also exposes engine-neutral iterator-backed sequence and
single-branch union policies in `composite.zig`. These keep allocation,
IteratorClose and conversion ordering in the native layer while leaving
JavaScript observability to an adapter.

## Origins and licensing

This project is informed by [koko-core](https://github.com/ivanUri/koko-core), which defaults to **AGPL-3.0-only**. No code is copied or relicensed from koko-core without a separate provenance and licensing review. The initial implementation is authored separately. The repository license remains to be selected by the rights holder; do not assume permissive licensing.

## Development

Target Zig version: **0.17.1**, matching koko-core. The compiler does not require Node.js or V8.

```sh
zig build
zig build test
zig build run -- check examples/calculator.idl
zig build run -- generate examples/calculator.idl calculator.generated.zig
zig build run -- check examples/web-platform.idl
zig build run -- check examples/web-platform-full.idl
zig build run -- dump-ir examples/web-platform.idl
zig build run -- dump-ir --json examples/web-platform.idl
zig build run -- check --json examples/calculator.idl
zig build run -- version
```

These are intended commands; build and test success must be independently verified. See [implementation status](docs/IMPLEMENTATION_STATUS.md).

## Roadmap

1. Current slice: lexer, broad AST/parser, semantic validation, IR, CLI and deterministic Zig contracts.
2. Current slice: integer/float and UTF-16 WebIDL conversion primitives plus runtime-neutral adapter contracts.
3. Next: WebIDL2.js differential corpus, complete overload semantics and generated wrapper execution.
4. Later: optional koko-core migration and V8 adapter after ABI/lifetime compatibility gates pass.

See [implementation status](docs/IMPLEMENTATION_STATUS.md), [architecture](docs/ARCHITECTURE.md), and [the conformance checkpoint](docs/CONFORMANCE_CHECKPOINT.md) for the verified scope and remaining deviations.
