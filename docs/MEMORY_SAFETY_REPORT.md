# Memory-safety report

The compiler accepts caller-owned allocators and uses arena allocation for
parse units. Token scanning bounds-checks lookahead, rejects truncated comments
and strings, and applies a 64 MiB CLI input limit. Parser definition count is
bounded at 100,000.

Unit tests exercise malformed input, duplicate symbols and numeric/string edge
cases. Allocation-failure injection, fuzzing, deep-recursion limits, and full
error-path leak testing remain outstanding. The report is therefore
`PARTIALLY_IMPLEMENTED`, not a memory-safety certification.
