# Specification coverage

The table describes the implemented native slice, not complete WebIDL
conformance.

| Area | Coverage | Notes |
| --- | --- | --- |
| Tokens | Partial | identifiers, comments, strings, decimal/hex/exponent numbers, punctuation and ellipsis |
| Definitions | Partial | interface, partial/interface mixin, dictionary, partial dictionary, enum, typedef, callback, namespace, partial namespace and includes |
| Members | Partial | attributes, constants, operations, constructors, iterable/maplike/setlike metadata |
| Types | Partial | primitives, named types, nullable, sequence/FrozenArray/ObservableArray/Promise/record and unions |
| Arguments | Partial | optional, variadic and literal defaults; complete default-value grammar pending |
| Semantics | Partial | duplicate names, references, interface/dictionary cycles, typedef cycles, partial groups, record-key rules, overload ambiguity, union checks and generic arity |
| Diagnostics | Partial | stable errors, source locations and conservative top-level multi-diagnostic recovery |

Known deviations and unsupported productions are tracked in
`docs/REMAINING_WORK.md`. No complete conformance claim is made until a pinned
WebIDL2.js and WPT corpus is executed.
