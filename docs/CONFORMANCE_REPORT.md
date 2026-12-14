# Conformance report

Status: `PARTIALLY_VERIFIED` for the declared native slice.

The local corpus covers calculator declarations and a realistic sample with an
extended attribute, enum, dictionary inheritance shape, sequence, constructor,
named interface reference and Promise return. Parser/semantic tests exercise
generic types, unions, callbacks, namespaces and includes.

The current implementation additionally rejects ambiguous optional overloads,
typedef cycles, dictionary inheritance cycles and invalid record keys. The IR
retains all parsed definition kinds, dictionary default metadata and member
metadata, and generated overload names are deterministic. Dictionary defaults
now include the empty aggregate literals `[]` and `{}`; required members with a
default and invalid enum defaults are rejected during semantic analysis.

There is currently no pinned WebIDL2.js differential runner or WPT execution in
this repository. Therefore syntax acceptance/rejection parity, complete
overload distinguishability, exposure rules, and browser-observable conversion
semantics remain unverified. These are explicit external gates, not silently
treated as passing results.
