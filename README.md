# koko-idl

Native-first Interface Definition Language compiler infrastructure, implemented in Zig.

**Status:** independently usable compiler slice; production integration is still partial. The core now parses and validates a broad WebIDL definition set, lowers validated input to a typed IR, emits deterministic runtime-neutral Zig contracts, and exposes conversion and adapter primitives. It does not claim full WHATWG Web IDL conformance or V8 integration.

## Goals

- Correct, deterministic WebIDL processing with source-backed tokens and AST spans.
- An independently testable Zig compiler and typed intermediate representation.
- Runtime-neutral binding generation and explicit adapter contracts; V8 remains outside the core.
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
zig build run -- check examples/web-platform.idl
zig build run -- dump-ir examples/web-platform.idl
zig build run -- dump-ir --json examples/web-platform.idl
zig build run -- check --json examples/calculator.idl
zig build run -- version
```

These are intended commands; build and test success must be independently verified. See [implementation status](docs/IMPLEMENTATION_STATUS.md).

## Roadmap

1. Current slice: lexer, broad AST/parser, semantic validation, IR, CLI and deterministic Zig contracts.
2. Current slice: integer/float and UTF-16 WebIDL conversion primitives plus runtime-neutral adapter contracts.
3. Next: nested/member-level diagnostic recovery, WebIDL2.js differential corpus and generated wrapper execution.
4. Later: optional koko-core migration and V8 adapter after ABI/lifetime compatibility gates pass.

See [implementation status](docs/IMPLEMENTATION_STATUS.md), [architecture](docs/ARCHITECTURE.md), and the final reports under `docs/` for the verified scope and remaining deviations.
