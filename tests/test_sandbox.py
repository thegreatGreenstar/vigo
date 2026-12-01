"""The macOS profiles, run for real.

The suite never touches the network, and these checks do not either: they only
read and write files under a temporary directory.  On anything but macOS, or
where `sandbox-exec` is absent, they skip instead of pretending to pass.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SANDBOX = "/usr/bin/sandbox-exec"
PROFILE = Path(__file__).resolve().parent.parent / "deploy" / "native" / "vigo.sb"


def _can_run() -> bool:
    if sys.platform != "darwin":
        return False
    if not (Path(SANDBOX).exists() and PROFILE.exists()):
        return False
    done = subprocess.run(
        [SANDBOX, "-p", "(version 1)(allow default)", "/usr/bin/true"],
        capture_output=True,
    )
    return done.returncode == 0


@unittest.skipUnless(_can_run(), "needs macOS and a working sandbox-exec")
class SandboxTest(unittest.TestCase):
    def setUp(self) -> None:
        # Resolved, because the sandbox matches the real path: /var/folders is
        # a symlink to /private/var/folders and a rule on the first never fires.
        self.root = Path(tempfile.mkdtemp(prefix="vigo-sandbox-")).resolve()
        self.checkout = self.root / "checkout"
        self.state = self.root / "state"
        self.tmp = self.root / "tmp"
        self.outside = self.root / "outside"
        for directory in (self.checkout, self.state, self.tmp, self.outside):
            directory.mkdir()
        (self.checkout / "inside.txt").write_text("inside\n")
        (self.outside / "secret.txt").write_text("secret\n")
        self.addCleanup(shutil.rmtree, self.root, True)

    def run_profile(self, *command: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [
                SANDBOX,
                "-D", f"CHECKOUT={self.checkout}",
                "-D", f"STATE={self.state}",
                "-D", f"SSH_DIR={self.state}",
                "-D", f"TMPDIR={self.tmp}",
                "-D", f"SSH_AUTH_SOCK={self.root}/no.sock",
                "-f", str(PROFILE),
                *command,
            ],
            capture_output=True,
            text=True,
        )

    def test_the_checkout_is_readable(self):
        done = self.run_profile("/bin/cat", str(self.checkout / "inside.txt"))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.strip(), "inside")

    def test_a_path_outside_the_trees_is_not(self):
        done = self.run_profile("/bin/cat", str(self.outside / "secret.txt"))
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("Operation not permitted", done.stderr)

    def test_the_state_is_writable(self):
        done = self.run_profile("/bin/sh", "-c", f"echo x > {self.state}/written")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertTrue((self.state / "written").exists())

    def test_another_directory_is_not_writable(self):
        done = self.run_profile("/bin/sh", "-c", f"echo x > {self.outside}/written")
        self.assertNotEqual(done.returncode, 0)
        self.assertFalse((self.outside / "written").exists())

    def test_the_keychain_is_not_readable(self):
        done = self.run_profile("/bin/cat", str(Path.home() / "Library" / "Keychains"))
        self.assertNotEqual(done.returncode, 0)

    def test_a_denied_program_is_not_started(self):
        done = self.run_profile("/usr/bin/security", "list-keychains")
        self.assertNotEqual(done.returncode, 0)

    def test_a_launchctl_is_not_started(self):
        done = self.run_profile("/bin/launchctl", "list")
        self.assertNotEqual(done.returncode, 0)

    def test_the_profile_needs_no_shell_to_be_tricked(self):
        # A symlink resolves to the denied path, so it is denied too.
        link = self.checkout / "link"
        os.symlink(self.outside / "secret.txt", link)
        done = self.run_profile("/bin/cat", str(link))
        self.assertNotEqual(done.returncode, 0)
