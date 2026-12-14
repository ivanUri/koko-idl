# Baseline verification

Date: 2026-12-15 (Asia/Bangkok)

## Repository state

| Repository | Branch | Commit | Working tree |
| --- | --- | --- | --- |
| `koko-idl` | `main` | `c2efff6d1d0fd11c6a7390c107b1461926bd0129` | clean |
| `koko-core` | `main` | `bff2665cbb564ef06357a79e6e9ab859b480ffa2` | clean |

Both repositories were fetched from `origin` and were already up to date. The
WebIDL P0 work in koko-core is present on `main`; the handoff's old branch name
is historical, not the current checkout state.

## Toolchain and host

- Zig: `0.17.1` (`.zigversion` and `zig version` agree)
- Host: Windows x86_64
- Workspace: `F:\koko-project`

## Commands

The following commands were executed in `koko-idl` from the commit above:

```text
zig version                                      PASS (0.17.1)
zig build                                        PASS
zig build test                                   PASS
zig test src/root.zig                             PASS (31/31)
zig build test -Doptimize=Debug                  PASS
zig build test -Doptimize=ReleaseSafe            PASS
zig build test -Doptimize=ReleaseFast            PASS
zig build test -Doptimize=ReleaseSmall           PASS
zig fmt --check build.zig build.zig.zon src      PASS
zig build -Dtarget=x86_64-linux-gnu              PASS (cross-build)
zig build -Dtarget=aarch64-linux-gnu              PASS (cross-build)
zig build -Dtarget=x86_64-macos                  PASS (cross-build)
zig build bench -Doptimize=ReleaseFast           PASS
```

The local ReleaseFast benchmark at baseline reported
`{"iterations":1000,"elapsed_ns":5058700,"ns_per_document":5058}`. This is a
compiler smoke benchmark, not a runtime binding or V8 benchmark.

## Baseline limitations

The existing suite includes a parser/semantic fuzz target and deterministic
malformed-input stress, but no WebIDL2.js differential run, WPT runtime run,
V8 adapter run, or koko-core integration build. Cross-target results are build
evidence only, not native execution on those operating systems.
