# Implementation status — 2026-12-18

## Primitive binding execution status — 2026-12-18

- Batch A: `DONE` — canonical BigInt IR/contract lowering and fail-closed
  primitive/typed-array mapping guards.
- Batch B: `DONE` — exact 8 integer, 4 float, boolean and BigInt native kinds;
  numeric policy descriptors; owned multi-limb BigInt cleanup; generated
  descriptor metadata.
- Batch C: `DONE` — lossless DOMString/USVString/ByteString ABI storage,
  any/symbol/undefined/object identity, exact typed-array/BufferSource result
  capabilities, and exception/lifetime coverage.
- Batch D: `DONE` — nullable/optional/default/omitted state, trailing
  variadic arguments, fixed-arity excess rejection and scalar overload
  selection before conversion.
- Batch E: `VERIFIED` — formatting, build, all four optimize-mode test gates,
  deterministic reference workflow, generated primitive/declaration/collection
  binding compile/execute smoke and evidence records pass; full engine/V8
  execution remains a separate Batch F gate.

PRIM-01: `VERIFIED` (canonical IR, exact constants, ABI BigInt ownership).
PRIM-02: `VERIFIED` (width/sign and modulo/clamp/enforce-range metadata).
PRIM-03: `VERIFIED` (float variants and BigInt ABI; host conversion algorithms
remain in `conversion.zig`).
PRIM-04: `VERIFIED` (three distinct string kinds and UTF-16/octet payloads).
PRIM-05: `VERIFIED` (any, symbol, undefined, object and identity paths).
PRIM-06: `VERIFIED` (nullable, optional, default, omitted and variadic).
PRIM-07: `VERIFIED` for the scalar overload slice; unions/dictionaries remain
outside this standalone primitive scope.
PRIM-08: `VERIFIED` for the standalone descriptor slice: all canonical
typed-array and BufferSource categories are emitted losslessly, metadata is
validated, and returned values require explicit host identity capabilities.
Detached/shared/resizable engine behavior and integration are `BLOCKED` in
Batch F.

Standalone evidence uses Zig 0.17.1, root suite `412/412` with `-fno-fuzz`,
binding ABI `11/11`, binding-codegen `9/9`, and generated primitive,
declaration and collection binding compile/execute smoke pass. No V8 or
koko-core claim is made.

## Scope and interpretation

This is a reusable, runtime-independent WebIDL compiler slice. Passing tests below does not imply complete WHATWG Web IDL conformance or production readiness for browser bindings.

Source and AST identifiers are borrowed from the input text. AST and IR nodes are allocated from caller-supplied allocators; use an arena and preserve the source bytes until all references are discarded.

## Current P1 checkpoint

- Canonical multi-file integration is now exposed as `compiler.compileIR`; the
  CLI `generate` command consumes that one lowered module instead of parsing a
  second time.
- `src/binding.zig` is an executable, engine-neutral native binding ABI for a
  vertical slice of constructor, method, attribute and arity-based overload
  calls. It performs receiver checks, argument conversion, return conversion,
  one-shot cleanup and error reporting through explicit host callbacks.
- `src/binding_codegen.zig` and `generate-bindings` emit compilable wrapper
  factories and call entry points for all 14 primitive kinds, exact typed
  arrays/BufferSource categories, composite/named conversion categories,
  static/special/constant/namespace members, supported scalar kinds, and
  concrete maplike/setlike/iterable operation descriptors. Collection
  callbacks remain host-owned; engine object materialization and iterator
  semantics are not silently synthesized.
- The runtime async-iterable contract now exposes
  `createDefaultAsyncIterator`: generated-method preflight completes before a
  host factory is called, the returned handle must be an object, and an
  available realm hook rejects cross-realm iterator objects. Object creation,
  `next` installation, Promise scheduling and engine observability remain
  host-owned.
- Global reference registration also has an exposure-filtered path that
  intersects construct and host environments before materializing initial
  objects, preserves declaration order, and rejects undersized caller scratch
  storage before any global property is defined.
- Evidence for the primitive/declaration/collection slice: binding ABI
  `11/11`, binding-codegen module `9/9`, full root suite `412/412` with
  `-fno-fuzz`; generated calculator, all-14-primitive,
  static/namespace/constant and maplike wrappers compiled and invoked native
  callbacks successfully.
- P1 is not DONE. A real JavaScript engine/V8 harness, complete conversion
  coverage, and koko-core migration remain blocked and are not represented as
  PASS in the 724-row ledger.

## Verification

- Local verification uses Zig 0.17.1 on Windows x86_64; current CI is pinned to the same toolchain.
- Debug, ReleaseSafe, ReleaseFast and ReleaseSmall unit tests pass locally; the direct Zig test suite passes and calculator/web-platform generated contracts compile locally.
- Strict formatting passes locally after the parser/AST expansion.
- Latest full pinned workflow at integration checkpoint `3e2d75b` passes grammar `312/312`, parser
  `31 accepted / 6 rejected`, semantic corpus `21 accepted / 55 rejected`,
  conversion `151/151`, strings `73/73`, runtime/composite `107/107`, IR
  `125/125` and codegen `167/167` on Zig `0.17.1`.
- The current ledger is `697 PASS`, `27 UNTESTED`, `0 FAIL` across 724
  progress requirements. The remaining rows are not converted to PASS merely
  because an adapter symbol exists; runtime-engine synthesis and unverified
  semantic section/algorithm anchors remain explicit blockers.
- A pinned WebIDL2.js parser smoke corpus is verified (31 accepted, 6 rejected);
  full WebIDL2.js/WPT differential coverage and V8 execution are not yet claimed.
  The pinned Linux parser fuzz smoke passed in GitHub Actions run 44.
- The prior pinned conformance workflow passes grammar 312/312, semantic 138/138,
  conversion 137/137, strings 62/62, runtime 46/46, composite 88/88,
  IR 118/118 and codegen 157/157. The current source checkpoint `04ed831`
  additionally passes targeted runtime 47/47 and semantic 98/98, including
  host-created Promise capability settlement and CrossOriginIsolated/Default examples.
- Source checkpoint `5f07258` adds a direct semantic type matrix passing 99/99;
  the conformance ledger is `581 PASS`, `143 UNTESTED`, `0 FAIL`.
- Source checkpoint `8434c60` adds targeted runtime 48/48 coverage for
  LegacyLenientSetter and LegacyLenientThis; the ledger was `583 PASS`,
  `141 UNTESTED`, `0 FAIL`.
- Source checkpoint `61bbb2b` adds targeted runtime 49/49 coverage for
  partial unified maplike/setlike dispatch fallback; the ledger is `594 PASS`,
  `130 UNTESTED`, `0 FAIL`.
- Source checkpoint `9241035` corrects the legacy platform `[[PreventExtensions]]`
  invariant and refreshes its section evidence; the ledger is `595 PASS`,
  `129 UNTESTED`, `0 FAIL`.
- Source checkpoint `376cbc4` adds targeted runtime 50/50 coverage for partial
  unified legacy-property dispatch fallback; the ledger is `597 PASS`,
  `127 UNTESTED`, `0 FAIL`.
- Source checkpoint `0eb11a8` corrects and normalizes the observable-array `preventExtensions`
  invariant and refreshes its evidence; the ledger remains `597 PASS`,
  `127 UNTESTED`, `0 FAIL`.
- Source checkpoint `96d1fbd` hardens floating-point normalization and corrects
  seven stale pinned integer/float anchors; direct conversion evidence covers
  ties-to-even, signed zero, restricted/unrestricted non-finite values and
  Number construction.
- Source checkpoint `dcfce99` corrects callback-interface object conversion and
  callable dispatch with the host's canonical `undefined` receiver, adds
  realm-qualified simple/DOM/derived exception creation, and passes targeted
  runtime coverage `52/52`; the conformance ledger is `603 PASS`, `121
  UNTESTED`, `0 FAIL`.
- Source checkpoint `28d82ee` adds the host-preserving `throwException`
  boundary; targeted runtime coverage remains `52/52` and the ledger is
  `604 PASS`, `120 UNTESTED`, `0 FAIL`.
- Source checkpoint `0e88a1a` adds canonical legacy array-index recognition and
  fixes PutForwards lookup across partial-interface fragments; targeted suites
  pass runtime `53/53` and semantic `99/99`, with `605 PASS`, `119 UNTESTED`,
  `0 FAIL` in the ledger.
- Source checkpoint `7885ac9` makes legacy platform `[[PreventExtensions]]`
  return `false` without consulting host state and extends semantic lookup
  across all same-name partial-interface fragments; targeted suites pass
  runtime `53/53` and semantic `99/99`. Existing evidence was refreshed, so
  the ledger remains `605 PASS`, `119 UNTESTED`, `0 FAIL`.
- Source checkpoint `589fabc` routes legacy `[[GetOwnProperty]]` through the
  visibility-aware adapter when available and verifies both `ignoreNamedProps`
  branches with descriptor validation and one-shot cleanup. Two algorithm rows
  moved to PASS; the ledger is `607 PASS`, `117 UNTESTED`, `0 FAIL`.
- Source checkpoint `d096daf` completes the exact-Receiver branch of legacy
  `[[Set]]`, preferring typed indexed/named setters and falling back to generic
  `[[Set]]` with a canonical String key. Targeted runtime coverage is `54/54`;
  existing `#L14065` evidence was refreshed and the ledger remains `607 PASS`,
  `117 UNTESTED`, `0 FAIL`.
- Source checkpoint `e23396c` adds `isConstructor`-aware callback construction
  validation and rejects malformed primitive construction results. Targeted
  runtime coverage is `55/55`; one callback-constructor algorithm row moved to
  PASS and the ledger is `608 PASS`, `116 UNTESTED`, `0 FAIL`.
- Source checkpoint `a4e18ef` aggregates collection declarations, inherited
  surfaces, generated member conflicts and mutator signatures across same-name
  partial-interface fragments. Targeted semantic coverage is `99/99`; existing
  collection evidence was refreshed and the ledger remains `608 PASS`, `116
  UNTESTED`, `0 FAIL`.
- Source checkpoint `bab7f30` adds explicit UTF-8/WTF-8 native boundary encoding
  with valid-pair scalarization and isolated-surrogate policy tests.
- Source checkpoint `df9135a` rejects primitive targets before legacy and
  observable-array internal-method host dispatch; targeted runtime coverage is
  `56/56`.
- Source checkpoint `1df6dc8` emits deterministic identifiers for unnamed and
  special operations and rejects generated-name collisions; IR/codegen coverage
  is `122/122` and `163/163`.
- Metadata checkpoint `ba2c6cd` records two direct runtime boundary rows; the
  ledger is now `610 PASS`, `114 UNTESTED`, `0 FAIL`.
- Source checkpoint `46145db` extends primitive-receiver rejection to unified
  keyed-collection dispatch; targeted runtime coverage remains `56/56`. The
  inventory remains unchanged because an adapter boundary is not evidence of
  complete JavaScript Map/Set engine semantics.
- Source checkpoint `2110322` hardens numeric/string token validation, follows
  WHATWG flattened-union and nullable-member rules, includes mixin members in
  `toJSON` type classification, and validates ByteString scalar limits. The
  semantic suite passes `100/100`; three direct algorithm rows moved to PASS,
  leaving `613 PASS`, `111 UNTESTED`, `0 FAIL`.
- Source checkpoint `6caa4cb` expands literal and effective-overload evidence;
  `5104a34` adds 27 labeled Semantic section behavior cases; `c0cf4ae` adds
  names, extensibility and privacy/security cases. Semantic now passes `101/101`
  and the ledger is `647 PASS`, `77 UNTESTED`, `0 FAIL`.
- Source checkpoint `4f8180a` rejects primitive receivers before ordinary,
  legacy, keyed-collection and iterator internal-method dispatch; `b3d44ab`
  enforces realm identity for created exceptions. Checkpoint `d705f22` also
  preserves complete AST source spans. Targeted parser `26/26`, semantic
  `102/102` and runtime `57/57` pass; 31 direct runtime rows moved to PASS,
  leaving `678 PASS`, `46 UNTESTED`, `0 FAIL`.
- Source checkpoint `d691571` hardens legacy visibility/descriptor/prototype and
  observable-array descriptor invariants; `e5d361c` enforces effective exposure
  subsets and completes argument spans; `b2fde68` keeps generated signatures
  stable with parameter metadata. Targeted semantic `103/103`, runtime `58/58`
  and `zig build test` `371/371` pass. Four runtime rows moved to PASS, leaving
  `682 PASS`, `42 UNTESTED`, `0 FAIL`.
- Source checkpoint `aeb8aa5` keeps mixin member exposure deferred to the
  including interface while enforcing primary/partial interface subsets. The
  pinned semantic corpus remains `21 accepted / 55 rejected` and the semantic
  suite remains `103/103`.
- Source checkpoint `f7aa7bd` validates observable-array indexed/length
  descriptors, dense own-key ordering and malformed-result cleanup; runtime
  targeted coverage remains `58/58` and the ledger remains `682 PASS`, `42
  UNTESTED`, `0 FAIL`.
- Source checkpoint `3a614d3` adds property-based toString and sync/async
  iterator protocol dispatch with Promise ownership and exception cleanup;
  runtime targeted coverage is `59/59` and the ledger is `687 PASS`, `37
  UNTESTED`, `0 FAIL`.
- Source checkpoints `c0b4d6a` and `0d27ade` add realm-local global references,
  duplicate global identifier rejection, and ordered legacy own-key validation;
  runtime targeted coverage is `61/61`, with three runtime rows moved to PASS.
- Source checkpoint `9a8f27a` validates `[Serializable]` and DOMException-derived
  interface declaration rules, including the pinned QuotaExceededError fragment;
  semantic targeted coverage is `104/104`, with two semantic rows moved to PASS.
- Source checkpoint `c34d830` recursively validates source metadata on generated
  declarations, members, parameters, nested types and extended attributes;
  Codegen targeted coverage is `167/167`; IR targeted coverage is `125/125`.
  The ledger is `692 PASS`, `32
  UNTESTED`, `0 FAIL`.
- Source checkpoint `ad000df` adds USVString surrogate replacement, ordered
  default-toJSON inheritance collection, and async iterator ongoing/finished
  state transitions; runtime targeted coverage is `64/64`, with three runtime
  rows moved to PASS. The ledger is `695 PASS`, `29 UNTESTED`, `0 FAIL`.
- Source checkpoints `4f76e33` and `a1a15e0` correct multi-optional async
  iterable validation and add a QuotaExceededError serialization contract;
  semantic targeted coverage remains `104/104`, runtime is `65/65`, and two
  runtime rows moved to PASS. The ledger is `697 PASS`, `27 UNTESTED`, `0 FAIL`.
- Source checkpoint `3e2d75b` enforces numeric-index-before-named ordering for
  legacy `[[OwnPropertyKeys]]` while preserving sparse indices and cleanup;
  runtime targeted coverage remains `65/65`, and full workflow regression passes.
- The large-batch stability checks pass fuzz 260/260, deterministic malformed
  stress and mutation repeatability, allocation-failure cleanup, and a
  reproducible ReleaseFast benchmark. Native coverage-guided fuzzing is still
  unavailable on the Windows host.

## Feature matrix

| Component | State | Evidence / limits |
| --- | --- | --- |
| Build + CLI | VERIFIED | native build, tests, strict format and CLI smoke on Zig 0.17.1 |
| Lexer | PARTIALLY_IMPLEMENTED | source-backed identifiers, comments, strings, numeric forms and punctuation; Unicode identifier grammar remains |
| AST + parser | PARTIALLY_IMPLEMENTED | interfaces, mixins, partials, callback interfaces, dictionaries, enums, typedefs, callbacks, namespaces, includes, generics, unions, extended attributes, inherited attributes, escaped identifiers, stringifiers, collection declarations and literal defaults |
| Semantic analyzer | PARTIALLY_IMPLEMENTED | symbols, partial groups, typedef/dictionary cycles, callback constructors/interfaces, record keys, enum/default checks, overload ambiguity, callback/dictionary distinguishability, references, inheritance cycles, inherited collection conflicts, generic arity, argument ordering and residual legacy/exposure policy; full prose policy remains |
| Canonical IR | PARTIALLY_VERIFIED | parsed definition/member metadata including dictionary defaults, callback/namespace declarations, typedef/reference resolution, stable IDs, inheritance/includes and deterministic JSON inspection; engine type interning remains |
| Zig contract generator | PARTIALLY_VERIFIED | deterministic declarations compile for calculator and web-platform corpus, including typedef/reference resolution, callbacks/namespaces, stable overload names and typed collection contracts; engine-specific behavior remains outside this backend |
| Executable binding ABI/codegen | PARTIALLY_VERIFIED | `binding.zig` executes native constructor/method/attribute/collection callbacks through explicit host conversion; `binding_codegen.zig` emits exact primitive, named/composite, static, namespace and collection wrappers; no V8/DOM engine is linked |
| Code generation CLI | VERIFIED | check/validate/parse/inspect/dump-ir/generate/generate-bindings/version/help |
| Numeric conversions | PARTIALLY_VERIFIED | all integer/float widths, restricted/unrestricted float handling, adapter-backed ToNumber and exact ToNumeric/ToBigInt limb storage, negative-zero/NaN/error preservation; capability-based any/undefined/boolean/object/symbol/interface/dictionary/enumeration/callback mappings and Promise/BufferSource boundaries are covered; JS-engine differential vectors remain |
| String conversions | PARTIALLY_VERIFIED | distinct DOMString/USVString/ByteString UTF-16 matrix, ownership and failure cleanup; UTF-8 transcoding adapter is pending |
| Runtime adapter | PARTIALLY_VERIFIED | engine-neutral own-property/prototype/extensibility, duplicate-key validation, typed maplike/setlike methods, member/legacy dispatch, separated legacy internal-method capabilities, Symbol-aware property/has/call/construct, overload selection, coercion, lifetime, iterator, Promise and collection contracts; no V8 implementation |
| Diagnostics | PARTIALLY_VERIFIED | source-token locations, machine-readable JSON, and conservative multi-error recovery at definition and interface/dictionary/namespace member boundaries; source maps pending |
| Multi-file compiler | VERIFIED for dependency graph slice | cross-file references, stable sorted symbol IDs and deterministic inheritance/include/type-reference metadata; module loading remains caller-owned |
| WebIDL conformance | NOT_IMPLEMENTED | no pinned WebIDL2.js/WPT differential suite yet |
| Fuzzing / benchmarks | PARTIALLY_VERIFIED | parser fuzz target, 2,000-case malformed stress, 256 deterministic mutations, allocation-failure cleanup, and a seven-sample median ReleaseFast benchmark pass; native Windows coverage-guided fuzzing remains unavailable |
| koko-core migration | BLOCKED | requires native koko-core/V8 compatibility gates and an integration branch |

## Standalone continuation checkpoint - 2026-12-19

Commit `8955ae9` adds executable maplike result semantics and generated-binding
regressions. `TypeDescriptor.allows_undefined` is additive and is emitted only
for generated `maplike.get` results, preserving the distinction between a
missing key (`undefined`) and a present nullable value (`null`). The generated
binding smoke gate passes after its temporary harness copies `runtime.zig` and
implements the required interface brand predicate.

Commit `ea73716` adds the intentionally host-owned runtime change: setlike entry
validation can call `Adapter.keyedCollectionSameValueZero`, while legacy hosts
without that optional callback retain canonical-handle identity validation.
This avoids claiming JavaScript equality from opaque pointer identity.

Final observed gates are root `414/414` in all
four optimize modes, binding `83/83`, binding-codegen `136/136`, workflow
conversion `166`, runtime/composite `113`, IR/parser/semantic `128`, codegen
`171`, P1 standalone `74/74` plus `5/5`, and the stability stress/contract/
benchmark gates. PRIM-01 through PRIM-08 remain `VERIFIED` for the standalone
runtime-neutral scope documented above. No ledger denominator or PASS count is
changed by these ABI-boundary regressions. Real V8/koko-core behavior remains
`BLOCKED`.

## Known limitations

- Parser still does not cover every current/legacy WebIDL production, including Unicode identifier normalization and all buffer/Promise rules. Extended attributes retain balanced raw argument slices, while the defined simple identifier/integer lists remain split into values. Enum members are restricted to string literals and supported generic containers enforce their required arity. Default-value parsing covers scalar/string and empty `[]`/`{}` literals, with basic scalar/container/enum compatibility checks; the complete WebIDL default-value matrix remains pending. Inherited attributes are represented in AST/IR and semantic validation rejects readonly/static combinations; leading-underscore identifier escaping and reserved definition/member names are enforced. Semantic validation now checks `[Clamp]`/`[EnforceRange]` as integer-only, argument/member qualifiers, mutual exclusion, and readonly-attribute restrictions, plus the syntax and target shape of `[Exposed]`/`[Global]`, `[NewObject]`/`[Default]`/`[PutForwards]`, `[SameObject]`/`[Replaceable]`, and the covered legacy applicability rules for `[LegacyLenientSetter]`, `[LegacyLenientThis]`, `[Unscopable]`, `[LegacyUnforgeable]`, and callback-only `[LegacyTreatNonObjectAsNull]`.
- Lexer uses an ASCII fast path; Unicode identifier validation and full escape normalization are pending.
- Semantic analysis is deterministic and now applies the WHATWG distinguishability category matrix, flattened nested-union and nullable-member rules, callback/dictionary combinations and overloads, validates callback constructors/interfaces and residual legacy interface attributes, enforces UTF-8/ByteString literal boundaries and recognizes predefined Function/VoidFunction callback types. Remaining prose/exception/DOMException anchors, JavaScript method-step behavior and exact runtime conversion remain pending. The compiler now emits a deterministic dependency graph for cross-file planning; module loading remains caller-owned.
- Contract codegen emits native declarations and opaque adapter handles for
  Promise/union/record values. The separate executable binding backend now
  emits a tested host-ABI slice, but it deliberately rejects unsupported
  conversion shapes and does not claim to implement JavaScript/V8 semantics.
- Dictionary cleanup uses an explicit conversion-local transaction ledger; callers with owned fields must provide transaction scratch and mark a field when partial assignment acquires ownership.
- Diagnostics expose stable codes, token locations, deterministic JSON, and
  conservative recovery across malformed top-level definitions and
  interface/dictionary/namespace members. Source-map-aware multi-file output
  remains pending.
- Linux coverage-guided fuzzing is configured; Zig 0.17.1 reports fuzzing unsupported on the current Windows host.
- The new repository's license requires rights-holder selection; no source has been copied from AGPL-licensed koko-core.

## Next acceptance gates

1. Compare accepted/rejected WebIDL syntax against pinned WebIDL2.js fixtures.
2. Complete semantic distinguishability, residual extended-attribute rules, exposure handling and collection inheritance constraints. The checked-in semantic corpus currently covers 21 accepted and 55 rejected cases; this is evidence for implemented clusters, not a claim of full WebIDL conformance.
3. Implement dictionary/union/overload policies against a deterministic reference adapter.
4. Extend executable wrapper generation to dictionaries, sequences, unions and
   Promise with real conversion/materialization contracts; collection member
   descriptors now exist, but engine-backed iterator/object materialization is
   still pending.
5. Introduce V8 integration only after ABI and lifetime contracts are well defined.
7. Integrate koko-core incrementally with native and WPT regression tests.
