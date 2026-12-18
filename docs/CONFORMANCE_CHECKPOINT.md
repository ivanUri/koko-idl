# Conformance checkpoint — 2026-12-17

Repository: `koko-idl`  
Branch: `main`  
Latest historical workflow checkpoint: `3e2d75b`; primitive standalone
implementation checkpoints are `765e03d`, `ddd780f`, `85301db`, `2c3ba42`,
`327cb8d`, `5e4eeb6` and `0179ca1`.

## Primitive binding checkpoint — 2026-12-18

Primitive batches A–D are implemented in commits `765e03d`, `ddd780f`,
`85301db` and `2c3ba42`. The current standalone evidence is: Zig 0.17.1
root suite `412/412` with `-fno-fuzz`; binding ABI `11/11`; binding-codegen
`9/9`; and generated calculator binding compilation plus native callback
execution, plus a generated all-14-primitive wrapper execution, passed via
`conformance/test_binding_codegen.py`; the generated static/namespace/constant
and maplike wrappers also compile and execute native callbacks.

The 724-row conformance denominator is unchanged. These results verify the
runtime-neutral compiler/ABI slice only. V8/WPT differential execution,
BufferSource/typed-array engine behavior and koko-core migration are BLOCKED
until the separate Batch F integration gate; no PASS is recorded for them.

The current collection slice is intentionally host-owned: maplike, setlike and
iterable descriptors preserve operation names, key/value/callback categories,
readonly mutator policy and extended attributes. The standalone maplike
fixture executes `get` and `set`; engine-backed iterator materialization and
brand/lifetime behavior remain unverified.

## Continuation checkpoint - 2026-12-19

The standalone executable binding regression now verifies that generated
`maplike.get` descriptors carry an explicit `allows_undefined` result bit.
Missing keys and stored nullable values therefore retain distinct native value
identity. The runtime collection contract also accepts the optional host
`keyedCollectionSameValueZero` comparator for setlike entry validation; the
identity fallback is retained only for legacy canonical-handle hosts.

Final standalone evidence on Zig 0.17.1 Windows x86_64: root `zig build test`
reports `414/414` in Debug, ReleaseSafe, ReleaseFast and ReleaseSmall;
binding module `83/83`; binding-codegen module `136/136`; workflow groups
conversion `166`, runtime/composite `113`, IR/parser/semantic `128`, and
codegen `171`; P1 standalone runtime/memory `74/74` and type/codegen `5/5`;
and the generated-binding, stress, external-corpus and benchmark gates pass.
The conformance denominator remains `724` with `697 PASS`, `27 UNTESTED`,
`0 FAIL`; these changes do not promote inventory rows. Native coverage-guided
fuzzing is `BLOCKED` by Zig 0.17.1 Windows COFF support, not by a reproduced
project crash. Real-engine differential remains `BLOCKED` because no pinned
WebIDL bridge exists. No koko-core build or source was accessed.

The combined `conformance/p1/workflow_p1.py test` is not recorded as PASS:
its evidence recorder rewrites protected P1 inventory/progress files before the
core-parity audit, so the same-run audit reports metadata dirtiness. The
generated metadata was discarded, and the independent core-parity audit then
passed `3/3`; this is a workflow hygiene issue, not a koko-core source change.

## Verified state

- Inventory keys: `724/724` preserved.
- Status: `697 PASS`, `27 UNTESTED`, `0 FAIL` (`692` inventory rows verified; five inventory metadata requirements are included only in progress).
- Grammar alternatives: `312/312` across `117` pinned WHATWG productions.
- Parser reference corpus: `31 accepted / 6 rejected`.
- Semantic reference corpus: `21 accepted / 55 rejected`; semantic suite `103/103`, with all 81 tracked Gecko fixture rows, flattened nested-union/nullable-member rules, included-mixin toJSON classification, ByteString scalar boundaries, exposure-subset rules with mixin/include ownership boundaries, 30 labeled section behavior cases and source-span boundaries covered by explicit diagnostics.
- Conversion runners: `conversion.zig 151/151`, `strings.zig 73/73`, `composite.zig 98/98` (including detached/shared/resizable BufferSource algorithms, reverse string mappings, canonical BigInt views, rollback ownership, unified mappings, property-result lifetime, transactional cleanup, async sequence ownership, FrozenArray/ObservableArray materialization and the native UTF-8/WTF-8 boundary).
- Semantic targeted runner: `semantic.zig 104/104`, including declaration-level `[Serializable]`, DOMException-derived naming/constructor/message rules and the pinned QuotaExceededError fragment.
- Runtime runner: `runtime.zig 65/65`, including canonical legacy array-index recognition, stateful maplike/setlike method contracts, partial unified-dispatch fallback to typed collection capabilities, partial legacy-property dispatch fallback to typed indexed/named capabilities, legacy `[[Set]]` Receiver handling and generic fallback, callback-constructor object/result validation, primitive receiver rejection before ordinary/legacy/collection/iterator internal-method dispatch, realm identity validation for created exceptions, legacy named-property visibility/descriptor and global `SetPrototypeOf` boundaries, observable-array indexed/length descriptor invariants and malformed-trap cleanup, the legacy platform and observable-array `[[PreventExtensions]]` false invariants, LegacyLenientSetter/LegacyLenientThis receiver policies, named-property internal methods, callback-interface object conversion and callable dispatch, realm-qualified simple/DOM/derived exception creation, realm/environment, security, overload, factory, iterator, namespace, exception, platform materialization, property-based `toString`/iterator protocol dispatch, realm-local global references, duplicate-key rejection, USVString surrogate replacement, default toJSON inheritance collection, async iterator state, QuotaExceededError serialization/deserialization and host-created Promise capability boundaries.
- IR/codegen runners: `ir.zig 125/125`, `codegen.zig 167/167`, including stable IDs for all top-level declaration kinds, deterministic source manifests, byte escaping, recursive source-span/order validation across declarations, members, parameters, nested types and extended attributes, unnamed/special operation identifiers, typedef/reference resolution, callbacks/namespaces, inheritance/includes materialization, graph-cycle validation, allocation-failure cleanup and generated-Zig compilation.
- Stability: `fuzz.zig 260/260`; deterministic stress covered 2,000 malformed inputs and 256 mutations, with allocation-failure cleanup, independent differential matrix and reproducible ReleaseFast benchmark checksums. Native coverage-guided fuzzing remains unsupported by Zig on Windows.
- Last full workflow: `validate` and `test` passed at integration checkpoint `3e2d75b` with Zig `0.17.1`; the workflow covered malformed stress `2000`, mutation corpus `256`, grammar `312/312`, parser `31 accepted / 6 rejected`, semantic `21 accepted / 55 rejected`, conversion `151/151`, strings `73/73`, runtime/composite `107/107`, IR `125/125` and codegen `167/167`.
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
- `86e4437`, `bc62641`, `978888e`, `e52da2f`, `7211513`: generalized special-operation runtime dispatch, reverse conversion ownership, residual semantic rules, deterministic IR/Codegen manifests and stability hardening.
- `9e67aa0`, `2accda3`, `590f00e`, `8a33376`, `f77c760`: differential stability coverage, Gecko fixture diagnostics, BigInt/rollback normalization, stateful map/set method contracts and IR/Codegen byte/source validation.
- `35d0c7f`, `a21b53e`, `d813b6d`, `20e6247`, `84d95b4`: remaining Gecko diagnostics, bounded Conversion/Composite algorithms, named-property and async Runtime contracts, IR/Codegen metadata validation, and Stability differential/benchmark coverage.
- `2144bfb`: detached/shared/resizable BufferSource and materialization algorithms with direct WHATWG anchors; runtime platform contracts for environment, security, overload, factory, iterator, namespace and exceptions; semantic legacy-attribute evidence.
- `2a914ef`: platform materialization helpers, constant/attribute descriptor generation, property-result lifetime conversion and eight direct WHATWG algorithm anchors.
- `04ed831`: host-created Promise capability creation/settlement with one-shot cleanup, plus direct CrossOriginIsolated and Default binding-example validation; five Promise/example inventory rows moved to PASS.
- `5f07258`: direct semantic matrix covering all remaining primitive, string, object, symbol and async-iterable type rows; twenty inventory rows moved to PASS.
- `8434c60`: runtime LegacyLenientSetter no-op and LegacyLenientThis receiver applicability contracts; two inventory rows moved to PASS.
- `61bbb2b`: runtime unified keyed-collection dispatch now falls back only on `Unsupported` to typed maplike/setlike capabilities; eleven pinned algorithm rows moved to PASS.
- `9241035`: enforce the pinned legacy platform `[[PreventExtensions]]` false invariant and refresh the related section evidence; one algorithm row moved to PASS.
- `376cbc4`: compose partial unified legacy-property dispatch with typed indexed/named hooks; two pinned algorithm rows moved to PASS.
- `32e096a`, `0eb11a8`: enforce and normalize the observable-array `preventExtensions` false invariant, including direct trap dispatch, and refresh its algorithm/section evidence.
- `9ef01a2`, `96d1fbd`: harden floating-point normalization and repair seven stale pinned integer/float source anchors; direct conversion evidence covers ties-to-even, signed zero, restricted/unrestricted non-finite policy and Number construction.
- `dcfce99`: correct callback-interface object conversion and callable dispatch with canonical `undefined` receiver, add realm-qualified simple/DOM/derived exception creation, and move six pinned runtime algorithm rows to PASS with direct `runtime.zig 52/52` evidence.
- `28d82ee`: add the host-preserving `throwException` boundary and move the pinned throw-exception algorithm row to PASS with direct runtime evidence.
- `0e88a1a`: implement canonical legacy array-index recognition and make semantic attribute lookup span partial-interface fragments; one new runtime row moved to PASS and three PutForwards rows were refreshed with direct evidence.
- `7885ac9`: make legacy platform `[[PreventExtensions]]` return `false`
  without consulting host state and extend semantic fragment lookup across
  indexed getters, writable attributes, unforgeable members and `toJSON`;
  targeted runtime `53/53` and semantic `99/99` pass. Existing evidence was
  refreshed, so the ledger remains `605 PASS`, `119 UNTESTED`, `0 FAIL`.
- `589fabc`: route legacy `[[GetOwnProperty]]` through the visibility-aware
  adapter when available and verify both `ignoreNamedProps` branches with
  descriptor validation and one-shot cleanup; runtime remains `53/53`. Two
  directly tested algorithm rows moved to PASS, giving `607 PASS`, `117
  UNTESTED`, `0 FAIL`.
- `d096daf`: complete the exact-Receiver branch of legacy `[[Set]]`, prefer
  typed indexed/named setters, and use a canonical String-key generic fallback
  when no typed setter exists; targeted runtime `54/54` passes. Existing
  `#L14065` evidence was refreshed; the ledger remains `607 PASS`, `117
  UNTESTED`, `0 FAIL`.
- `e23396c`: add `isConstructor`-aware callback construction validation and
  reject malformed primitive construction results; targeted runtime `55/55`
  passes. One callback-constructor algorithm row moved to PASS, giving
  `608 PASS`, `116 UNTESTED`, `0 FAIL`.
- `a4e18ef`: aggregate collection declarations, inherited surfaces, generated
  member conflicts and mutator signatures across same-name partial-interface
  fragments; targeted semantic `99/99` passes. Existing collection evidence was
  refreshed, so the ledger remains `608 PASS`, `116 UNTESTED`, `0 FAIL`.
- `bab7f30`: add explicit UTF-8/WTF-8 encoding at the native string boundary,
  preserving valid pairs and distinguishing replacement from surrogate-code-point
  encoding; strings targeted suite `73/73` passes.
- `df9135a`: reject primitive values before legacy platform and observable-array
  internal-method host dispatch; runtime targeted suite `56/56` passes.
- `1df6dc8`: emit deterministic Zig identifiers for unnamed/special operations and
  reject generated-name collisions; IR `120/120` and codegen `161/161` pass.
- `ba2c6cd`: record direct runtime evidence for legacy `[[DefineOwnProperty]]` and
  `[[OwnPropertyKeys]]` object-boundary checks; ledger is `610 PASS`, `114
  UNTESTED`, `0 FAIL`.
- `46145db`: apply the same primitive-receiver boundary to unified
  `maplike`/`setlike` dispatch; targeted runtime remains `56/56`. No ledger row
  was promoted without an independent engine-level oracle.
- `2110322`: harden numeric and string token predicates, implement flattened
  union-member and nullable-member algorithms, account for included mixins in
  `toJSON` classification, and validate annotated type boundaries. Semantic
  targeted suite `100/100`; three directly evidenced algorithm rows moved to
  PASS, giving `613 PASS`, `111 UNTESTED`, `0 FAIL`.
- `6caa4cb`: expand direct integer/decimal/string literal and effective-overload
  coverage, including float overflow and constructor/variadic shapes.
- `5104a34`: add a labeled behavior matrix for 27 declaration/type/member
  sections and predefined callback/buffer types.
- `c0cf4ae`: cover names, extensibility and privacy/security scope anchors with
  direct accept/reject cases; the ledger is now `647 PASS`, `77 UNTESTED`,
  `0 FAIL`.
- `4f8180a`: reject primitive receivers before ordinary, legacy, keyed-
  collection and iterator internal-method host dispatch; targeted runtime
  `57/57` after integration.
- `b3d44ab`: require realm identity on host-created simple/DOM/derived
  exceptions.
- `d705f22`: preserve source spans for definitions, members, types, dictionary
  members and extended attributes; targeted parser `26/26`, semantic `102/102`,
  runtime `57/57`; 31 direct runtime algorithm rows moved to PASS, giving
  `678 PASS`, `46 UNTESTED`, `0 FAIL`.
- `d691571`: harden legacy visibility, `DefineOwnProperty`, `OwnPropertyKeys`,
  `SetPrototypeOf` and observable-array indexed/length descriptor invariants;
  targeted runtime `58/58`.
- `e5d361c`: enforce effective exposure subsets for partial interfaces and
  interface mixins; semantic targeted suite `103/103`.
- `b2fde68`: preserve parameter source-span metadata in generated contracts
  while keeping signature assertions stable; `zig build test` passes `371/371`.
  Four runtime algorithm rows moved to PASS, giving `682 PASS`, `42 UNTESTED`,
  `0 FAIL`.
- `aeb8aa5`: preserve the distinction between primary/partial interface exposure
  and mixin member exposure, keeping the include target responsible for the
  final intersection; full pinned workflow passed after the correction.
- `f7aa7bd`: validate observable-array `length` and indexed descriptor shapes,
  dense own-key ordering and one-shot cleanup for malformed descriptors; runtime
  targeted suite remains `58/58` and the four direct legacy/observable rows now
  point at this checkpoint.
- `3a614d3`: add property-based `toString`, synchronous/asynchronous iterator
  `next`/`return`, Promise adoption, no-return, cleanup and exception identity
  boundaries; runtime targeted suite `59/59`, five direct algorithm rows moved
  to PASS, giving `687 PASS`, `37 UNTESTED`, `0 FAIL`.

## Remaining blockers / next work

- Semantic: `14` rows remain UNTESTED: introduction, general IDL, exception/
  DOMException, JavaScript-binding/common, acknowledgements, grammar,
  conventions and conformance scope anchors, plus three example method-step
  algorithms (`toJSON` and `supports`) that require executable binding/runtime
  semantics. The tracked Gecko parser denominator is complete.
- Conversion: no rows remain UNTESTED in the current ledger. Scalar widths, float normalization, BigInt, reverse string ownership, async ownership, bounded BufferSource/materialization and selected Promise/nullable/record rules are covered; broader normative algorithm evidence remains open.
- IR/codegen: no inventory rows are currently assigned. Stable IDs, typedef/reference resolution, callbacks/namespaces, mixed declaration ordering, inheritance/includes materialization, source spans, typed collection contracts and generated compilation are covered; full engine binding emission remains open.
- Runtime: `13` rows remain UNTESTED; JavaScript-engine behavior is intentionally not claimed by the runtime-neutral adapter, including full construct semantics, namespace/exception objects, observable host synthesis/order, backing-list mutation/conversion and async Promise settlement despite the stateful map/set, named-property, callback-interface, global-reference, string, toJSON, serialization and platform-boundary contracts now covered.
- No PASS was added for these blocked or partially covered areas.

## Reproduction

From the repository root:

```powershell
$env:Path = "F:\koko-project\.tools\zig-x86_64-windows-0.17.1;$env:Path"
py conformance/workflow.py validate
py conformance/workflow.py test
```
