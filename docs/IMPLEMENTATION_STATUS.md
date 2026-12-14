# Implementation status — 2026-12-14

## Scope and interpretation

This is an **early, deliberately limited WebIDL compiler**. Passing tests for this subset does not imply WHATWG Web IDL conformance or production readiness.

Source and AST identifiers are borrowed from the input text. AST and IR nodes are allocated from caller-supplied allocators; use an arena and preserve the source bytes until all references are discarded.

## Verification

- GitHub Actions run [49281142322](https://github.com/ivanUri/koko-idl/actions/runs/49281142322) succeeded on pinned Zig 0.17.1: format normalization, native build, unit tests and initial CLI smoke.
- That run used temporary format normalization before testing; strict formatting and generated-code compilation must be verified separately.
- The newest changes may not be included in that run. Check CI for the current main branch head before claiming verification.
- No WPT, differential validation, fuzzing, or benchmark measurements have been executed.
- No V8 or koko-core runtime integration has been executed.

## Feature matrix

| Component | State | Evidence / limits |
| --- | --- | --- |
| Build + CLI | PARTIALLY_VERIFIED | native build and check smoke on Zig 0.17.1 |
| Lexer | PARTIALLY_VERIFIED | basic scanner tests, no full WebIDL token grammar |
| AST + parser | PARTIALLY_VERIFIED | interfaces, primitive attributes, operation signatures |
| Semantic analyzer | PARTIALLY_VERIFIED | duplicate names, duplicate argument names, nullable undefined |
| Typed Interface IR | IMPLEMENTED_UNVERIFIED | AST lowering for primitive types and basic interfaces |
| Zig contract generator | PARTIALLY_VERIFIED | tests for signatures; not executable V8 bindings |
| Code generation CLI | IMPLEMENTED_UNVERIFIED | generated-source compilation CI recently introduced |
| WebIDL conversions | NOT_STARTED | separate from parsing and IR |
| V8 adapter | NOT_STARTED | optional runtime backend |
| WebIDL conformance | NOT_STARTED | upstream fixtures and WPT not run |
| Differential / fuzz tests | NOT_STARTED | no reference-oracle corpus |
| Benchmarking | NOT_STARTED | no performance claims |
| Koko-core migration | NOT_STARTED | dependency direction unchanged |

## Known limitations

- Parser rejects extended attributes, inheritance, partial interfaces, mixins, dictionaries, callbacks, sequences, unions, optional/default/variadic arguments, typedefs, enums, namespace definitions, and other grammar.
- Lexer intentionally does not yet support WebIDL string escaping, Unicode identifiers, exponent literals, or the complete token grammar.
- Semantic analyzer is not a full symbol resolver, type checker, or overload validator.
- Initial Zig codegen emits **declaration-only function pointer types**, not working JS bindings, V8 conversions, or implementations.
- String types are rejected by the declaration backend until representation/ownership semantics can be defined safely.
- Parser diagnostic errors are currently enum values without detailed source-region reporting.
- The new repository's license requires rights-holder selection; no source has been copied from AGPL-licensed koko-core.

## Next acceptance gates

1. Make strict formatting, native build, test and generated-code compilation CI green on the latest main HEAD.
2. Extend typed IR and make codegen consume IR rather than AST directly.
3. Add structured source diagnostics and an accurate grammar/conformance matrix.
4. Compare accepted/rejected WebIDL syntax against pinned WebIDL2.js fixtures.
5. Implement semantically correct runtime-independent conversions with explicit ownership and tests.
6. Introduce V8 integration only after ABI and lifetime contracts are well defined.
7. Integrate koko-core incrementally with native and WPT regression tests.
