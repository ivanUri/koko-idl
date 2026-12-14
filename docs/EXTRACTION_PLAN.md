# Extraction and integration plan

The dependency boundary remains:

```text
koko-core (DOM, browser policy, V8, sockets, scheduling)
        -> koko-idl (WebIDL frontend, semantic IR, pure conversions, backend contracts)
```

## Reusable in koko-idl

1. WebIDL source tokens, AST, diagnostics, semantic validation and canonical
   type/definition metadata.
2. Numeric and UTF-16 conversion algorithms that do not require an engine.
3. Dictionary/sequence/union/overload policy metadata and generated dispatch
   plans, with observable property access and exception behavior delegated to an
   adapter.
4. Deterministic binding contracts, registration metadata and ownership/lifetime
   requirements.

## Remains in koko-core or an optional adapter

- V8 handles, persistent/temporary handle ownership, isolate/context entry,
  garbage collection, JavaScript exception objects and callback invocation.
- DOM/native object implementations, prototype registry, browsing-context and
  event-loop policy.
- Buffer detachment/shared-memory checks that require the engine's backing store.
- Promise scheduling and task/microtask integration.

## Ordered implementation gates

1. Complete parser/semantic gaps and preserve them in canonical IR.
2. Add engine-neutral `Adapter` contracts for property access, iteration,
   invocation, exceptions, ownership and context affinity.
3. Generate executable backend plans/contracts from IR; test them with a
   deterministic reference adapter.
4. Run pinned WebIDL2.js differential tests and pure conversion vectors.
5. Create a separate koko-core integration branch, migrate representative
   interfaces side-by-side, then compare behavior and memory ownership.
6. Add the optional V8 lane only after the standalone gates remain green.

No source is copied from koko-core by this plan. Algorithms are independently
implemented or adapted from the WebIDL/ECMAScript specifications; engine-bound
code remains behind an explicit adapter boundary.
