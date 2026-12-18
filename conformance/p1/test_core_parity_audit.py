#!/usr/bin/env python3
"""Deterministic tests for the read-only core parity audit."""

from __future__ import annotations

import unittest
from pathlib import Path

try:
    from conformance.p1 import core_parity_audit
except ModuleNotFoundError:  # Direct execution from conformance/p1.
    import core_parity_audit


class CoreParityAuditTests(unittest.TestCase):
    def test_locked_sibling_core_reports_current_anchor_gaps(self) -> None:
        result = core_parity_audit.audit()
        self.assertFalse(result["valid"])
        self.assertEqual(result["matrix"]["rows"], 4)
        self.assertEqual(result["matrix"]["valid_rows"], 1)
        self.assertFalse(result["repository"]["core_dirty"])
        self.assertEqual(len(result["errors"]), 3)
        self.assertTrue(all("anchor not found" in error for error in result["errors"]))

    def test_relative_path_rejects_traversal(self) -> None:
        self.assertIsNone(core_parity_audit.relative_path("../koko-core/src/core/js/bridge.zig"))
        self.assertIsNone(core_parity_audit.relative_path(str(Path("C:/core/file"))))
        self.assertEqual(core_parity_audit.relative_path("src/core/js/bridge.zig"), Path("src/core/js/bridge.zig"))

    def test_anchor_matching_is_case_insensitive_and_line_based(self) -> None:
        path = core_parity_audit.ROOT / "conformance" / "p1" / "core-parity.json"
        matches = core_parity_audit.anchor_lines(path, "CORE_COMMIT")
        self.assertGreaterEqual(len(matches), 1)


if __name__ == "__main__":
    unittest.main()
