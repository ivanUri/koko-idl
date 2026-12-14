# Reference implementations and extraction notes

Date: 2026-12-15 (Asia/Bangkok)

The references below are research inputs, not runtime dependencies. The listed
revisions were obtained with `git ls-remote`; the large upstream repositories
were not copied into the production binary.

| Reference | Pinned revision | Relevant extraction |
| --- | --- | --- |
| Chromium/Blink | `dcd33465f9e2a053f02da3c9b283a9f8ee55cc0a` | IDL-to-binding separation, generated descriptors, conversion and exception boundaries |
| Gecko | `5836a062726f715fda621338a17b51aff30d0a8c` | WebIDL binding metadata, overload dispatch, callback and promise integration |
| Servo | `6aefcb22670b97a2550b3063fc147a7aea26b6fb` | Rust-side generated binding ownership and DOM trait boundaries |
| WebKit | `98df79b5b879e6b80e5fed0ea4ae322769925758` | generated bindings, wrapper lifetime and exception mapping |
| WebIDL2.js | `f4ceaded4739406321c219bfe889475071b4e34e` | parser AST as a grammar/differential oracle |
| WebRef | `97564a194e0b7e5a0bb32ba41e3e774f2ce4f3e6` | IDL corpus and source metadata |
| WPT | `924ba05a0e31b0630b1747f62fc76ca660a88392` | idlharness and behavioral conformance fixtures |
| UniFFI | `90ea26e8826094e7178623dd3836e9d2a6f68af9` | schema-driven generated bindings and foreign-call boundary discipline |
| Diplomat | `c8d75a9881edce9f91b25b0ee149ff9011dcd487` | explicit ownership/error/FFI metadata rather than implicit conversion |
| wit-bindgen | `09eea167c1bee03270034bd28eb95318c9871d81` | canonical interface model and generated adapter contracts |
| wasm-bindgen | `eefe4b9952ee709afa8d14076c31204ddff67ed0` | JS boundary glue, handle lifetime and generated invocation conventions |

## Koko-specific conclusions

- Keep `koko-idl` engine-neutral. V8 handles, realms, persistent roots, and
  scheduler/thread affinity belong in `koko-core`/`koko-v8` adapters.
- Treat WebIDL2.js/WebRef/WPT as parser and conformance inputs, not as a reason
  to embed Node.js in the runtime.
- Preserve observable ordering: dictionary member `Get`, iterator steps and
  iterator close are adapter calls whose order must not be optimized away.
- Make ownership and exception edges explicit in generated metadata. A Zig
  declaration that merely compiles is not an executable binding.

This is an extraction record. Full source-level audits and license review for
each upstream repository remain release work, not completed by these pins.

