# WebIDL conformance inventory

Run `python3 conformance/report.py` from the repository. No Koko Core build is required.

The initial inventory is a discovery baseline, not a complete conformance denominator. Gecko file entries must be expanded into individual assertions, classified as standard or Gecko-specific, and mapped to WHATWG requirements. Expand all grammar productions, semantic constraints, binding algorithms and runtime contracts before declaring the inventory complete. Preserve pinned source identities and record changes to scope.

Implementation CANDIDATE means a matching public symbol was found, not that behavior is correct. UNAUDITED means no implementation determination has been made. Verification UNTESTED is never a pass. Record actual test commands, commit, expected/actual result and evidence before marking PASS. Pure conversion helpers do not prove JS coercion.

Work one group at a time. Do not delete failures or exclude untested requirements to improve metrics. Keep Gecko extensions separate. Do not compute overall WebIDL completion from this bootstrap inventory.

Next: expand Gecko assertions and grammar, then audit lexer against the pinned specification; run standalone Zig tests and record evidence. No native test execution was performed when creating this baseline.

## Work queue

Run `python3 conformance/workflow.py status`, then `python3 conformance/workflow.py next`. The queue uses work-packages.json, implementation-map.json and progress.json. The inventory package is intentionally first and blocks implementation packages until its scope is reviewed. A mapping row has package, source, implementation and tests fields. A progress requirement row has status, command, commit and evidence. Package DONE requires scope_review, checkpoint and all mapped requirements PASS. These are evidence-presence checks, not independent proof of correctness. The test command runs standalone Zig format/build/unit tests; reference runners still need implementation. Checkpoints are atomic local writes, not automatic Git commits. Do not concurrently edit progress.json in one worktree.
