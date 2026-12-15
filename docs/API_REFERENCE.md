# API reference

The public package is exported from `src/root.zig`:

- `lexer`, `ast`, `parser`: source-backed tokens and AST parsing;
- `semantic`: deterministic validation and WebIDL invariants;
- `ir`: canonical lowered types, definitions, stable IDs and JSON inspection;
- `codegen`: deterministic native Zig contract generation;
- `compiler`: multi-file compilation, stable symbol ordering and deterministic
  inheritance/include/type-reference dependency metadata;
- `conversion`: integer and floating-point WebIDL conversion algorithms;
- `strings`: DOMString, USVString and ByteString UTF-16 helpers;
- `runtime`: engine-neutral adapter, value/lifetime and iterator contracts;
- `composite`: iterator-backed sequence conversion, optional element
  destruction, dictionary order/default/required conversion, explicit
  conversion-local dictionary transactions and single-branch union conversion
  with explicit resource limits;
- `diagnostic`: stable codes, source locations and JSON reports.

AST and IR names borrow source storage. Callers should use an arena for one
compilation and retain source bytes until the AST/IR is released. Generated
contracts are declarations and adapter handles, not a V8 implementation.
