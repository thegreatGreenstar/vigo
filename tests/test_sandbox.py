"""App Sandbox, run for real.

The suite never touches the network.  These checks build a throwaway signed
bundle, grant it one temporary directory, and confirm that the grant works and
that a path outside it does not.  On a platform without `clang` or `codesign`,
they skip rather than pretend to pass.
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LAUNCH_C = ROOT / "deploy" / "native" / "launch.c"
CODESIGN = "/usr/bin/codesign"
CLANG = shutil.which("clang")


def _can_run() -> bool:
    return bool(
        sys.platform == "darwin"
        and CLANG
        and Path(CODESIGN).exists()
        and LAUNCH_C.exists()
    )


@unittest.skipUnless(_can_run(), "needs macOS, clang and codesign")
class AppSandboxTest(unittest.TestCase):
    def setUp(self) -> None:
        self.root = Path(tempfile.mkdtemp(prefix="vigo-appsandbox-")).resolve()
        self.allowed = self.root / "allowed"
        self.denied = self.root / "denied"
        self.allowed.mkdir()
        self.denied.mkdir()
        (self.allowed / "inside.txt").write_text("inside\n")
        (self.denied / "secret.txt").write_text("secret\n")
        self.app = self.root / "Probe.app"
        (self.app / "Contents" / "MacOS").mkdir(parents=True)
        (self.app / "Contents" / "Info.plist").write_text(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
            "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
            "<plist version=\"1.0\"><dict>"
            "<key>CFBundleIdentifier</key><string>com.vigo.sbtest</string>"
            "<key>CFBundleExecutable</key><string>launch</string>"
            "<key>CFBundlePackageType</key><string>APPL</string>"
            "</dict></plist>\n"
        )
        subprocess.run(
            [CLANG, "-O2", "-o", str(self.app / "Contents" / "MacOS" / "launch"),
             str(LAUNCH_C)],
            check=True,
        )
        entitlements = self.root / "ent.plist"
        entitlements.write_text(
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
            "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" "
            "\"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
            "<plist version=\"1.0\"><dict>"
            "<key>com.apple.security.app-sandbox</key><true/>"
            "<key>com.apple.security.temporary-exception.files.absolute-path"
            ".read-write</key><array>"
            f"<string>{self.allowed}/</string></array>"
            "</dict></plist>\n"
        )
        subprocess.run(
            [CODESIGN, "--force", "--sign", "-", "--identifier", "com.vigo.sbtest",
             "--entitlements", str(entitlements), str(self.app)],
            check=True, capture_output=True,
        )
        self.addCleanup(shutil.rmtree, self.root, True)

    def run_app(self, *command: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [str(self.app / "Contents" / "MacOS" / "launch"), *command],
            capture_output=True, text=True,
        )

    def test_the_granted_directory_is_readable(self):
        done = self.run_app("/bin/cat", str(self.allowed / "inside.txt"))
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(done.stdout.strip(), "inside")

    def test_a_path_outside_the_grant_is_denied(self):
        done = self.run_app("/bin/cat", str(self.denied / "secret.txt"))
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("Operation not permitted", done.stderr)

    def test_the_child_inherits_the_sandbox(self):
        # /bin/cat is a child of the signed launcher, not a sandboxed binary.
        done = self.run_app("/bin/cat", str(self.denied / "secret.txt"))
        self.assertNotEqual(done.returncode, 0)

    def test_the_home_is_not_reachable(self):
        done = self.run_app("/bin/cat", str(Path.home() / ".ssh" / "config"))
        self.assertNotEqual(done.returncode, 0)


if __name__ == "__main__":
    unittest.main()
