"""`vigo pause` reaches the daemon over the peer API, behind its password."""

from __future__ import annotations

import unittest

from vigo.peer import PeerClient, PeerServer


class PeerPauseTest(unittest.TestCase):
    def setUp(self):
        self.flag = {"paused": False}

        def set_paused(value: bool) -> bool:
            self.flag["paused"] = bool(value)
            return self.flag["paused"]

        self.server = PeerServer(
            "127.0.0.1", 0, "fresh-device", "pw",
            set_paused=set_paused, is_paused=lambda: self.flag["paused"],
        ).start()
        self.url = f"http://127.0.0.1:{self.server.server.server_address[1]}"

    def tearDown(self):
        self.server.stop()

    def test_pause_and_resume_change_the_flag(self):
        client = PeerClient(self.url, "pw")
        self.assertEqual(client.pause()["paused"], True)
        self.assertTrue(self.flag["paused"])
        self.assertTrue(client.info()["paused"])
        self.assertEqual(client.resume()["paused"], False)
        self.assertFalse(self.flag["paused"])

    def test_a_wrong_password_is_refused(self):
        with self.assertRaises(OSError):
            PeerClient(self.url, "wrong").pause()


if __name__ == "__main__":
    unittest.main()
