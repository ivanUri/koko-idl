# Architecture

`koko-idl` is deliberately layered:

```text
source bytes
  -> lexer (borrowed token slices + offsets)
  -> AST (arena-owned arrays, source-backed names)
  -> semantic analyzer (symbols, references, invariants)
  -> canonical IR (typed backend input)
  -> Zig contract generator / executable binding wrapper generator
  -> engine-neutral binding ABI / runtime/composite policies
```

The compiler core has no dependency on V8, Node.js, DOM objects, or `koko-core`.
The `runtime.Adapter` contract is a small host boundary for generated bindings:
property access, ECMAScript coercion, iteration/calls, exception propagation and
engine-owned handles remain the adapter's responsibility. `composite.sequence`
owns native collection allocation and IteratorClose-on-failure, while
`composite.unionValue` requires non-observable branch probes and converts the
selected branch exactly once.

AST and IR arrays are allocated by a caller-supplied allocator. An arena is the
recommended owner for one compilation unit. Names and literal lexemes borrow the
input source; the source must outlive the AST and IR.

The generator consumes the complete lowered module shape in deterministic
declaration order, including stable IDs, operation metadata, callbacks,
typedefs, namespaces and iterable metadata. Promise, record, union, object and
buffer values use explicit opaque adapter handles in the current contract
backend; this is an ABI boundary, not a claim that the compiler implements
engine-specific ECMAScript conversion.

`binding_codegen` is a deliberately narrower backend than the contract
generator. It emits factories and call entry points backed by `binding.Binding`;
the host supplies native callbacks and conversion operations. This makes the
generated path executable and testable without importing a JavaScript engine,
while keeping V8-specific receiver, realm, prototype and garbage-collection
behavior in the adapter. Unsupported IDL shapes fail code generation rather
than silently becoming no-op wrappers.

The executable ABI makes two JavaScript result distinctions explicit. A
`TypeDescriptor` may set `allows_undefined` independently of `nullable`, which
preserves the Web IDL maplike `get()` missing-key result versus a stored `null`.
The runtime adapter also exposes an optional `keyedCollectionSameValueZero`
capability for setlike entry validation; this prevents opaque host handles from
being used as a substitute for JavaScript value equality when the host can
provide the real comparison.
