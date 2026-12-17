# P1 executable binding checkpoint

## Implemented batch

This checkpoint adds a runtime-neutral executable binding vertical slice while
keeping the compiler independent of V8 and koko-core:

- `src/compiler.zig:compileIR` exposes one canonical multi-file AST → semantic
  → IR path for backends.
- `src/binding.zig` owns host callback contracts for receiver checks, argument
  conversion, native constructor/method/getter/setter dispatch, arity-based
  overload selection, return conversion, one-shot cleanup and error reporting.
- `src/binding_codegen.zig` emits wrapper factories and call entry points from
  canonical IR. The CLI entry point is `generate-bindings`.
- Unsupported nullable/variadic/Promise/union/collection/static/special and
  non-interface declaration shapes are rejected with an explicit error. No
  placeholder wrapper is generated.

## Evidence

| Check | Result |
| --- | --- |
| `zig test src/binding.zig -OReleaseFast` | 4/4 |
| `zig test src/binding_codegen.zig -OReleaseFast` | 130/130 |
| `zig test src/compiler.zig -OReleaseFast` | 130/130 |
| `zig test src/ir.zig -OReleaseFast` | 127/127 |
| `zig test src/codegen.zig -OReleaseFast` | 169/169 |
| `zig test src/runtime.zig -OReleaseFast` | 68/68 |
| `zig test src/root.zig -OReleaseFast` | 393/393 |
| CLI generated wrappers | Calculator wrapper compiled and invoked a native callback; a separate two-overload wrapper compiled successfully |

These are standalone native-ABI results. They do not prove JavaScript engine
behavior, realm/prototype/brand behavior, garbage collection, Promise jobs or
koko-core compatibility. The P1 engine gate remains BLOCKED and the 724-row
conformance ledger is unchanged.

## Next batch

Extend the ABI and generator with a conversion-plan IR for overloads,
dictionaries, sequences, records, unions, Promise and collection members, then
validate a separate pinned JavaScript-engine adapter. That adapter must remain
outside compiler core and must provide independent receiver, exception,
lifetime and scheduler evidence before any ledger row is promoted.
