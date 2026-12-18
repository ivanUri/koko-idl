# Remaining work

- Extend structured diagnostics with nested/member-level recovery and richer
  source-map-aware multi-file output (top-level definition recovery is now
  implemented).
- Pin a WebIDL2.js/WebRef grammar corpus and close the remaining grammar edge cases (especially nested extended-attribute values and the full constant/default-value productions); the current parser now covers the main current definition/member/type forms.
- Implement the complete WebIDL distinguishability/overload-resolution rules; the current pass rejects common optional-arity ambiguities but is not the full algorithm.
- Add import/dependency diagnostics and source-map-aware multi-file CLI output; the compiler now exposes deterministic dependency metadata for planning.
- Extend the current collection wrapper slice with engine-backed object
  materialization, iterator/forEach callback semantics and concrete lifetime
  contracts. Maplike/setlike/iterable operation descriptors and native host
  callback execution are now covered standalone.
- Add complete UTF-8/WTF-8 string boundaries, engine-backed record/buffer/
  promise conversion and callback lifetime integration; dictionary
  order/default/required semantics and sequence IteratorClose/element-
  destruction contracts now exist in the engine-neutral layer.
- Pin WebIDL2.js/WebRef fixtures and run differential and WPT conformance suites.
- Add parser/semantic/codegen/composite fuzz targets and expand allocation-failure tests to all conversion paths; iterator and dictionary ownership failure paths now have focused coverage.
- Expand compiler benchmarks with peak memory/allocation counts and variability reporting.
- Integrate one koko-core interface on a dedicated branch after V8 and licensing gates pass.
# Primitive binding remaining work — 2026-12-18

Batches A–D are complete for the standalone, runtime-neutral compiler/ABI
scope. Remaining work is intentionally outside this standalone implementation:

- Batch E is `VERIFIED` for the standalone scope: Debug/ReleaseSafe/
  ReleaseFast/ReleaseSmall, formatting/build, deterministic reference workflow
  and generated binding smoke evidence are recorded. The existing conformance
  denominator is unchanged.
- Batch F: integrate a real JavaScript engine and koko-core, including V8
  coercion/brand behavior, TextEncoder consumers, BufferSource and complete
  typed-array semantics, WPT/WebIDL differential tests, and production
  lifetime/exception verification.
- Union, dictionary, sequence, record, Promise and named binding descriptors
  now preserve explicit conversion categories and host-owned opaque values.
  Collection member descriptors are generated and exercised through host
  callbacks; engine coercion/brand checks and JavaScript object/iterator
  materialization remain outside the standalone ABI and must continue to fail
  explicitly rather than silently mapping to `object`.
