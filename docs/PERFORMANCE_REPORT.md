# Performance report

The scanner is allocation-free and tokens borrow source slices; AST/IR
allocation is arena-friendly. The latest reproducible smoke benchmark runs
1,000 parse+semantic iterations in ReleaseFast on the Windows x86_64 host at
approximately 2.14 microseconds per document. The earlier baseline sample was
5.06 microseconds/document; these are single local samples and are not treated
as a performance improvement claim. The benchmark does not measure generated
binding execution, V8 transitions, peak memory, allocation count or hardware
counters.

The current design avoids per-token allocation and preserves deterministic
ordering. No before/after optimization claim is made because no equivalent
pre-change sample exists.
