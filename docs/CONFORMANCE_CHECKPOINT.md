# Conformance checkpoint — 2026-12-16

Repository: `koko-idl`  
Branch: `main`  
Latest implementation checkpoint: `3f65260`; checkpoint report commit: `3f65260`.

## Verified state

- Inventory keys: `724/724` preserved.
- Status: `263 PASS`, `461 UNTESTED`, `0 FAIL` (`258` inventory rows verified; five inventory metadata requirements are included only in progress).
- Grammar alternatives: `312/312` across `117` pinned WHATWG productions.
- Parser reference corpus: `31 accepted / 6 rejected`.
- Semantic reference corpus: `21 accepted / 55 rejected`; semantic suite `78/78`.
- Conversion runners: `conversion.zig 45/45`, `strings.zig 35/35`, `composite.zig 49/49` (including capability-based general mappings, exact ToNumeric/ToBigInt, transactional nullable/union/sequence/record cleanup, scalar matrices, async sequence ownership, Frozen/ObservableArray materialization and keyed-collection contracts).
- Runtime runner: `runtime.zig 24/24`, including descriptor/prototype validation, own-property hooks, member/legacy dispatch, separated legacy internal-method capabilities, iterator-close, async iterator Promise forwarding, Symbol-aware property/call/construct, exception identity, own-key, BufferSource, Promise and keyed-collection contracts.
- IR/codegen runners: `ir.zig 94/94`, `codegen.zig 117/117`, including typedef/reference resolution, callbacks/namespaces, aggregate manifests, inheritance/includes materialization, graph-cycle validation, typed collection contracts, source-span, generated-Zig and bounded opaque coverage.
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

## Remaining blockers / next work

- Semantic: `164` rows remain UNTESTED; next high-value clusters are the remaining Gecko parser catalog, legacy exposure/security attributes and full default/union/collection matrices.
- Conversion: `94` rows remain UNTESTED. Scalar, general capability mappings, exact BigInt and transactional nullable/union/sequence/record tests are covered; async scheduling, Promise algorithms and broader host/differential evidence remain open.
- IR/codegen: no inventory rows are currently assigned. Stable IDs, typedef/reference resolution, callbacks/namespaces, mixed declaration ordering, inheritance/includes materialization, source spans, typed collection contracts and generated compilation are covered; full engine binding emission remains open.
- Runtime: `202` rows remain UNTESTED; JavaScript-engine behavior is intentionally not claimed by the runtime-neutral adapter, including prototype/Symbol semantics, synthesized collection methods, construct semantics and async Promise settlement.
- No PASS was added for these blocked or partially covered areas.

## Reproduction

From the repository root:

```powershell
$env:Path = "F:\koko-project\.tools\zig-x86_64-windows-0.17.1;$env:Path"
py conformance/workflow.py validate
py conformance/workflow.py test
```
