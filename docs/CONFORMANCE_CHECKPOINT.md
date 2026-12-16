# Conformance checkpoint — 2026-12-16

Repository: `koko-idl`  
Branch: `main`  
Latest implementation checkpoint: `1c5eed7`; checkpoint report commit: `d187222`.

## Verified state

- Inventory keys: `724/724` preserved.
- Status: `181 PASS`, `543 UNTESTED`, `0 FAIL`.
- Grammar alternatives: `312/312` across `117` pinned WHATWG productions.
- Parser reference corpus: `31 accepted / 6 rejected`.
- Semantic reference corpus: `21 accepted / 55 rejected`; semantic suite `64/64`.
- Conversion runners: `conversion.zig 21/21`, `strings.zig 18/18`, `composite.zig 39/39` (including async sequence ownership, Frozen/ObservableArray materialization, nullable, union, bounded record key/value and keyed-collection contracts).
- Runtime runner: `runtime.zig 14/14`, including iterator-close, async iterator Promise forwarding, exception identity, own-key, BufferSource, Promise and keyed-collection contracts.
- IR/codegen runners: `ir.zig 73/73`, `codegen.zig 82/82`, including inheritance/includes materialization, typed collection contracts, source-span, generated-Zig and bounded opaque coverage.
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

## Remaining blockers / next work

- Semantic: `197` rows remain UNTESTED; next high-value clusters are union/callback/dictionary matrices, legacy extended-attribute catalog and remaining Gecko parser cases.
- Conversion: `140` rows remain UNTESTED. Numeric/string, cleanup, nullable/union, bounded BufferSource, record key/value, async sequence ownership and array materialization have focused tests; async scheduling, Promise algorithms and broader host/differential evidence remain open.
- IR/codegen: no inventory rows are currently assigned. Stable IDs, mixed declaration ordering, inheritance/includes materialization, source spans, typed collection contracts and generated compilation are covered; full type resolution and broader emission remain open.
- Runtime: `206` rows remain UNTESTED; JavaScript-engine behavior is intentionally not claimed by the runtime-neutral adapter, and async Promise settlement remains host-owned.
- No PASS was added for these blocked or partially covered areas.

## Reproduction

From the repository root:

```powershell
$env:Path = "F:\koko-project\.tools\zig-x86_64-windows-0.17.1;$env:Path"
py conformance/workflow.py validate
py conformance/workflow.py test
```
