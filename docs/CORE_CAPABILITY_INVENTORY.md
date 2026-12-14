# koko-core capability inventory

This inventory is grounded in `koko-core/WEBIDL_CORE_HANDOFF.md`, the merged
P0 source under `src/core/js/`, `src/core/bindings/`, and the checked-in
regression/WPT metadata. It deliberately separates engine-specific behavior
from reusable compiler/runtime contracts.

| ID | Capability and evidence | Reusable boundary | Current status |
| --- | --- | --- | --- |
| CORE-WEBIDL-001 | WebIDL2.js/upstream parser adapter and pinned WebRef audit (`compatibility/webidl`, `compatibility/upstream-parser.mjs`) | Parser oracle and fixture format; Node remains tooling-only | DISCOVERED / BLOCKED locally by no Node suite execution |
| CORE-WEBIDL-002 | Integer conversion (`src/core/js/WebIDLInteger.zig`, 638 vectors) | Pure `f64 -> integer` algorithm and mode policy | MAPPED / IMPLEMENTED independently in `src/conversion.zig` / VERIFIED by Zig tests |
| CORE-WEBIDL-003 | Float conversion (`WebIDLFloat.zig`, 96 vectors) | Restricted/unrestricted f32/f64 policy | MAPPED / IMPLEMENTED independently / PARTIALLY VERIFIED |
| CORE-WEBIDL-004 | DOMString, USVString, ByteString (`WebIDLString.zig`) | UTF-16 conversion contracts and ownership | MAPPED / IMPLEMENTED independently / VERIFIED unit tests |
| CORE-WEBIDL-005 | Dictionary conversion (`WebIDLDictionary.zig`) | Property-order, required/default, one-Get-per-member contract | DISCOVERED / MAPPED / PARTIAL: engine-neutral order/default/required contract is tested; engine exception semantics remain |
| CORE-WEBIDL-006 | Sequence and iterator conversion (`WebIDLSequence.zig`) | Iterator and IteratorClose adapter contract | DISCOVERED / MAPPED / PARTIAL: sequence allocation/close contract is tested; engine-specific iterator behavior remains |
| CORE-WEBIDL-007 | Union conversion (`WebIDLUnion.zig`) | Precomputed distinguishability and conversion policy metadata | DISCOVERED / MAPPED / PARTIAL |
| CORE-WEBIDL-008 | Overload dispatch (`WebIDLOverload.zig`) | Effective overload metadata and argument-count/type dispatch | DISCOVERED / MAPPED / PARTIAL |
| CORE-WEBIDL-009 | Callback contracts (`WebIDLCallback.zig`) | Engine-neutral callback signature/lifetime requirements | DISCOVERED / MAPPED / BLOCKED by engine handles |
| CORE-WEBIDL-010 | Caller/Local bridge (`Caller.zig`, `Local.zig`) | Adapter boundary only; V8 handles stay outside koko-idl | DISCOVERED / MAPPED |
| CORE-WEBIDL-011 | Registry/prototype/brand checks (`src/core/bindings/ApiRegistry.zig`, `src/core/js/bridge.zig`) | Binding metadata and receiver-validation policy | DISCOVERED / MAPPED / NOT INTEGRATED |
| CORE-WEBIDL-012 | Generated/manual DOM bindings and registration | Backend integration and executable wrapper behavior | DISCOVERED / BLOCKED pending koko-core integration branch |
| CORE-WEBIDL-013 | BufferSource/typed-array handling | Borrowed/owned/detached-buffer adapter contract | DISCOVERED / MAPPED / BLOCKED by V8 memory lifetime |
| CORE-WEBIDL-014 | Promise and asynchronous context handling | Promise/context/thread-affinity contracts | DISCOVERED / MAPPED / BLOCKED by runtime scheduler |
| CORE-WEBIDL-015 | Extended attributes and exposure policy | Validated policy metadata in canonical IR | MAPPED / PARTIAL |
| CORE-WEBIDL-016 | WPT and regression fixtures | Pinned external conformance inputs | DISCOVERED / BLOCKED: no full native/WPT execution in this checkout |

`BLOCKED` means the standalone compiler cannot verify the capability without
the V8/koko-core runtime or an external pinned test runner. It is not an
omission from the audit and is tracked in the parity matrix.
