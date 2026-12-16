# Conformance checkpoint — 2026-12-16

Repository: `koko-idl`  
Branch: `main`  
Latest implementation checkpoint: `920f7d0`; metadata is recorded in the current large-batch commit.

## Verified state

- Inventory keys: `724/724` preserved.
- Status: `410 PASS`, `314 UNTESTED`, `0 FAIL` (`405` inventory rows verified; five inventory metadata requirements are included only in progress).
- Grammar alternatives: `312/312` across `117` pinned WHATWG productions.
- Parser reference corpus: `31 accepted / 6 rejected`.
- Semantic reference corpus: `21 accepted / 55 rejected`; semantic suite `95/95`.
- Conversion runners: `conversion.zig 50/50`, `strings.zig 48/48`, `composite.zig 64/64` (including unified mappings, BigInt and string policies, detached/shared BufferSource policy, property-result lifetime, transactional cleanup, async sequence ownership and keyed-collection contracts).
- Runtime runner: `runtime.zig 36/36`, including typed maplike/setlike iterator/forEach dispatch, unified legacy indexed/named operations, observable-array trap contracts, callback/operation dispatch, legacy prototype ownership and explicit Unsupported boundaries.
- IR/codegen runners: `ir.zig 107/107`, `codegen.zig 139/139`, including source-span validation, source-order metadata, typedef/reference resolution, callbacks/namespaces, aggregate manifests, inheritance/includes materialization, graph-cycle validation, parameter/include invariants, generated-Zig and bounded opaque coverage.
- Stability: `fuzz.zig 144/144`; deterministic stress covered 2,000 malformed inputs and 256 mutations, with 9 parser/semantic/IR/codegen fixtures and reproducible ReleaseFast benchmark checksums. Native coverage-guided fuzzing remains unsupported by Zig on Windows.
- Full workflow: `validate` and `test` pass with the pinned Zig `0.17.1` toolchain.
- `koko-core` was not built.

## Batches completed

- `3d5df49`: optional-before-required argument handling, variadic overload tail safety, and `[AllowResizable]`/`[AllowShared]` validation.
- `beae0ef`: refreshed semantic evidence and checkpoint metadata.
- `83e01d2`: adapter-backed scalar conversion entry points, conversion reference runner, pinned conversion anchors and corrected conversion package ownership.
- `5780d06`: canonical unrestricted float/double NaN payloads and corrected string symbol mappings.
- `ba32529`: callback-interface cardinality, constant exposure and inheritance validation.
- `863bf11`: integer/float literal range validation.
- `fb8b2c7`: dictionary argument/default rules, typedef resolution and union distinguishability.
- `7379975`: namespace overload and constant validation.
- `4ce394e`: semantic checkpoint and current corpus evidence.
- `f0bbc52`: reject `null` defaults for non-nullable object types.
- `5de776a`: adapter-backed DOMString, USVString and ByteString conversion entry points.
- `27434ea`: map adapter-backed string conversion symbols in the implementation map.
- `e4411a2`: include structural metadata in stable IR identifiers.
- `8162b33`: preserve conversion cleanup ownership and original errors.
- `2621ff7`: preserve runtime iterator-close and exception contracts.
- `89094d0`: compile deterministic generated-Zig codegen fixtures.
- `faac5cb`: add bounded record-key enumeration/lifetime contracts with cleanup tests.
- `917e42c`: add ordered own String/Symbol property-key and idempotent cleanup contracts.
- `cc0dc2f`: emit deterministic record entry-slice contracts in codegen.
- `5ff9c62`: exclude callback interfaces from nullable dictionary distinguishability checks.
- `713d203`: validate legacy extended-attribute applicability clusters.
- `492ae4a`: preserve mixed source declaration order, inheritance and includes in IR.
- `b1cbcf3`: add bounded BufferSource metadata, lifetime and cleanup contracts.
- `2b0ebf9`: add nullable and bounded non-speculative union conversion contracts.
- `b05b1c9`: map the verified composite and BufferSource symbols to their pinned requirements.
- `d5be2b9`: map the verified legacy semantic applicability test to its four inventory rows.
- `ca360c3`: emit bounded opaque Promise/BufferSource/union codegen contracts with malformed-shape tests.
- `28689fd`: enforce generated collection member surfaces and async iterable overload constraints.
- `e3b38ca`: add one-shot Promise resolution and observation contracts with rejection identity preservation.
- `4cecd85`: add bounded record key/value conversion with cleanup and collision semantics.
- `e359b6b`: preserve source spans through IR lowering and deterministic serialization.
- `a19b500`: validate ObservableArray element and applicability restrictions.
- `222a266`: add bounded maplike/setlike runtime contracts with ordered cleanup.
- `755480a`: add async iterator acquisition, Promise forwarding and close-capability cleanup.
- `dc14dec`: add bounded async sequence ownership and FrozenArray/ObservableArray materialization contracts.
- `4d412bd`: validate Global structural restrictions and overload exposure consistency.
- `1c5eed7`: materialize IR inheritance/includes and emit typed collection/constructor contracts.
- `3ad6e13`: add Symbol-aware property, has, callable and construct runtime contracts.
- `0f047c3`: add adapter-backed numeric and string conversion matrices with ownership/error coverage.
- `5cd7f78`: add callback constructors, callback/dictionary distinguishability and residual legacy attribute matrices.
- `358d28f`: resolve IR typedef/reference chains and stabilize callback/namespace/collection codegen.
- `436c7b4`: add generic member, overload and legacy platform-object runtime dispatch.
- `fac9378`: harden 64-bit numeric conversion boundaries and string cleanup ownership.
- `2e4fe99`: preserve lowering metadata and harden constants, attributes and generated-Zig validation.
- `7278ee3`: resolve semantic aliases and tighten defaults, extended-attribute and callback-constructor rules.
- `5a4ad23`: correct callback-constructor Promise restriction after full regression and update semantic formatting.
- `509c2e3`: align bounded integer semantics and string failure cleanup.
- `8f4cf78`: add own-property/prototype, unified legacy/collection dispatch and Promise cancellation guards.
- `94127c1`: harden semantic overload and definition matrices.
- `5d6bd47`: preserve merged IR metadata and harden cross-definition graphs/codegen emission.
- `5a6d8dc`: add capability-based exact ToNumeric/ToBigInt storage and string policies.
- `5f86de8`: harden descriptor/legacy/collection runtime contracts and Promise cancellation guards.
- `245ebdd`: complete the next semantic overload, union, constructor and target-applicability matrix.
- `5fed58c`: validate declaration manifests and emitted IR/Codegen contracts.
- `5a830fe`: validate runtime host boundaries and cleanup contracts.
- `fbcba4a`: harden legacy exposure, collection and BigInt semantic rules.
- `cc5fdf5`: materialize aggregate graphs and validate manifests.
- `30ccb04`: add transactional nullable/union/sequence/record conversion mapping.
- `372cafb`: separate legacy internal-method runtime capabilities and harden Promise object validation.
- `d15946f`: add capability-based general WebIDL mappings and iterator cleanup rules.
- `922d2b6`: harden IR/codegen source-backed manifests, identifier escaping and generated contracts.
- `3f65260`: resolve conditional security attributes, Global partial interfaces and typedef-resolved special operations.
- `ba7d5bb`: complete scalar conversion widths, strings and Promise/BufferSource capability boundaries.
- `9b7411b`: harden duplicate own-key, iterator-object, async-close and collection host contracts.
- `b16d0b1`: harden Promise attribute rules, typedef defaults and inherited collection conflicts.
- `e920d4c`: validate IR source metadata and Codegen parameter/include/identifier invariants.
- `325e25f`: finalize formatted scalar and host-boundary conversion batch.
- `0dd5a3f`: enforce primitive constant types and literal/default compatibility.
- `61b85d8`: harden async ownership, nullable cleanup and string exception boundaries.
- `cb93a18`: complete neutral collection methods, async settlement and platform boundaries.
- `ade3905`: harden Promise/BufferSource ownership, union no-retry and record cleanup.
- `eb7ef01`: adapt typed maplike/setlike capabilities with invariant cleanup.
- `f087004`: preserve source-order contracts through IR and Codegen.
- `9626b77`: harden constants, legacy attributes, callback/union/nullable and collection matrices.
- `ac70603`: complete typed runtime operation, collection, legacy-property and observable-array dispatch contracts.
- `d60572d`: complete conversion type-mapping, BufferSource policy, property-result cleanup and async-close ownership contracts.
- `90aa054`: validate aggregate attribute contexts, collection override signatures and iterable indexed-property contracts.
- `8484ea5`: preserve IR/codegen source metadata and deterministic contracts across the large batch.
- `38f8930`, `af81b64`, `9bf1116`, `335371c`, `2ddf35f`, `920f7d0`: large Semantic, Conversion, Runtime, Stability and IR/Codegen batch; integration fixtures aligned with the stricter semantic rules.

## Remaining blockers / next work

- Semantic: `147` rows remain UNTESTED; next high-value clusters are the remaining Gecko parser catalog, default/union/collection matrices and unverified type rows.
- Conversion: `52` rows remain UNTESTED. Scalar widths, floats, BigInt, strings, async ownership and selected Promise/BufferSource/nullable/record rules are covered; broader normative algorithm and differential evidence remain open.
- IR/codegen: no inventory rows are currently assigned. Stable IDs, typedef/reference resolution, callbacks/namespaces, mixed declaration ordering, inheritance/includes materialization, source spans, typed collection contracts and generated compilation are covered; full engine binding emission remains open.
- Runtime: `115` rows remain UNTESTED; JavaScript-engine behavior is intentionally not claimed by the runtime-neutral adapter, including synthesized collection methods, construct semantics and async Promise settlement.
- No PASS was added for these blocked or partially covered areas.

## Reproduction

From the repository root:

```powershell
$env:Path = "F:\koko-project\.tools\zig-x86_64-windows-0.17.1;$env:Path"
py conformance/workflow.py validate
py conformance/workflow.py test
```
