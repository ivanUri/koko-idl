# Memory-safety report

The compiler accepts caller-owned allocators and uses arena allocation for
parse units. Token scanning bounds-checks lookahead, rejects truncated comments
and strings, and applies a 64 MiB CLI input limit. Parser definition count is
bounded at 100,000.

Unit tests exercise malformed input, duplicate symbols, multi-error recovery,
numeric/string edge cases, iterator allocation, IteratorClose, converted
element destruction and conversion-local dictionary transaction cleanup
contracts.
Parser allocation-failure testing and deterministic malformed-input stress pass
locally; coverage-guided fuzz is configured in Linux CI. Full engine-handle,
detached-buffer, callback-lifetime and V8 teardown testing remain external
integration gates. The report is therefore `PARTIALLY_VERIFIED`, not a
memory-safety certification.
