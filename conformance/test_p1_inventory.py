"""Independent tests for the normalized P1 capability inventory."""

from __future__ import annotations

import json
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent
P1 = ROOT / "p1"
sys.path.insert(0, str(P1))
import audit_p1_inventory  # noqa: E402


ID_RE = re.compile(r"^P1-[A-Z0-9-]+-[0-9]{3}$")


class P1InventoryTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.inventory = json.loads((P1 / "inventory.json").read_text(encoding="utf-8"))
        cls.sources = json.loads((P1 / "sources.json").read_text(encoding="utf-8"))
        cls.mapping = json.loads((P1 / "implementation-map.json").read_text(encoding="utf-8"))
        cls.progress = json.loads((P1 / "progress.json").read_text(encoding="utf-8"))
        cls.packages = json.loads((P1 / "work-packages.json").read_text(encoding="utf-8"))["packages"]

    def test_capability_ids_and_groups_are_normalized(self):
        rows = self.inventory["entries"]
        ids = [row["id"] for row in rows]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertTrue(all(ID_RE.fullmatch(ident) for ident in ids))
        self.assertEqual(len(rows), 48)
        self.assertEqual({row["group"] for row in rows}, set(self.inventory["groups"]))
        self.assertTrue(all(len([row for row in rows if row["group"] == group]) == 4 for group in self.inventory["groups"]))

    def test_sources_and_local_anchors_are_recorded(self):
        expected = {"whatwg", "gecko", "chromium", "webref", "wpt", "webidl2", "v8", "koko-core"}
        self.assertEqual(set(self.sources), expected)
        self.assertTrue(all(re.fullmatch(r"[0-9a-f]{40}", row["commit"]) for row in self.sources.values()))
        self.assertEqual(self.sources["whatwg"]["commit"], "99ebca57cfef5f0e751c4171e46bff011b52278d")
        self.assertEqual(self.sources["wpt"]["commit"], "8443715216f9912d4269ee388b216f279a308a1f")
        self.assertEqual(self.sources["v8"]["commit"], "83c15b5eaa4150e2ea9151923c0cb917be0e5d2a")
        for row in self.inventory["entries"]:
            self.assertTrue(row["source"])
            self.assertTrue(all(item["source_id"] in expected and item["path"] and item["anchor"] for item in row["source"]))

    def test_p0_files_are_not_replaced_by_p1(self):
        self.assertTrue((ROOT / "inventory.json").exists())
        p0 = json.loads((ROOT / "inventory.json").read_text(encoding="utf-8"))
        self.assertEqual(len(p0["entries"]), 719)
        self.assertEqual(len(json.loads((ROOT / "progress.json").read_text(encoding="utf-8"))["requirements"]), 724)

    def test_mapping_progress_and_dependency_integrity(self):
        ids = {row["id"] for row in self.inventory["entries"]}
        self.assertEqual(set(self.mapping["requirements"]), ids)
        self.assertEqual(set(self.progress["requirements"]), ids)
        packages = {row["id"] for row in self.packages}
        for row in self.packages:
            self.assertTrue(set(row["depends_on"]) <= packages)
        for row in self.inventory["entries"]:
            self.assertTrue(set(row["dependencies"]) <= ids)

    def test_audit_is_clean_and_does_not_promote_unverified_rows(self):
        result = audit_p1_inventory.audit()
        self.assertTrue(result["valid"], result)
        for row in self.inventory["entries"]:
            if row["status"] == "VERIFIED":
                self.assertEqual(row["verification"], "PASS")
                self.assertTrue(row["test_evidence"])
            if row["status"] == "BLOCKED":
                self.assertTrue(row["blocker"])


if __name__ == "__main__":
    unittest.main()
