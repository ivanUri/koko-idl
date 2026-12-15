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

## Resumable conformance workflow

- Start every session with `python3 conformance/workflow.py next` and `status`. Work on the first ready package; do not bypass dependencies.
- Expand the pinned structural inventory into reviewed normative requirements before declaring inventory DONE. Map each requirement ID to a package, source anchor, implementation symbols and independent test IDs in implementation-map.json.
- Implement shared algorithms in batches, not one ID at a time. Generate tests from independent reference data; never use the implementation as its own oracle.
- Run `python3 conformance/workflow.py test` and package-specific reference tests. Record actual command, tested commit and evidence in progress.json. Never mark PASS from symbol presence.
- Use `python3 conformance/workflow.py checkpoint --package ID --note "next action and remaining failures"` after each stable slice; commit checkpoint and code together. Resume from it next session. Mark DONE only with reviewed scope, checkpoint and passing evidence for every mapped requirement; run validate before committing.
- Parallel work only in separate worktrees with nonoverlapping ownership; integrate and rerun tests before marking DONE. Do not build koko-core for standalone work.
