# koko-core WebIDL capability inventory and migration map

This inventory is a read-only extraction from the local `koko-core` checkout.
Snapshot inspected: `1921dc28a91e22722d02b853260889c759c39e30` on 2026-12-17.
The primary compatibility surface is `compatibility/webidl/`; the handoff and
referenced native files are cited where the JavaScript tooling only describes a
native contract. No koko-core build, test, generated-file copy, or source import
was performed.

`mapped` means the core capability has a source anchor and an identified
koko-idl boundary. `partial` means there is an implementation or pilot on one
side but no complete parity proof. `blocked` means native V8/koko-core/WPT
execution is required. None of these labels changes the standalone conformance
ledger.

| ID | koko-core capability and read-only evidence | koko-idl counterpart / evidence | Parity | Migration gate | Blocker |
| --- | --- | --- | --- | --- | --- |
| CORE-WEBIDL-001 | Parser and inventory pipeline: `compatibility/webidl/parser.mjs`, `upstream-parser.mjs`, `inventory.mjs`; audit uses `webidl2@24.5.0` and schema 5 | `src/parser.zig`, `src/compiler.zig`, `src/ir.zig`, parser reference tests | partial | Compare one locked WebRef corpus, including source spans, annotations, includes, diagnostics and worker contexts | Full locked WebRef checkout/audit has not been executed in this standalone checkout |
| CORE-WEBIDL-002 | Integer contract: handoff §4.3 and `src/core/js/WebIDLInteger.zig`; 638 recorded vectors and native 64-bit boundary assertions | `src/conversion.zig`, `conformance/test_conversion_reference.py` | partial | Compare modulo, Clamp, EnforceRange, safe-integer bounds and argument omission through a V8 caller | koko-idl has no V8 ToNumber implementation or native caller |
| CORE-WEBIDL-003 | Float contract: handoff §4.5 and `src/core/js/WebIDLFloat.zig`; restricted/unrestricted wrappers and 96 vectors | `src/conversion.zig`, conversion reference tests | partial | Differentially verify finite checks, float32 overflow, signed zero and nonfinite values through the core caller | Native V8 conversion and media-specific range semantics are not available in koko-idl |
| CORE-WEBIDL-004 | String contract: handoff §4.4 and `src/core/js/WebIDLString.zig`; DOMString/USVString/ByteString plus strict ToString | `src/strings.zig`, string reference tests | partial | Exercise symbols, user coercion exceptions, lone surrogates and ByteString output in a real engine | V8 string handles and end-to-end Latin-1 consumer storage are outside the standalone boundary |
| CORE-WEBIDL-005 | Dictionary pilot: handoff §4.6 and `src/core/js/WebIDLDictionary.zig`; explicit groups, one Get, required/default and cleanup | `src/composite.zig`, `src/runtime.zig`; dictionary order/default/required contracts | partial | Cross-walk field metadata and test inherited getter, one-Get, default, required, exception and construction-failure behavior | koko-idl does not own JS property access or V8 exception identity |
| CORE-WEBIDL-006 | Sequence/iterator pilot: handoff §4.7 and `src/core/js/WebIDLSequence.zig`; actual Symbol.iterator and IteratorClose | runtime-neutral sequence and iterator contracts in `src/runtime.zig`/`src/composite.zig` | partial | Verify close precedence, member conversion failure, reentrancy, retained storage and detached lifetime | Requires native iterator protocol and allocation/lifetime execution |
| CORE-WEBIDL-007 | Union pilot: `src/core/js/WebIDLUnion.zig`; `binding-cases.mjs` supplies explicit probe categories | type descriptors, semantic union validation and runtime-neutral union contracts | partial | Generate complete distinguishability/probing metadata and verify no repeated user conversion/getter side effects | Core has only explicit union families; generic union parity is not established |
| CORE-WEBIDL-008 | Overload pilot: `src/core/js/WebIDLOverload.zig`; metadata groups signatures and required arity | semantic signature checks and runtime dispatch contracts | partial | Verify effective overload sets for optional, default, variadic, nullable and undefined cases | The core pilot is arity-oriented and has no executable cross-engine report here |
| CORE-WEBIDL-009 | Callback lifetime: `src/core/js/WebIDLCallback.zig`; borrowed function promoted after successful conversion | runtime-neutral callback and cleanup contracts | blocked | Run realm, reentrancy, exception and teardown tests with persistent handles | Engine handle ownership and callback-interface invocation require V8/core |
| CORE-WEBIDL-010 | Caller/Local bridge: `src/core/js/Caller.zig`, `Local.zig`; V8 argument, receiver and exception boundary | `src/runtime.zig` adapter boundary; no V8 dependency by design | blocked | Integrate a narrow adapter without changing koko-idl ownership or ABI assumptions | V8 ABI, handles, realms and pending exceptions are external |
| CORE-WEBIDL-011 | Registry, brand and prototype: `src/core/bindings/ApiRegistry.zig`, `src/core/js/bridge.zig` | IR interface IDs, inheritance/include metadata and codegen contracts | blocked | Migrate one interface and test real prototype chain, brand rejection, constructor and descriptor behavior | No JS prototype/registry runtime exists in koko-idl |
| CORE-WEBIDL-012 | Generated/manual DOM bindings and registration: core `src/core/webapi/**`, `binding-metadata.mjs`, `renderZigMetadata()` | `src/codegen.zig` emits deterministic native contracts, not V8 wrappers | blocked | Compile and execute one generated wrapper in core, then compare generated metadata and registration | Core integration branch and native build are required; no code is copied |
| CORE-WEBIDL-013 | BufferSource/typed arrays: core `Local.zig` and V8 memory paths | structural type descriptors retain generic/typed shapes; no engine owner | blocked | Define borrowed/owned/detached buffer contract and run teardown/view tests | V8 backing-store lifetime cannot be proven by runtime-neutral tests |
| CORE-WEBIDL-014 | Promise and asynchronous context: core Promise and scheduler modules | opaque IR/runtime contracts only; no scheduler | blocked | Test settlement checkpoint, realm, cancellation, async iterator close and teardown | Requires core scheduler and JavaScript job queue |
| CORE-WEBIDL-015 | Extended attributes/exposure: inventory and policy metadata | `src/semantic.zig`, `src/ir.zig`, exposure and extended-attribute validation | partial | Compare all retained attributes and context projections; reject unsupported semantics explicitly | Declaration metadata is not runtime exposure or secure-context proof |
| CORE-WEBIDL-016 | WPT and regression fixtures: pinned compatibility metadata and CDP adapter | `conformance/test_p1_stability.py`, runtime-neutral evidence reports | blocked | Execute the pinned WPT/idlharness fixtures with explicit engine verdicts and binary provenance | No full native/WPT execution is available in this checkout |
| CORE-WEBIDL-017 | Differential normalization: `compatibility/differential/runner.mjs` and `normalize.mjs` | stability gate keeps real-engine status blocked without a pinned bridge | blocked | Run equal fixtures on two pinned executors and retain normalized errors, values and commands | No pinned WebIDL JavaScript differential bridge is part of koko-idl |
| CORE-WEBIDL-018 | Binding probes: `compatibility/webidl/binding-cases.mjs` | conformance contracts can consume probe categories but do not execute them | mapped | Add an executor that records explicit PASS/FAIL/UNSUPPORTED outcomes | Generated expressions are probes, not test results |

## Capability interpretation

The first eight rows are the reusable P1 migration surface. The core
compatibility code is especially useful as a reference for inventory shape,
stable IDs, exposure projection, binding review metadata and probe generation.
It is not a replacement for the native gates in rows 9–18. In particular:

- `binding-metadata.mjs` and `renderZigMetadata()` produce reviewable metadata;
  they do not generate or execute a complete V8 wrapper.
- `exposure.mjs` answers a declaration-level question. It cannot prove that a
  global is registered in a realm or that a secure-context check was enforced.
- `binding-cases.mjs` creates expected probe contracts. A process that exits
  successfully without an explicit matching verdict is not a PASS.
- `audit.mjs` compares projected inventories and validates provenance. It is
  not a WPT run, a DOM behavior test, or a native compilation result.

The safe migration direction is therefore `koko-core -> adapter boundary <-
koko-idl`: use the core artifacts as read-only reference evidence, keep V8,
DOM, scheduler and handle ownership in core, and let the standalone compiler
provide deterministic IR, policy metadata and generated contracts.
