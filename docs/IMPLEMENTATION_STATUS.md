# Implementation status — 2026-12-21

`koko-idl` is a standalone, runtime-neutral WebIDL compiler and binding ABI.
It does not import V8 or `koko-core`.

## Verified standalone scope

- Zig 0.17.1; formatting, build, CLI smoke and root tests pass.
- Lexer, parser, semantic validation, IR, contract codegen and compiler CLI are
  implemented for the current repository grammar.
- The ABI preserves omitted arguments, explicit `undefined`, explicit `null`
  and values produced from IDL defaults as distinct states.
- Fixed-arity operation and constructor calls ignore extra JavaScript
  arguments. Variadic tails expand without dropping values, including an
  omitted optional slot before the variadic parameter.
- Overload selection happens before conversion; the selected binding is the
  only branch converted. Receiver/brand checks remain before conversion with
  side effects.
- Generated maplike/setlike descriptors preserve declared value nullability,
  expose missing maplike keys as independent `undefined`, and include the
  optional `thisArg` on `forEach`.
- Promise, async-iterator and collection APIs remain host-owned contracts.
  Settlement ordering, duplicate delivery, cancellation, cleanup and
  thread-affinity are tested without inventing an event loop or JavaScript
  engine.

## Evidence

The isolated root suite passes `422/422` tests on Zig 0.17.1. The async
scheduler contract is an official `zig build test-async-scheduler-contract`
target and is run in Debug, ReleaseSafe, ReleaseFast and ReleaseSmall modes.
Generated binding, allocation-failure, parser, semantic, conversion, runtime,
IR/codegen and stability gates are standalone-only evidence.

The conformance ledger remains unchanged at 724 requirements: 697 PASS,
27 UNTESTED, 0 FAIL. UNTESTED and engine-dependent rows are not promoted by
symbol presence or mock-only evidence.

## String storage

- Generated contracts store `DOMString` and `USVString` as UTF-16
  (`[]const u16`) by default.
- `koko-idl generate --utf8-strings` stores them as `[]const u8` for hosts with
  a UTF-8 boundary. The host must reject lone surrogates. The option does not
  affect `generate-bindings`.

## Generated names

- The enumeration value `""` becomes the field `__koko_idl_empty`, because a
  Zig identifier cannot be empty. Hosts map that tag back to the empty string.

## Input limits

- `<>` and union types may nest 128 levels; deeper input fails with
  `NestingTooDeep`.
- Semantic typedef and inheritance graph validation uses iterative traversal;
  the regression suite covers a 20000-link typedef chain and a 5000-link
  inheritance chain without stack overflow. Parser budgets are centralized for
  source bytes, tokens, definitions and type nesting. The caller should still
  apply an overall process memory/time policy to untrusted input.

## Recent compiler hardening

- Direct typedef validation no longer expands the same long chain at every use
  site. Cycle checks use an explicit graph stack and compilation-local
  allocator storage.
- Interface, dictionary and namespace collision checks use deterministic symbol
  maps rather than repeated full declaration-list scans.
- Empty-string enum values retain `__koko_idl_empty` when available and select a
  deterministic suffixed field when a real enum value occupies that name.
- Parser source, token and declaration limits report the structured
  `resource_limit` diagnostic code.
- Nullable state is accumulated across every hop of an iterative typedef
  resolution, with regression coverage for nullable aliases in sequences,
  unions, dictionaries and `undefined` checks.
- Semantic analysis builds a caller-owned, compilation-local symbol index and
  caches direct typedef-chain resolution; no global symbol or type cache is
  used.
- Remaining inheritance and typedef helper walks use explicit iteration with
  bounded guards rather than machine-stack recursion.
- Generated output includes a two-way enum wire-value metadata table, retaining
  the original IDL string values alongside valid Zig enum field names.
- Multi-file compilation enforces total source, definition and dependency
  budgets, and code generation enforces a maximum output budget.

## Explicit boundaries

- JavaScript engine behavior, V8, WPT/WebIDL2.js differential execution and
  koko-core parity remain blocked or host-owned.
- Native fuzzing is configured for Linux CI. Zig 0.17.1 reports fuzzing as
  unsupported on the current Windows/COFF host; deterministic malformed,
  mutation and allocation-failure tests still run locally.
- Remaining semantic work is limited to the pinned effective-overload-set and
  distinguishability edge cases, plus prose/algorithm requirements that need
  an engine or external differential oracle.

See [ARCHITECTURE.md](ARCHITECTURE.md),
[CONFORMANCE_CHECKPOINT.md](CONFORMANCE_CHECKPOINT.md), and
[REMAINING_WORK.md](REMAINING_WORK.md).
