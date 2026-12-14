# Engineering instructions

- This is a new, independent Zig compiler project; do not import koko-core or V8 into the compiler core.
- Zig target: 0.17.1. Consult actual compiler diagnostics rather than assuming older Zig APIs.
- Start with end-to-end vertical slices; add conformance coverage before expanding grammar.
- Any unsupported WebIDL construct must produce a diagnostic or explicit error, never a silent successful parse.
- Preserve source spans and semantic distinctions; do not claim complete WebIDL compliance from subset tests.
- Respect the AGPL-3.0-only licensing of koko-core; do not copy or relicense code without rights verification.
- Run zig fmt, zig build, zig build test and the example CLI in a Zig-enabled environment before claiming verification.
- Benchmark compiler and generated binding runtime separately.
- Keep docs/IMPLEMENTATION_STATUS.md truthful and update it when implementing code.
