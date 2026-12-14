# Performance report

The scanner is allocation-free and tokens borrow source slices; AST/IR
allocation is arena-friendly. The benchmark runs seven samples of 1,000
parse+semantic iterations in ReleaseFast on the Windows x86_64 host and
reports the median. The current median is 2.038 microseconds/document. A
controlled ten-run comparison against the previous implementation measured
approximately 2.163 versus 2.152 microseconds/document (previous versus
current), which is within host noise and is not treated as a performance claim.
The benchmark does not measure generated binding execution, V8 transitions,
peak memory, allocation count or hardware counters.

The current design avoids per-token allocation and preserves deterministic
ordering. The benchmark is a stable smoke signal, not a release performance
gate; a fixed machine and allocation/peak-memory instrumentation are still
required for that gate.
