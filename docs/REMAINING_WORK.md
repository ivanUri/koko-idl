# Remaining work

- Add structured diagnostics with source spans, recovery and machine-readable output.
- Implement full current WebIDL grammar and the complete distinguishability/overload rules.
- Add multi-file compilation with deterministic global symbol IDs and import/dependency diagnostics.
- Serialize/inspect IR deterministically and generate executable wrapper bodies, not only contracts.
- Add complete UTF-8/WTF-8 string boundaries, dictionary/sequence/union conversion policies and callback lifetime contracts.
- Pin WebIDL2.js/WebRef fixtures and run differential and WPT conformance suites.
- Add parser/semantic/codegen fuzz targets and allocation-failure tests.
- Add compiler and generated-binding benchmarks with reproducible methodology.
- Integrate one koko-core interface on a dedicated branch after V8 and licensing gates pass.
