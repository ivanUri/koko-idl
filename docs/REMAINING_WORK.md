# Remaining work

- Extend structured diagnostics with nested/member-level recovery and richer
  source-map-aware multi-file output (top-level definition recovery is now
  implemented).
- Implement full current WebIDL grammar and the complete distinguishability/overload rules; the current pass rejects common optional-arity ambiguities but is not the full algorithm.
- Add import/dependency diagnostics and source-map-aware multi-file CLI output.
- Generate executable wrapper bodies, not only runtime-neutral contracts.
- Add complete UTF-8/WTF-8 string boundaries, remaining dictionary/sequence/union conversion policies and callback lifetime contracts; the engine-neutral dictionary order/default/required contract and sequence close contract now exist.
- Pin WebIDL2.js/WebRef fixtures and run differential and WPT conformance suites.
- Add parser/semantic/codegen/composite fuzz targets and expand allocation-failure tests to all conversion paths.
- Expand compiler benchmarks with peak memory/allocation counts and variability reporting.
- Integrate one koko-core interface on a dedicated branch after V8 and licensing gates pass.
