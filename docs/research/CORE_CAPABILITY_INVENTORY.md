# koko-core capability inventory

Source checkout: `ivanUri/koko-core` at
`bff2665cbb564ef06357a79e6e9ab859b480ffa2`. Primary evidence is
`WEBIDL_CORE_HANDOFF.md` and `src/core/js/WebIDL*.zig`.

| ID | Capability | Evidence | Extraction status | koko-idl status |
| --- | --- | --- | --- | --- |
| CORE-WEBIDL-001 | WebIDL2.js/WebRef parser and inventory | compatibility parser/audit metadata | mapped | PARTIAL |
| CORE-WEBIDL-002 | Integer conversion | `src/core/js/WebIDLInteger.zig`, 638 vectors | mapped | PARTIAL |
| CORE-WEBIDL-003 | Float conversion | `src/core/js/WebIDLFloat.zig`, 96 vectors | mapped | PARTIAL |
| CORE-WEBIDL-004 | DOMString/USVString/ByteString | `src/core/js/WebIDLString.zig` | mapped | PARTIAL |
| CORE-WEBIDL-005 | Dictionary conversion | `WebIDLDictionary.zig`, one-Get/default/required policy | mapped | PARTIAL; engine-neutral contract added |
| CORE-WEBIDL-006 | Sequence and iterator close | `WebIDLSequence.zig` | mapped | PARTIAL; contract and close test added |
| CORE-WEBIDL-007 | Union probing/conversion | `WebIDLUnion.zig` | mapped | PARTIAL |
| CORE-WEBIDL-008 | Overload dispatch | `WebIDLOverload.zig` | mapped | PARTIAL |
| CORE-WEBIDL-009 | Callback lifetime | `WebIDLCallback.zig` | mapped | BLOCKED on engine handles |
| CORE-WEBIDL-010 | Caller/Local bridge | `Caller.zig`, `Local.zig` | mapped | BLOCKED on V8 integration |
| CORE-WEBIDL-011 | Registry/brand/prototype | `ApiRegistry.zig`, `bridge.zig` | mapped | BLOCKED |
| CORE-WEBIDL-012 | Generated DOM bindings | generated/manual core bindings | mapped | BLOCKED |
| CORE-WEBIDL-013 | BufferSource/typed arrays | Local/V8 memory lifetime | mapped | BLOCKED |
| CORE-WEBIDL-014 | Promise/context/thread affinity | Promise and scheduler modules | mapped | BLOCKED |
| CORE-WEBIDL-015 | Extended attributes/exposure | inventory and policy metadata | mapped | PARTIAL |
| CORE-WEBIDL-016 | WPT/regression fixtures | pinned compatibility metadata | mapped | BLOCKED pending runtime execution |

The authoritative project-level matrix remains
[`docs/CORE_CAPABILITY_INVENTORY.md`](../CORE_CAPABILITY_INVENTORY.md). This
research copy records the extraction boundary and prevents engine-specific
capabilities from being silently marked complete in the standalone compiler.

