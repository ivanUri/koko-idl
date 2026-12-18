# Specification coverage

The table describes the implemented native slice, not complete WebIDL
conformance.

| Area | Coverage | Notes |
| --- | --- | --- |
| Tokens | Broad | identifiers, comments, strings, decimal/hex/exponent numbers, leading-dot decimals, punctuation and ellipsis |
| Definitions | Broad | interface, partial/interface mixin, callback interface, dictionary, partial dictionary, enum, typedef, callback, namespace, partial namespace and includes |
| Members | Broad | extended-attribute-bearing attributes, constants, operations, stringifiers, constructors, iterable/async_iterable/maplike/setlike declarations and readonly collection forms |
| Types | Broad | primitives, named types, nullable, type/argument extended attributes, sequence/FrozenArray/ObservableArray/Promise/record and unions |
| Arguments | Broad | extended attributes, optional, variadic, empty aggregates, string/boolean/numeric/null/Infinity/NaN/undefined defaults |
| Semantics | Partial | duplicate names, references, interface/dictionary cycles, typedef cycles, partial groups, namespace/mixin/callback restrictions, collection conflicts, record-key rules, overload ambiguity, union checks and generic arity; the complete overload distinguishability algorithm remains pending |
| Diagnostics | Partial | stable errors, source locations and conservative multi-diagnostic recovery across definitions and interface/dictionary/namespace members |

Known deviations and unsupported productions are tracked in
`docs/REMAINING_WORK.md`. No complete conformance claim is made until a pinned
WebIDL2.js and WPT corpus is executed.
