"""The paused flag, which is what `vigo pause` sets and the CPU cap reads."""

from __future__ import annotations

import unittest
from pathlib import Path

from vigo.state import State
from tests.support import TempDir


class PausedTest(unittest.TestCase):
    def test_a_new_state_is_not_paused(self):
        with TempDir() as directory:
            self.assertFalse(State(Path(directory) / "state.json").is_paused())

    def test_pause_survives_a_second_reader(self):
        with TempDir() as directory:
            path = Path(directory) / "state.json"
            State(path).set_paused(True)
            self.assertTrue(State(path).is_paused())
            State(path).set_paused(False)
            self.assertFalse(State(path).is_paused())


if __name__ == "__main__":
    unittest.main()
