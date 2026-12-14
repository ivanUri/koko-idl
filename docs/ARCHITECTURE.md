# Architecture

`koko-idl` is deliberately layered:

```text
source bytes
  -> lexer (borrowed token slices + offsets)
  -> AST (arena-owned arrays, source-backed names)
  -> semantic analyzer (symbols, references, invariants)
  -> canonical IR (typed backend input)
  -> Zig contract generator / inspection
```

The compiler core has no dependency on V8, Node.js, DOM objects, or `koko-core`.
The `runtime.Adapter` contract is a small host boundary for generated bindings:
property access, ECMAScript coercion, iteration/calls, exception propagation and
engine-owned handles remain the adapter's responsibility.

AST and IR arrays are allocated by a caller-supplied allocator. An arena is the
recommended owner for one compilation unit. Names and literal lexemes borrow the
input source; the source must outlive the AST and IR.

The generator emits deterministic declarations in enum, dictionary, then
interface order. Promise, record, and union values use explicit opaque adapter
handles in the current contract backend; this is an ABI boundary, not a claim
that the compiler implements ECMAScript conversion.
