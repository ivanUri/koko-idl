"""Structural tests for the release ledger audit."""

import unittest
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from release_gate import EXPECTED_REQUIREMENTS, audit


class ReleaseGateTests(unittest.TestCase):
    def test_complete_denominator_and_pinned_inventory(self):
        result = audit()
        self.assertEqual(result["requirements"], EXPECTED_REQUIREMENTS)
        self.assertEqual(result["errors"], [])
        self.assertEqual(result["statuses"].get("FAIL", 0), 0)
        self.assertEqual(
            result["statuses"].get("PASS", 0)
            + result["statuses"].get("UNTESTED", 0)
            + result["statuses"].get("BLOCKED", 0),
            EXPECTED_REQUIREMENTS,
        )


if __name__ == "__main__":
    unittest.main()
