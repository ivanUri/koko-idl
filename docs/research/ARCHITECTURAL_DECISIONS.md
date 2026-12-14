# Architectural decisions

Date: 2026-12-15 (Asia/Bangkok)

## AD-001 — Separate compiler IR from engine adapters

The canonical IR and generated contracts contain WebIDL meaning, stable IDs,
conversion policy and observable ordering. V8 handles and persistent roots are
not represented as Zig engine types in `koko-idl`; they are supplied by an
adapter in `koko-core`/`koko-v8`.

## AD-002 — No Node.js in the runtime binary

WebIDL2.js, WebRef and WPT are development-time or differential inputs. They
may generate fixtures and oracle data, but the Zig compiler/runtime contract
must build without Node.js.

## AD-003 — Preserve metadata before optimizing

The IR retains definitions, members, extended attributes, optional/variadic
arguments, defaults, inheritance and stable IDs. Name-based shortcuts or
overload suffixes must not erase source-level meaning.

## AD-004 — Observable operations are explicit adapter calls

Dictionary property reads, iterator acquisition/steps/close, callback calls and
exception retrieval are explicit adapter operations. Conversion helpers must
not probe by invoking user code or retry a conversion after an observable
side-effect.

## AD-005 — Ownership is a contract, not a cast

Borrowed, owned, shared, engine-managed and context-bound lifetimes are named
in the runtime contract. Promotion, release and thread/realm rules require an
engine implementation and cannot be proven by standalone compilation.

## AD-006 — Release gates are evidence-based

Generated declarations and unit tests are not executable browser conformance.
The release document therefore keeps V8, koko-core, differential and WPT gates
blocked until their actual commands and artifacts exist.

