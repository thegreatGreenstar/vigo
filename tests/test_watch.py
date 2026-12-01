"""The game signal's parser.  It never pauses anything."""

from __future__ import annotations

import unittest

from vigo import watch

PM_SET = """Assertion status system-wide:
   BackgroundTask                 0
Listed by owning process:
   pid 123(JetBrains): [0x1] 00:00:10 PreventUserIdleSystemSleep named: "no"
   pid 456(Game): [0x2] 00:10:00 PreventUserIdleDisplaySleep named: "yes"
   pid 789(Safari): [0x3] 00:00:05 PreventUserIdleDisplaySleep named: "video"
   pid 999(Vigo): [0x4] 00:00:01 PreventUserIdleDisplaySleep named: "self"
"""


class WatchTest(unittest.TestCase):
    def test_only_display_assertions_are_owners(self):
        self.assertEqual(
            watch._owners(PM_SET),
            [(456, "Game"), (789, "Safari"), (999, "Vigo")],
        )

    def test_a_video_player_is_not_a_game(self):
        for name in ("Safari", "VLC", "Zoom", "QuickTime Player"):
            self.assertIn(name, watch.NOT_A_GAME)

    def test_a_missing_signal_is_clear(self):
        self.assertEqual(watch._owners("no assertions here"), [])


if __name__ == "__main__":
    unittest.main()
