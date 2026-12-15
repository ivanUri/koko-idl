# Semantic reference corpus

`semantic-reference-cases.json` contains shared semantic-rule cases derived
from the pinned WHATWG Web IDL source and the Gecko/bootstrap inventory. It
does not copy Gecko source and does not claim full WebIDL conformance.

Run it with the pinned Zig toolchain:

```text
python conformance/test_semantic_reference.py
```

The corpus covers inheritance, collections, dictionary cycles/defaults,
duplicate names/enum values, includes targets, overloads, unions and record
keys. Remaining prose algorithms and full distinguishability remain tracked
in `progress.json`.
