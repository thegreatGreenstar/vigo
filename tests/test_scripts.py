"""The native scripts parse, and none of the deprecated path is back.

This runs in CI on every platform where `sh` exists, which is the free stage.
The permission matrix itself needs the installed service users, so it lives in
`deploy/native/selftest.sh`, which the installer runs with sudo.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
SCRIPTS = HERE / "deploy" / "native"
NAMES = ("run.sh", "install.sh", "setup-users.sh", "selftest.sh", "upgrade.sh",
         "share-data.sh", "unpf.sh")
SH = shutil.which("sh")


@unittest.skipUnless(SH, "needs a POSIX shell")
class ScriptsTest(unittest.TestCase):
    def test_each_script_parses(self):
        for name in NAMES:
            path = SCRIPTS / name
            self.assertTrue(path.exists(), name)
            done = subprocess.run([SH, "-n", str(path)], capture_output=True, text=True)
            self.assertEqual(done.returncode, 0, f"{name}: {done.stderr}")

    @unittest.skipIf(os.name == "nt", "the executable bit is POSIX")
    def test_each_script_is_executable(self):
        for name in NAMES:
            self.assertTrue(os.access(SCRIPTS / name, os.X_OK), name)

    def test_the_deprecated_sandbox_is_gone(self):
        text = "\n".join((SCRIPTS / name).read_text() for name in NAMES)
        for word in ("sandbox-exec", "temporary-exception", "app-sandbox"):
            self.assertNotIn(word, text)

    def test_the_installer_adds_no_pf_ruleset(self):
        for name in ("install.sh", "run.sh"):
            text = (SCRIPTS / name).read_text()
            self.assertNotIn("pfctl -f", text, name)
            self.assertNotIn('load anchor "vigo"', text, name)

    def test_the_two_service_users_are_named(self):
        run = (SCRIPTS / "run.sh").read_text()
        self.assertIn("_vigo_daemon", run)
        self.assertIn("_vigo_agent", run)
        setup = (SCRIPTS / "setup-users.sh").read_text()
        self.assertIn("_vigo_daemon", setup)
        self.assertIn("_vigo_agent", setup)


if __name__ == "__main__":
    unittest.main()
