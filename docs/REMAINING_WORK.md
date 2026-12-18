# Remaining work

- Extend structured diagnostics with nested/member-level recovery and richer
  source-map-aware multi-file output (top-level definition recovery is now
  implemented).
- Pin a WebIDL2.js/WebRef grammar corpus and close the remaining grammar edge cases (especially nested extended-attribute values and the full constant/default-value productions); the current parser now covers the main current definition/member/type forms.
- Implement the complete WebIDL distinguishability/overload-resolution rules; the current pass rejects common optional-arity ambiguities but is not the full algorithm.
- Add import/dependency diagnostics and source-map-aware multi-file CLI output; the compiler now exposes deterministic dependency metadata for planning.
- Generate executable wrapper bodies, not only runtime-neutral contracts.
- Add complete UTF-8/WTF-8 string boundaries, record/buffer/promise conversion and callback lifetime contracts; dictionary order/default/required semantics and sequence IteratorClose/element-destruction contracts now exist in the engine-neutral layer.
- Pin WebIDL2.js/WebRef fixtures and run differential and WPT conformance suites.
- Add parser/semantic/codegen/composite fuzz targets and expand allocation-failure tests to all conversion paths; iterator and dictionary ownership failure paths now have focused coverage.
- Expand compiler benchmarks with peak memory/allocation counts and variability reporting.
- Integrate one koko-core interface on a dedicated branch after V8 and licensing gates pass.
# Primitive binding remaining work — 2026-12-18

Batch A is complete as a code slice but remains part of the overall primitive
binding effort. The remaining work is executable ABI descriptors and
forward/reverse conversion for all scalar targets, string/any/symbol/object
identity, nullable/optional/default/variadic argument states, scalar overload
selection, allocation/exception ownership tests, and standalone generated
binding execution. Real-engine and koko-core integration remain separate Batch
F gates.
