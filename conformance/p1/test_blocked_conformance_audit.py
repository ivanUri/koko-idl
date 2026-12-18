#!/usr/bin/env python3
"""Targeted tests for the independent blocked-row validator."""

from __future__ import annotations

import unittest

try:
    from conformance.p1 import blocked_conformance_audit
except ModuleNotFoundError:  # Direct execution from conformance/p1.
    import blocked_conformance_audit


class BlockedConformanceAuditTests(unittest.TestCase):
    def test_current_blocked_rows_are_consistent_and_external_execution_is_blocked(self) -> None:
        result = blocked_conformance_audit.audit()
        self.assertEqual(result["status"], "BLOCKED", result)
        self.assertEqual(
            set(result["normalization"]["blocked_rows"]),
            {"P1-CORE--004", "P1-CONFO-003", "P1-CONFO-004"},
        )
        self.assertEqual(result["normalization"]["status"], "PASS")
        self.assertEqual(result["wpt_lock"]["status"], "BLOCKED")
        self.assertEqual(result["source_anchors"]["status"], "BLOCKED")
        self.assertFalse(result["engine_execution"]["performed"])
        self.assertEqual(result["errors"], [])

    def test_three_state_normalization_requires_evidence(self) -> None:
        normalize = blocked_conformance_audit.validate_normalized_result
        self.assertEqual(normalize({"status": "PASSED"})["status"], "PASS")
        self.assertEqual(normalize({"status": "FAILED", "error": "mismatch"})["status"], "FAIL")
        self.assertEqual(normalize({"status": "NOT_RUN", "reason": "no engine"})["status"], "BLOCKED")
        self.assertTrue(normalize({"status": "BLOCKED"})["errors"])
        self.assertTrue(normalize({"status": "PASS", "blocker": "no engine"})["errors"])
        self.assertTrue(normalize({"status": "EXPECTED_FAIL"})["errors"])

    def test_unknown_source_and_unsafe_path_cannot_be_pass(self) -> None:
        result = blocked_conformance_audit.audit_source_anchors(
            [{"id": "fixture", "source": [{"source_id": "wpt", "path": "../escape", "anchor": "x"}]}],
            blocked_conformance_audit.DEFAULT_CORE_ROOT,
            blocked_conformance_audit.DEFAULT_CORE_ROOT / "missing-wpt",
        )
        self.assertEqual(result["status"], "FAIL")
        self.assertTrue(result["errors"])
        self.assertFalse(result["blockers"])


if __name__ == "__main__":
    unittest.main()
