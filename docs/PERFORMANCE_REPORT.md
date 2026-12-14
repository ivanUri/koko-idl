# Performance report

No performance claim is made yet. The scanner is allocation-free and tokens
borrow source slices; AST/IR allocation is arena-friendly. A reproducible
benchmark suite with corpus size, hardware, OS, Zig version, median and
variability is still required before optimizing lookup tables, interning or
SIMD paths.

The current design avoids per-token allocation and preserves deterministic
ordering. This is an architectural property, not a measured throughput result.
