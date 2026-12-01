"""How an update restarts the daemon, including the native "just exit" mode."""

from __future__ import annotations

import os
import unittest
from pathlib import Path
from unittest import mock

from vigo.peer import EXIT_SELF, _supervisor


class RestartPlanTest(unittest.TestCase):
    def test_exit_mode_ends_the_process(self):
        with mock.patch.dict(os.environ, {"VIGO_SUPERVISOR": "exit"}):
            self.assertEqual(_supervisor(Path("/tmp")), EXIT_SELF)

    def test_a_container_ends_its_own_process(self):
        with mock.patch.dict(os.environ, {"VIGO_SUPERVISOR": ""}):
            self.assertEqual(_supervisor(Path("/tmp"), container=True), EXIT_SELF)


if __name__ == "__main__":
    unittest.main()
