# koko-idl / koko-core WebIDL feature parity matrix

This is a migration matrix, not a claim that the two repositories are already
runtime-compatible. It records the read-only comparison performed against
`F:\\koko-project\\koko-core` at commit
`1921dc28a91e22722d02b853260889c759c39e30` on 2026-12-17. The inspected core
surface was `compatibility/webidl/` plus the WebIDL handoff and the referenced
`src/core/js/WebIDL*.zig` contracts. No koko-core build, test execution,
generated-file copy, or source import was performed.

## Status rules

- `VERIFIED` means an executable, repository-local koko-idl test provides
  evidence for the stated standalone slice. It does not imply V8 or DOM
  behavior.
- `MAPPED` means the capability and ownership boundary are identified, but the
  standalone evidence is not sufficient to call the slice complete.
- `PARTIAL` means a real implementation or contract exists, but important
  WebIDL behavior, runtime integration, or independent evidence is missing.
- `BLOCKED` means the next gate requires the koko-core/V8/WPT side of the
  boundary. A blocked row is intentionally not counted as a PASS.

## Standalone checkpoint — 2026-12-21

The standalone ABI now has executable coverage for the primitive and collection
slices, including exact argument presence states, fixed-arity extra arguments,
optional-before-variadic slots, maplike value nullability, missing-key
`undefined`, and generated `forEach` `thisArg`. This does not promote any
engine-dependent parity row.

| Scope | Standalone state | Evidence / remaining gate |
| --- | --- | --- |
| 14 WebIDL primitives in canonical IR | 14/14 lossless kinds | root/IR/codegen tests; V8 differential remains separate |
| Integer, float and string ABI | exact descriptors and conversion policies | standalone reference tests; host implements JavaScript coercion |
| nullable, optional, default and variadic arguments | omitted, explicit `undefined`, `null` and defaulted values remain distinct | binding ABI tests; full effective overload set remains bounded work |
| typed arrays and BufferSource | exact categories and ownership policies | binding/conversion tests; detached/shared/resizable engine behavior remains external |
| iterable, maplike and setlike members | lossless descriptors and host callback contracts | generated compile/execute smoke; engine iterator/object materialization remains external |

## Migration matrix

| ID | Capability | koko-idl evidence | Status | Migration gate / blocker |
| --- | --- | --- | --- | --- |
| P1-01 | WebIDL grammar and AST | `src/parser.zig`, `src/semantic.zig`, parser reference tests | PARTIAL | Complete the locked WebRef audit and review every AST/diagnostic difference. |
| P1-02 | Inventory identity and multi-file resolution | `src/compiler.zig`, `src/ir.zig` | PARTIAL | Cross-walk definitions, includes, partials, inheritance, source files and diagnostics. |
| P1-03 | Exposure and secure-context policy | semantic validation and IR exposure fields | PARTIAL | Runtime global registration remains an external gate. |
| P1-04 | Binding metadata and review classification | `src/ir.zig`, `src/codegen.zig`, `src/binding_codegen.zig` | PARTIAL | Engine registration still requires the integration gate. |
| P1-05 | Deterministic IR and generated contracts | IR/codegen reference tests | VERIFIED (standalone) | Keep deterministic-output checks; native engine registration is separate. |
| P1-06 | Integer conversion | `src/conversion.zig`, conversion reference tests | PARTIAL | Differentially compare JavaScript coercion through an actual engine caller. |
| P1-07 | Floating-point conversion | `src/conversion.zig`, conversion reference tests | PARTIAL | Verify ToNumber, signed zero, NaN/Infinity and binary32 overflow in the host. |
| P1-08 | DOMString, USVString and ByteString | `src/strings.zig`, string reference tests | PARTIAL | Execute coercion and exception identity in the host engine. |
| P1-09 | Dictionary conversion | `src/composite.zig`, `src/runtime.zig` | PARTIAL | Verify inherited fields, one-Get order, defaults, required members and cleanup. |
| P1-10 | Sequence and iterator close | runtime-neutral sequence/iterator contracts | PARTIAL | Run engine-backed iterator close and ownership tests. |
| P1-11 | Union distinguishability | semantic/IR type descriptors and union contracts | PARTIAL | Complete the distinguishability table without repeated user coercion. |
| P1-12 | Overload resolution | semantic checks and runtime dispatch contracts | PARTIAL | Finish effective overload-set and type-distinguishability dispatch. |
| P1-13 | Callback functions and interfaces | runtime-neutral callback/lifetime contracts | PARTIAL | Verify realm, invocation, exception, reentrancy and lifetime in the host. |
| P1-14 | Runtime adapter boundary | `src/runtime.zig`, `src/composite.zig` | BLOCKED | A separate adapter must prove receiver, brand, property, exception and lifetime behavior. |
| P1-15 | Brand, prototype and registry semantics | IR interface metadata | BLOCKED | Requires a koko-core/V8 integration branch and native receiver tests. |
| P1-16 | Iterable, maplike and setlike members | `src/binding_codegen.zig`, runtime collection contracts | PARTIAL | Engine-backed object/iterator materialization and brand/lifetime behavior remain. |
| P1-17 | BufferSource and typed arrays | `src/binding.zig`, `src/conversion.zig` | BLOCKED | Verify detached-buffer and borrowed/owned lifetime behavior in the host. |
| P1-18 | Promise, async iterator and scheduler affinity | runtime-neutral async contracts and official scheduler target | BLOCKED | Requires a native realm/scheduler test for timing, affinity, cancellation and teardown. |
| P1-19 | Executable generated bindings | binding/codegen tests and generated wrapper smoke | BLOCKED | Native engine registration and execution remain an integration gate. |
| P1-20 | Differential runner and normalization | conformance metadata and normalization contracts | BLOCKED | Requires pinned engine executors and a matching fixture suite. |
| P1-21 | WPT/idlharness execution | pinned conformance metadata | BLOCKED | Requires clean WPT checkout, local server, CDP and a recorded binary revision. |

## Migration order

Metadata parity precedes conversion probes. Conversion, overload, union,
dictionary, iterator-close, callback and exception evidence precede generated
binding integration. WPT and differential rows remain blocked until a pinned
engine bridge exists. The 724-row P0 denominator is maintained independently
from this migration matrix.

## Non-evidence explicitly retained

Compatibility parsers, resolvers, metadata renderers and binding-case
generators are migration inputs. They do not establish that an API is
registered, that a getter uses the right realm, that a Promise settles at the
right checkpoint, or that a generated wrapper executes in V8.
