# Conformance checkpoint — 2026-12-16

Repository: `koko-idl`  
Branch: `main`  
Latest implementation checkpoint: `4ce394e`  
Checkpoint report commit: `856b21d`

## Verified state

- Inventory keys: `724/724` preserved.
- Status: `181 PASS`, `543 UNTESTED`, `0 FAIL`.
- Grammar alternatives: `312/312` across `117` pinned WHATWG productions.
- Parser reference corpus: `31 accepted / 6 rejected`.
- Semantic reference corpus: `21 accepted / 54 rejected`.
- Scalar conversion runner: `conversion.zig 7/7`, `strings.zig 3/3`.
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

## Remaining blockers / next work

- Semantic: `197` rows remain UNTESTED; next high-value clusters are union/callback/dictionary matrices, legacy extended-attribute catalog and remaining Gecko parser cases.
- Conversion: `140` rows remain UNTESTED. Scalar code has focused tests, but all widths and independent vectors still need coverage; composite dictionary/sequence, nullable/union, record, buffer-source and Promise algorithms need adapter contracts.
- IR/codegen: no inventory rows are currently assigned, but independent audit identified missing stable IDs, spans, declaration ordering, inheritance resolution and generated-Zig compilation coverage.
- Runtime: `206` rows remain UNTESTED; JavaScript-engine behavior is intentionally not claimed by the runtime-neutral adapter.
- No PASS was added for these blocked or partially covered areas.

## Reproduction

From the repository root:

```powershell
$env:Path = "F:\koko-project\.tools\zig-x86_64-windows-0.17.1;$env:Path"
py conformance/workflow.py validate
py conformance/workflow.py test
```
