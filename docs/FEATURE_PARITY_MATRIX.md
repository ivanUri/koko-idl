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

## Primitive binding standalone checkpoint — 2026-12-18

This additive map records the primitive slice without changing the existing
P1/P2 denominator or converting runtime-engine parity into a false PASS.

| Scope | Before | After standalone batches A–E | Evidence / remaining gate |
| --- | --- | --- | --- |
| 14 WebIDL primitives in canonical IR | BigInt missing as a first-class kind | 14/14 lossless kinds, including owned BigInt | root/IR/codegen tests; V8 differential remains separate |
| Integer ABI | byte–short collapsed to `long`; unsigned and 64-bit kinds missing | 8 exact integer kinds with modulo/clamp/enforce-range descriptor policy | binding ABI and conversion reference tests; host implements actual JS coercion |
| Float ABI | only partial scalar binding mapping | restricted/unrestricted float and double kinds | binding ABI tests; engine-side ToNumber remains host-owned |
| String ABI | ByteString could map as DOMString; one byte payload | DOMString UTF-16, USVString UTF-16, ByteString octets | independent string and binding vectors; V8/TextEncoder integration is Batch F |
| any/symbol/undefined/object | incomplete identity discriminants | explicit identity/sentinel kinds and fail-closed named/object mapping | binding ABI tests; real engine brand behavior remains external |
| nullable/optional/default/variadic | nullable/variadic rejected or omitted | descriptor metadata and executable argument-state handling | binding ABI/codegen tests; full WebIDL overload set remains out of scope |
| typed arrays | arbitrary typed array could map to `Uint8Array` | all canonical typed-array and BufferSource categories retain exact descriptors; result requires host identity/lifetime capabilities | binding codegen/ABI and generated compile-execute smoke; real detached/shared/resizable V8 behavior remains Batch F |
| iterable/maplike/setlike members | collection declarations had no executable wrapper surface | generated special-operation descriptors retain key/value/callback types and readonly mutator policy; maplike get/set executes through host callbacks | standalone maplike compile/execute smoke; engine iterator/object materialization and brand behavior remain Batch F |

Standalone status is `VERIFIED` for the rows above at the stated scope, not
for browser/runtime integration.

## Migration matrix

| ID | Capability | koko-idl evidence | koko-core read-only evidence | Status | Migration gate / blocker |
| --- | --- | --- | --- | --- | --- |
| P1-01 | WebIDL grammar and AST | `src/parser.zig`, `src/semantic.zig`, parser reference tests | `compatibility/webidl/parser.mjs`, `upstream-parser.mjs`, `audit.mjs`; pinned `webidl2@24.5.0` | PARTIAL | Run the locked WebRef audit against the same corpus and review every AST/diagnostic difference; current standalone parser is not a complete WebIDL grammar. |
| P1-02 | Inventory identity and multi-file resolution | `src/compiler.zig`, `src/ir.zig`; deterministic symbol/reference tests | `inventory.mjs`, `resolver.mjs`, schema-5 inventory and stable IDs | PARTIAL | Cross-walk definitions, includes, partials, inheritance, source files and diagnostics before using core metadata as a generator input. |
| P1-03 | Exposure and secure-context policy | semantic validation and IR exposure fields | `exposure.mjs` retains `Exposed` contexts and `SecureContext`; explicitly says declaration metadata is not runtime proof | PARTIAL | Compare context projection for Window and worker realms; runtime global registration remains an external gate. |
| P1-04 | Binding metadata and review classification | `src/ir.zig`, `src/codegen.zig`, `src/binding_codegen.zig`; IR/codegen/binding wrapper tests | `binding-metadata.mjs` emits reviewable operation/attribute/constructor signatures and marks manual-review cases | PARTIAL | Descriptor metadata preserves raw extended attributes, exact conversion categories and generated collection special operations; engine registration still requires the integration gate. |
| P1-05 | Deterministic IR and generated contracts | `src/ir.zig`, `src/codegen.zig`, `conformance/test_ir_codegen_reference.py` | `renderZigMetadata()` sorts metadata and emits contracts not linked to production by default | VERIFIED (standalone) | Keep the deterministic-output check; executable wrapper generation and native compile remain a separate blocked gate. |
| P1-06 | Integer conversion | `src/conversion.zig`, `conformance/test_conversion_reference.py` | Handoff §4.3 and `src/core/js/WebIDLInteger.zig`; 638 recorded vectors plus native boundary cases | PARTIAL | Differentially compare modulo, Clamp, EnforceRange, safe-integer limits and omitted/undefined/null through an actual V8 caller. |
| P1-07 | Floating-point conversion | `src/conversion.zig`, conversion reference tests | Handoff §4.5 and `src/core/js/WebIDLFloat.zig`; restricted/unrestricted pilot and 96 recorded vectors | PARTIAL | Verify ToNumber, signed zero, NaN/Infinity and binary32 overflow through the core caller; media-specific range semantics are still separate. |
| P1-08 | DOMString, USVString and ByteString | `src/strings.zig`, string reference tests | Handoff §4.4 and `src/core/js/WebIDLString.zig`; explicit V8 ToString and UTF-16/Latin-1 paths | PARTIAL | Execute coercion and exception identity in V8; audit ByteString storage/output in Headers before declaring end-to-end parity. |
| P1-09 | Dictionary conversion | `src/composite.zig`, `src/runtime.zig`, dictionary/reference contracts | Handoff §4.6 and `src/core/js/WebIDLDictionary.zig`; explicit member groups, one Get, defaults and required members | PARTIAL | Integrate a representative dictionary with inherited fields and getters, then verify one-Get order, default/required behavior, exception propagation and cleanup in V8. |
| P1-10 | Sequence and iterator close | runtime-neutral sequence/iterator contracts and tests | Handoff §4.7 and `src/core/js/WebIDLSequence.zig`; Symbol.iterator, cached next and IteratorClose pilot | PARTIAL | Run native iterator tests for member-conversion failure, close exception precedence, reentrancy and retained allocation ownership. |
| P1-11 | Union distinguishability | semantic/IR type descriptors and union contracts | `src/core/js/WebIDLUnion.zig` and `binding-cases.mjs`; only explicit union families are implemented in core | PARTIAL | Generate and verify the complete distinguishability table, including nullable, interface, dictionary, sequence and scalar branches, without repeated user coercion. |
| P1-12 | Overload resolution | semantic duplicate/signature checks and runtime dispatch contracts | `src/core/js/WebIDLOverload.zig`, `binding-metadata.mjs`; arity-only pilot | PARTIAL | Implement effective overload-set and type-distinguishability dispatch, then test omitted versus explicit `undefined`, optional/default and variadic cases. |
| P1-13 | Callback functions and callback interfaces | runtime-neutral callback/lifetime contracts | Handoff §4.7 and `src/core/js/WebIDLCallback.zig`; borrowed-then-promoted function pilot | PARTIAL | Verify realm, invocation, exception, reentrancy and lifetime behavior with persistent V8 handles; callback interfaces and Promise integration remain open. |
| P1-14 | Runtime adapter boundary | `src/runtime.zig`, `src/composite.zig`; engine-neutral object/property/call/iterator contracts | Core `Caller.zig`, `Local.zig`, `bridge.zig` are V8-facing adapter implementations | BLOCKED | Keep koko-idl independent; a separate adapter must prove receiver, brand, property, exception and lifetime behavior against the core engine. |
| P1-15 | Brand, prototype and registry semantics | IR metadata can describe interfaces but does not own JS prototypes | `src/core/bindings/ApiRegistry.zig`, `src/core/js/bridge.zig`, `binding-metadata.mjs` | BLOCKED | Migrate one representative interface on an integration branch and run native receiver/brand/prototype tests; source presence is not proof. |
| P1-16 | Iterable, maplike and setlike members | parser/semantic/IR records collection member kinds; `binding_codegen.zig` emits lossless special-operation descriptors and the maplike wrapper executes host callbacks | `upstream-parser.mjs` preserves iterable/maplike/setlike kinds; core DOM bindings consume selected collections | PARTIAL | Complete engine-backed object/iterator materialization, callback invocation and brand/lifetime behavior; standalone descriptors are verified but are not a JS engine. |
| P1-17 | BufferSource and typed arrays | `src/binding.zig` validates exact kind, byte range, element width/alignment and shared/resizable policy; generated descriptor and compile-execute tests pass | core `Local.zig` and V8 memory paths; no standalone `koko-idl` engine handle | BLOCKED | Verify detached-buffer, borrowed/owned lifetime and element-view contracts in koko-core without copying the engine layer into koko-idl. |
| P1-18 | Promise, async iterator and scheduler affinity | IR/runtime can retain opaque contracts but do not schedule JS jobs | core `PromiseResolver.zig`, `EventLoop.zig` and async WebIDL parser paths | BLOCKED | Require a native realm/scheduler test for settlement timing, thread affinity, cancellation, async iterator close and teardown. |
| P1-19 | Executable generated bindings | `src/binding.zig` and `src/binding_codegen.zig`; exact scalar/composite/buffer descriptors, static/special/constant/namespace/collection dispatch and generated calculator/primitive/declaration/maplike wrappers compile and execute standalone | `binding-metadata.mjs` and core bindings remain the migration reference; native engine registration is separate | BLOCKED | Compile and execute the generated wrapper in koko-core/V8, then exercise prototype/brand, realm, exception, lifetime and return paths before broad migration. |
| P1-20 | Differential runner and normalization | no JS engine oracle in standalone repository | `compatibility/differential/*` normalizes values/errors/statuses and stores command metadata | BLOCKED | Supply pinned engine executors and a matching WebIDL fixture suite; `PASS` requires explicit engine verdicts, not successful process exit. |
| P1-21 | WPT/idlharness execution | conformance metadata and runtime-neutral tests only | `compatibility/wpt/webidl-smoke.json` pins WPT commit `8443715216f9912d4269ee388b216f279a308a1f`; adapter requires CDP + WPT server | BLOCKED | Run the exact clean WPT checkout with a recorded binary revision; worker variants, full idlharness and behavioral suites remain unverified. |

## P1 migration order

The rows are intentionally ordered by the dependency boundary, not by API
name. The next executable batch should finish the metadata cross-walk (P1-01
through P1-04), then use it to drive conversion probes (P1-06 through P1-13).
Only after a representative generated wrapper passes the native receiver and
exception gates (P1-14, P1-15 and P1-19) should the WPT/differential rows be
promoted from `BLOCKED`.

| Batch | Rows | Exit evidence | Current blocker |
| --- | --- | --- | --- |
| Metadata parity | P1-01–P1-05, P1-16 | Same pinned IDL produces an explicit, reviewed cross-walk for definitions, members, annotations, exposure and collection kinds; deterministic output remains unchanged | No full locked WebRef audit has been executed in this checkout; generated metadata is not a native binding. |
| Conversion parity | P1-06–P1-13 | Native differential probes cover conversion, overload, union, dictionary, iterator close, callback ownership and exception identity | Requires V8/core execution; source pilots are not runtime evidence. |
| Binding integration | P1-14–P1-19 | One generated interface compiles and passes receiver, prototype, conversion, lifetime, exception and return tests | Requires a separate koko-core integration branch and native toolchain. |
| External conformance | P1-20–P1-21 | Pinned differential and WPT/idlharness reports with explicit PASS/FAIL/SKIP/UNSUPPORTED outcomes | Requires clean pinned WPT/WebRef checkouts, local server, CDP and a recorded binary revision. |

## Non-evidence explicitly retained

The compatibility parser, resolver, exposure calculator, metadata renderer and
binding-case generator are useful migration inputs. They do not establish that
an API is registered, that a getter was called with the right realm, that a
Promise settled at the right checkpoint, or that a generated wrapper executes
in V8. The core handoff itself marks the native compile, full migration audit
and WPT/runtime execution as pending; this matrix preserves those blockers.
