"""Backend detection and the address the controller calls."""

from __future__ import annotations

import unittest
from pathlib import Path

from vigo import control
from tests.support import TempDir, base_settings
from vigo import config as configuration


class ControlTest(unittest.TestCase):
    def test_no_plist_means_no_backend(self):
        with TempDir() as directory:
            (Path(directory) / "Library" / "LaunchAgents").mkdir(parents=True)
            self.assertEqual(control.backend(Path(directory)), "none")

    def test_the_native_bot_names_the_native_backend(self):
        with TempDir() as directory:
            agents = Path(directory) / "Library" / "LaunchAgents"
            agents.mkdir(parents=True)
            (agents / "dev.vigo.bot.plist").touch()
            self.assertEqual(control.backend(Path(directory)), "native")

    def test_a_wildcard_host_is_called_on_loopback(self):
        raw = base_settings()
        raw["peerPort"] = 4098
        raw["peerHost"] = "0.0.0.0"
        settings = configuration.parse(raw)
        self.assertEqual(control.peer_url(settings), "http://127.0.0.1:4098")

    def test_a_named_host_is_kept(self):
        raw = base_settings()
        raw["peerPort"] = 4098
        raw["peerHost"] = "100.64.0.5"
        settings = configuration.parse(raw)
        self.assertEqual(control.peer_url(settings), "http://100.64.0.5:4098")


if __name__ == "__main__":
    unittest.main()
