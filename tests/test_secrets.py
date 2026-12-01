"""The secret resolver must never print a value.

CodeQL found one clear-text print here.  This test keeps it out, and keeps the
write path honest: the value lands in a 0600 file and nowhere else.
"""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
import unittest
from pathlib import Path

from tests.support import TempDir, base_settings

SCRIPT = Path(__file__).resolve().parent.parent / "deploy" / "native" / "secrets.py"


class SecretResolverTest(unittest.TestCase):
    def settings(self, directory: str) -> Path:
        raw = base_settings()
        for key in ("token", "tokenFile", "password", "passwordFile"):
            raw.pop(key, None)
        raw["tokenCommand"] = "printf test-token"
        raw["passwordCommand"] = "printf test-password"
        path = Path(directory) / "vigo.json"
        path.write_text(json.dumps(raw))
        os.chmod(path, 0o600)
        return path

    def test_write_never_prints_the_value(self):
        with TempDir() as directory:
            config = self.settings(directory)
            out = Path(directory) / "password"
            done = subprocess.run(
                [sys.executable, str(SCRIPT), "--config", str(config),
                 "--write", "password", "--out", str(out)],
                capture_output=True, text=True,
            )
            self.assertEqual(done.returncode, 0, done.stderr)
            self.assertNotIn("test-password", done.stdout + done.stderr)
            self.assertEqual(out.read_text().strip(), "test-password")
            if os.name == "posix":
                self.assertEqual(stat.S_IMODE(out.stat().st_mode), 0o600)


if __name__ == "__main__":
    unittest.main()
