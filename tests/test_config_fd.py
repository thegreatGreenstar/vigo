"""A secret on an inherited descriptor, which is how the native launcher feeds
the daemon without ever leaving the value on a path."""

from __future__ import annotations

import os
import tempfile
import unittest

from vigo import config as configuration
from tests.support import TempDir, base_settings, write_settings


class SecretFdTest(unittest.TestCase):
    def test_a_token_on_a_descriptor_is_read_and_closed(self):
        handle, path = tempfile.mkstemp(prefix="vigo-fd-")
        self.addCleanup(lambda: os.path.exists(path) and os.unlink(path))
        os.write(handle, b"from-a-descriptor\n")
        os.lseek(handle, 0, 0)
        raw = base_settings()
        raw.pop("token", None)
        raw["tokenFd"] = handle
        with TempDir() as directory:
            settings = configuration.load(write_settings(directory, raw))
        self.assertEqual(settings.token, "from-a-descriptor")
        with self.assertRaises(OSError):
            os.fstat(handle)

    def test_a_descriptor_below_three_is_refused(self):
        raw = base_settings()
        raw.pop("token", None)
        raw["tokenFd"] = 2
        with TempDir() as directory:
            path = write_settings(directory, raw)
            with self.assertRaises(configuration.ConfigError) as caught:
                configuration.load(path)
        self.assertIn("0 to 2", str(caught.exception))

    def test_a_descriptor_and_a_command_cannot_both_name_the_token(self):
        raw = base_settings()
        raw["tokenFd"] = 3
        with TempDir() as directory:
            path = write_settings(directory, raw)
            with self.assertRaises(configuration.ConfigError) as caught:
                configuration.load(path)
        self.assertIn("token", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
