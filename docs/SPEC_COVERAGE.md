# Specification coverage

The table describes the implemented native slice, not complete WebIDL
conformance.

| Area | Coverage | Notes |
| --- | --- | --- |
| Tokens | Partial | identifiers, comments, strings, decimal/hex/exponent numbers, punctuation and ellipsis |
| Definitions | Partial | interface, partial/interface mixin, dictionary, enum, typedef, callback, namespace and includes |
| Members | Partial | attributes, constants, operations, constructors, iterable/maplike/setlike metadata |
| Types | Partial | primitives, named types, nullable, sequence/FrozenArray/ObservableArray/Promise/record and unions |
| Arguments | Partial | optional, variadic and literal defaults; complete default-value grammar pending |
| Semantics | Partial | duplicate names, references, inheritance cycles, argument ordering, union checks and generic arity validation; full distinguishability remains pending |
| Diagnostics | Partial | explicit stable errors; structured recovery and multi-diagnostic reporting pending |

Known deviations and unsupported productions are tracked in
`docs/REMAINING_WORK.md`. No complete conformance claim is made until a pinned
WebIDL2.js and WPT corpus is executed.
