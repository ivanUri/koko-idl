"""Independent structural checks for the pinned conformance inventory."""

import json
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parent


class InventoryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inventory = json.loads((ROOT / "inventory.json").read_text(encoding="utf-8"))
        cls.spec = json.loads((ROOT / "spec-inventory.json").read_text(encoding="utf-8"))
        cls.mapping = json.loads(
            (ROOT / "implementation-map.json").read_text(encoding="utf-8")
        )
        cls.progress = json.loads((ROOT / "progress.json").read_text(encoding="utf-8"))

    def test_pinned_source_and_structural_counts(self):
        self.assertEqual(
            self.inventory["sources"]["whatwg"]["commit"],
            self.spec["source"]["commit"],
        )
        self.assertEqual(self.inventory["structural_counts"], self.spec["counts"])
        self.assertEqual(
            sum(self.spec["counts"].values()),
            len(self.inventory["structural_entries"]),
        )

    def test_all_structural_entries_have_unique_reviewed_ids(self):
        entries = self.inventory["structural_entries"]
        ids = [entry["id"] for entry in entries]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertTrue(all(entry["review"] for entry in entries))
        self.assertTrue(all(entry["package"] for entry in entries))

    def test_every_requirement_is_mapped_with_status_evidence(self):
        requirements = self.mapping["requirements"]
        for key in self.progress["requirements"]:
            self.assertIn(key, requirements)
        for key, row in requirements.items():
            self.assertIn("package", row)
            self.assertTrue(row["source"])
            self.assertTrue(row["implementation"])
            self.assertTrue(row["tests"])
            progress = self.progress["requirements"][key]
            self.assertIn(progress["status"], {"PASS", "FAIL", "BLOCKED", "UNTESTED"})
            if progress["status"] == "PASS":
                self.assertTrue(progress.get("command"))
                self.assertTrue(progress.get("commit"))
                self.assertTrue(progress.get("evidence"))
            if key.startswith("whatwg.grammar."):
                self.assertTrue(any("test_parser_reference.py" in test for test in row["tests"]))
                self.assertTrue(any("test_grammar_alternatives.py" in test for test in row["tests"]))


if __name__ == "__main__":
    unittest.main()
