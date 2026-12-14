# Benchmark results

Environment: Windows x86_64, Zig 0.17.1, ReleaseFast, local host on
2026-12-15. Dataset: the built-in `tools/benchmark.zig` WebIDL sample. The
benchmark performs 1,000 parse + semantic-analysis iterations.

```json
{"iterations":1000,"elapsed_ns":18639600,"ns_per_document":18639}
```

This is a reproducible compiler smoke result. The earlier baseline sample was
`{"iterations":1000,"elapsed_ns":5058700,"ns_per_document":5058}`; no
before/after performance claim is made from these single samples. No V8 version, runtime binding
workload, peak-memory sample, allocation count, hardware-counter sample or
variability study is available, so none is claimed.
