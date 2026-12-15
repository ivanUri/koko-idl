# Feature parity matrix

Status is evidence-based: `VERIFIED` requires an executed test in this
repository; `MAPPED` means the capability and ownership boundary are recorded;
`BLOCKED` identifies an external dependency; `PARTIAL` means the standalone
portion exists but does not cover the complete specification behavior.

| Area | koko-idl evidence | koko-core reference | Status | Next gate |
| --- | --- | --- | --- | --- |
| Lexer and source spans | `src/lexer.zig`, lexer tests | upstream parser adapter | PARTIAL | Unicode identifier and complete span audit |
| Interfaces/inheritance | `src/parser.zig`, `src/semantic.zig`, `src/codegen.zig` | WebIDL fixtures | VERIFIED for implemented slice | full grammar and complete inheritance rules |
| Dictionaries | parser/AST/semantic/IR | `WebIDLDictionary.zig` | PARTIAL | engine-neutral exception/value adapter and full member kinds |
| Enums/typedefs | parser/semantic/IR/codegen | WebRef IDL corpus | VERIFIED for implemented slice | typedef expansion in canonical IR |
| Callbacks/callback interfaces | parser AST, semantic callback checks | `WebIDLCallback.zig` | PARTIAL | callback lifetime contract and generated wrapper |
| Namespaces | parser/AST/semantic/codegen | generated namespace bindings | PARTIAL | executable backend and complete namespace rules |
| Constructors/attributes/constants | AST/IR/declaration generator | `Caller.zig`, bridge | PARTIAL | generated receiver/return conversion |
| Special operations | AST parser | indexed/named bridge callbacks | PARTIAL | semantic restrictions and IR metadata |
| Iterable/maplike/setlike | AST/parser/semantic/IR | `WebIDLSequence.zig` and DOM bindings | PARTIAL | iterator adapter and generated collection operations |
| Sequence/record/FrozenArray/Promise | generic parser and type checks | sequence/promise paths | PARTIAL | canonical conversion policies |
| Union normalization/distinguishability | basic duplicate checks | `WebIDLUnion.zig` | PARTIAL | complete distinguishability algorithm |
| Overload resolution | duplicate-signature check | `WebIDLOverload.zig` | PARTIAL | effective overload set and dispatch plan |
| Numeric conversion | `src/conversion.zig` | `WebIDLInteger.zig`, `WebIDLFloat.zig` | VERIFIED pure algorithm slice | randomized/reference differential vectors |
| String conversion | `src/strings.zig` | `WebIDLString.zig` | VERIFIED UTF-16 helper slice | engine ToString and UTF-8 boundary adapter |
| Runtime adapter | `src/runtime.zig`, `src/composite.zig` | `Local.zig`/V8 | PARTIAL | reference adapter with property/iterator/exception behavior |
| Canonical IR | `src/ir.zig` | inventory schema and generator | PARTIAL | preserve all definition/member/policy metadata |
| Zig generation | `src/codegen.zig` | generated/manual bindings | PARTIAL | executable binding backend and invocation tests |
| Diagnostics/recovery | `src/diagnostic.zig`, parser recovery | CLI audit output | VERIFIED for top-level recovery | related spans and member-level recovery |
| Multi-file compiler | `src/compiler.zig` | WebRef inventory tooling | PARTIAL | imports/dependencies and source-map diagnostics |
| V8 adapter | none by design | `src/core/js`, `koko-v8` | BLOCKED | separate optional integration lane |
| koko-core migration | no integration branch yet | `WEBIDL_CORE_HANDOFF.md` | BLOCKED | representative generated binding migration |
| WebIDL2.js differential | metadata/pins documented | compatibility scripts | BLOCKED | run pinned Node oracle |
| WPT runtime | pinned metadata only | compatibility/wpt | BLOCKED | native V8 test harness |
