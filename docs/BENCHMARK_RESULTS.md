# Benchmark results

Environment: Windows x86_64, Zig 0.17.1, ReleaseFast, local host on
2026-12-15. Dataset: the built-in `tools/benchmark.zig` WebIDL sample. The
benchmark performs 1,000 parse + semantic-analysis iterations.

```json
{"iterations":1000,"samples":7,"median_elapsed_ns":2038100,"median_ns_per_document":2038,"min_elapsed_ns":1990400,"max_elapsed_ns":2237000}
```

The benchmark now reports a seven-sample median instead of a single timing.
For a controlled comparison, ten warm-cache invocations on the previous
implementation had a median of approximately 2,163 ns/document; ten
invocations on the current implementation had a median of approximately 2,152
ns/document. The observed difference is within host noise, so no performance
improvement or regression is claimed. The former 18,639 ns/document entry was
a cold/outlier sample and has been removed from the headline result.

No V8 version, runtime binding workload, peak-memory sample, allocation count
or hardware-counter sample is available, so none is claimed.
