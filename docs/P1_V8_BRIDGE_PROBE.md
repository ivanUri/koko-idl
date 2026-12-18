# P1 V8 / real-engine bridge probe

`conformance/p1/probe_v8_bridge.py` is a read-only, reproducible feasibility
probe. It does not update `inventory.json`, `progress.json`,
`implementation-map.json`, or any generated ledger. It also never builds or
imports `koko-core`.

Run from the `koko-idl` root:

```powershell
py -3 conformance/p1/probe_v8_bridge.py
py -3 conformance/p1/probe_v8_bridge.py --run-abi-smoke
```

The second command runs the existing engine-neutral generated-wrapper smoke
test. A successful result proves only that generated Zig code can call an
explicit native `Host`; it is not V8 or browser WebIDL evidence.

## Capability classification

The probe reports these classes independently:

- `OBSERVED`: local process capability, such as Node's V8 version or Promise
  microtask ordering.
- `SOURCE_PRESENT` / `PINNED_SOURCE_ONLY`: source or revision metadata that is
  available locally, without claiming execution.
- `OBSERVED_PASS`: the standalone native-ABI smoke test passed.
- `BLOCKED`: a required bridge, browser host, WPT checkout, runnable V8
  artifact, or differential adapter is absent.
- `FAIL`: a protected ledger was already modified; the probe refuses to treat
  that worktree as a clean audit baseline.

Node.js is intentionally not treated as a browser WebIDL host. The probe
checks `WebIDL`, `HTMLElement`, and `document`; their absence keeps the
browser-host capability blocked even though Node exposes V8, Promise, and
async-iterator primitives.

The local `koko-core` V8 source lock is reported from
`koko-core/vendor/v8-wrapper/build.zig`. The probe does not link against the
V8 wrapper, run a core binary, or execute a koko-core test. The current
`koko-core` compatibility manifests are also checked for a materialized
Chromium/WPT lock and runner configuration; a smoke manifest by itself is not
execution evidence.

## Required next artifact for unblocking

An external adapter must provide, with its own pinned engine/build manifest:

1. V8 `FunctionCallbackInfo` to `koko-idl` `binding.Host` mapping;
2. receiver brand/prototype and realm mapping;
3. V8 exception identity and conversion behavior;
4. persistent-handle/GC/realm-teardown ownership tests;
5. Promise settlement and async-iterator close ordering tests; and
6. independent WPT/idlharness or differential results.

Until those results exist, this probe must remain `BLOCKED` and no P1 row may
be promoted based on Node detection or the native ABI smoke alone.
