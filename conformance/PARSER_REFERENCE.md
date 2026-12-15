# Parser reference corpus

`parser-reference-cases.json` records a small, reviewable syntax corpus
compared against WebIDL2.js commit `f4ceaded4739406321c219bfe889475071b4e34e`.
It is deliberately checked in as data; running the test does not download or
embed the JavaScript implementation.

With Zig 0.17.1 on `PATH`, run:

```text
python conformance/test_parser_reference.py
```

Accepted cases are sent through the parser-only CLI path; rejected cases are
sent through validation so both syntax errors and semantic guardrails are
covered. The corpus is a differential smoke test, not a claim that it covers
all 117 pinned WHATWG grammar productions. Those requirements remain
`UNTESTED` until they have dedicated evidence.
