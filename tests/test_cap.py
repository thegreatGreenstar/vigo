"""The CPU ceiling's arithmetic.  It never stops a process in the suite."""

from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path

from vigo import cap


class CapTest(unittest.TestCase):
    def test_ps_time_forms(self):
        self.assertAlmostEqual(cap._seconds("0:01.50"), 1.5)
        self.assertAlmostEqual(cap._seconds("106:47.13"), 106 * 60 + 47.13)
        self.assertAlmostEqual(cap._seconds("1:02:03.00"), 3723.0)
        self.assertAlmostEqual(cap._seconds("2-01:00:00"), 2 * 86400 + 3600.0)

    def test_a_tree_is_the_root_and_its_descendants(self):
        snapshot = {
            1: (0, 1.0),
            2: (1, 2.0),
            3: (2, 3.0),
            4: (0, 4.0),
            5: (4, 5.0),
        }
        self.assertEqual(cap._tree(1, snapshot), {1, 2, 3})
        self.assertEqual(cap._tree(4, snapshot), {4, 5})

    def test_a_budget_is_a_share_of_the_whole_machine(self):
        self.assertAlmostEqual(cap._budget(0.25, 65.0, 10), 1.625)
        self.assertAlmostEqual(cap._budget(1.0, 5.0, 10), 0.5)
        self.assertAlmostEqual(cap._budget(0.25, 100.0, 10), 2.5)

    def test_a_plain_flag_is_read_for_another_uid(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "paused"
            path.write_text("1\n")
            self.assertTrue(cap._flagged(path))
            path.write_text("0\n")
            self.assertFalse(cap._flagged(path))
            path.write_text("on\n")
            self.assertTrue(cap._flagged(path))
            self.assertFalse(cap._flagged(None))
            self.assertFalse(cap._flagged(Path(directory) / "missing"))

    def test_paused_is_read_from_the_daemons_state(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "state.json"
            path.write_text(json.dumps({"paused": True}))
            self.assertTrue(cap._paused(path))
            path.write_text(json.dumps({"paused": False}))
            self.assertFalse(cap._paused(path))
            path.write_text("not json")
            self.assertFalse(cap._paused(path))
            self.assertFalse(cap._paused(None))


if __name__ == "__main__":
    unittest.main()
