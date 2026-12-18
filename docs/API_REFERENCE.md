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

## Executable binding result semantics

`binding.TypeDescriptor` keeps `nullable` and JavaScript `undefined` separate.
The additive `allows_undefined` flag is used by generated `maplike.get`
descriptors: a missing key is returned as the host's `undefined` sentinel,
while a stored nullable value remains `null`. Hosts returning a missing result
must use `NativeValue{ .kind = .undefined, .value = .undefined }`; they must
not encode it as a nullable value. Existing descriptors default the flag to
`false`, so this is source-compatible for existing host initializers.

`runtime.Adapter.keyedCollectionSameValueZero` is an optional host capability
for validating setlike iterator entries. It is required when distinct opaque
handles can represent the same JavaScript value. Hosts that omit it retain the
legacy canonical-handle identity fallback; generated bindings never infer
JavaScript equality from pointer identity when the capability is available.
