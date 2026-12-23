# Remaining work

The following items are the remaining bounded work for the standalone scope:

- Finish pinned WebIDL effective-overload-set and distinguishability edge
  cases, including any missing independent semantic reference rows.
- Extend source-map-aware diagnostics and import/dependency diagnostics.
- Add the remaining WebIDL2.js/WebRef differential fixtures without changing
  the 724-row denominator.
- Expand allocation-failure coverage to any uncovered conversion paths and
  keep generated binding execution evidence independent.
- Keep engine-backed object materialization, JavaScript iterator jobs, Promise
  scheduling, V8 and koko-core as explicit host/integration gates.

The large typedef/inheritance traversal bottleneck, nullable typedef
propagation, compilation-local symbol/type indexing, centralized parser and
multi-file resource limits, enum wire-value metadata, and enum empty-string
sentinel collision are implemented and covered by the Zig regression suite.
They are not open items in this list.

Already completed in the standalone ABI: fixed-arity extra-argument handling,
explicit-`undefined` defaulting, omitted/undefined/null/default distinction,
optional-before-variadic conversion slots, maplike missing-key `undefined`,
declared collection value nullability, generated `forEach(thisArg)`, and the
async scheduler contract workflow.

Native coverage-guided fuzzing remains BLOCKED on Windows under Zig 0.17.1
because the toolchain reports unsupported COFF fuzzing. Linux CI uses an
isolated cache and full Git history for release-ledger validation.
