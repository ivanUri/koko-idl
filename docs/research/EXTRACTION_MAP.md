# koko-core WebIDL extraction map

Source: https://github.com/ivanUri/koko-core, main inspected on 2026-12-14. See WEBIDL_CORE_HANDOFF.md for documented legacy status. This is a targeted source inventory, not an exhaustive audit of every caller.

| Original location | Purpose | Proposed disposition |
| --- | --- | --- |
| compatibility/webidl/parser.mjs | Legacy JS parser | Reference/test comparison only; replace with native compiler |
| compatibility/webidl/upstream-parser.mjs | WebIDL2 AST adapter | Oracle and semantic compatibility reference |
| compatibility/webidl/resolver.mjs | Definition resolution | Study behavior, implement native semantic analyzer |
| compatibility/webidl/type-system.mjs | Type metadata | Rework into native typed IR |
| compatibility/bindings/generate.mjs | Zig binding generator | Study output and compatibility constraints |
| src/core/js/WebIDLInteger.zig | Numeric conversions | Audit and adapt once license/ownership rules are clear |
| src/core/js/WebIDLFloat.zig | Float conversion | Same |
| src/core/js/WebIDLString.zig | String conversions | Same; separate V8-specific semantics |
| src/core/js/WebIDLDictionary.zig | Dictionary handling | Keep runtime side optional and explicit |
| src/core/js/WebIDLSequence.zig | Iteration | Preserve observable ECMAScript semantics |
| src/core/js/WebIDLUnion.zig | Union probes | Avoid double coercion |
| src/core/js/WebIDLOverload.zig | Dispatch | Full overload semantics not proven |
| src/core/js/WebIDLCallback.zig | Callback lifetime | Adapter-specific, review ownership |
| src/core/js/Caller.zig and Local.zig | Native bridging | Do not import wholesale; isolate V8 contracts |

## Dependency direction

The new compiler core must not import koko-core, V8, Node or DOM. Eventually koko-core should consume the new library. No source has been copied into this initial milestone.

## Licensing gate

koko-core declares AGPL-3.0-only by default. Rights, attribution, original copyright and third-party provenance must be confirmed before copying into a differently licensed repository.
