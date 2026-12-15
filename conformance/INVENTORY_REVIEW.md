# Conformance inventory review

The conformance denominator is the complete pinned structural extraction, not
the smaller bootstrap list. The WHATWG source is pinned to
`99ebca57cfef5f0e751c4171e46bff011b52278d`; the Gecko source remains pinned to
`e2c6354c87ff8366ceaea959a7726221ca630341`.

The structural extraction currently contains 561 WHATWG entries:

- 133 section anchors, reviewed as scope anchors rather than standalone tests;
- 36 IDL type sections, 42 JavaScript type-mapping sections, and 25 extended
  attributes, reviewed as semantic/conversion requirement groups;
- 117 grammar productions and 7 lexical productions, reviewed as parser/lexer
  requirements;
- 201 algorithm blocks, retained individually and classified for a later
  normative review because the extractor intentionally includes examples and
  unnamed blocks.

The 158 Gecko/bootstrap entries are preserved in `inventory.json`; they are not
silently replaced by the WHATWG denominator. Every structural and bootstrap
entry has a package, source anchor, implementation boundary, and independent
test target in `implementation-map.json`. Behavior remains `UNTESTED` until an
independent test produces evidence; this review does not claim WebIDL
conformance.

Run the independent review checks with:

```powershell
py -m unittest conformance/test_inventory.py -v
py conformance/report.py
```
