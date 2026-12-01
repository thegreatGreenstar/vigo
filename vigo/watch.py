"""Pause Vigo while a game owns the screen, and resume when it lets go.

macOS has no public Game Mode API.  The signal used here is the display-sleep
assertion a full-screen game holds, minus the owners that are not games, and
minus any owner inside the agent's own process tree: the agent may start an
emulator itself, and pausing would throttle the work it just began.

It is a heuristic.  A full-screen video holds the same assertion, which is why
the owner list is short and why `--once` and `--dry-run` exist.  On Linux the
same idea uses GameMode's inhibitor when it is present, then systemd's idle
inhibitors.
"""

from __future__ import annotations

import re
import subprocess
import sys
import time
from collections.abc import Callable
from pathlib import Path

from . import cap, config as configuration, log

# Owners that hold a display assertion without being a game.
NOT_A_GAME = {
    "Google Chrome", "Google Chrome Helper", "Safari", "Firefox", "Arc",
    "VLC", "IINA", "mpv", "QuickTime Player", "Photos", "Preview",
    "Zoom", "zoom.us", "Microsoft Teams", "FaceTime", "Keynote",
    "Screen Sharing", "screencaptureui", "caffeinate", "OBS",
}

ASSERTION = re.compile(r"pid\s+(\d+)\(([^)]+)\):.*PreventUserIdleDisplaySleep")
INHIBIT = re.compile(r"^\s*\d+\s+(\d+)\s+(\S+)\s+(\d+)\s+(\S+)\s+idle", re.MULTILINE)


def _owners(text: str) -> list[tuple[int, str]]:
    """The processes holding a display-sleep assertion, from `pmset -g assertions`."""
    return [(int(pid), name) for pid, name in ASSERTION.findall(text)]


def _agent_tree() -> set[int]:
    """The agent and its children, so its own emulator does not pause Vigo."""
    from . import control

    _, pid = control.launchd_state(control.AGENT_LABEL)
    if pid is None:
        return set()
    return cap._tree(pid, cap._snapshot())


def _macos_signal() -> tuple[bool, str]:
    try:
        done = subprocess.run(
            ["pmset", "-g", "assertions"], capture_output=True, text=True, timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return (False, "pmset did not answer")
    inside = _agent_tree()
    for pid, name in _owners(done.stdout):
        if name in NOT_A_GAME or pid in inside:
            continue
        return (True, f"{name} holds the display")
    return (False, "no game-like owner holds the display")


def _linux_signal() -> tuple[bool, str]:
    """GameMode's own count, then systemd's idle inhibitors, best effort."""
    if not Path("/usr/bin/gdbus").exists() and not Path("/bin/gdbus").exists():
        return (False, "gdbus is not installed")
    try:
        done = subprocess.run(
            ["gdbus", "call", "--session",
             "--dest", "com.feralinteractive.GameMode",
             "--object-path", "/com/feralinteractive/GameMode",
             "--method", "org.freedesktop.DBus.Properties.Get",
             "com.feralinteractive.GameMode", "ClientCount"],
            capture_output=True, text=True, timeout=5,
        )
    except (OSError, subprocess.SubprocessError):
        return (False, "GameMode is not on the bus")
    match = re.search(r"uint32\s+(\d+)", done.stdout)
    if match and int(match.group(1)) > 0:
        return (True, f"GameMode has {match.group(1)} client(s)")
    return (False, "GameMode has no client")


def signal() -> tuple[bool, str]:
    if sys.platform == "darwin":
        return _macos_signal()
    if sys.platform.startswith("linux"):
        return _linux_signal()
    return (False, "this platform has no game signal")


def watch(settings: configuration.Config, interval: float = 3.0, clear: float = 25.0,
          detect: Callable[[], tuple[bool, str]] | None = None,
          dry: bool = False) -> int:
    """Poll, pause on the first sign, and resume after the sign is gone."""
    probe = detect or signal
    paused = False
    quiet_since: float | None = None
    try:
        while True:
            active, why = probe()
            if dry:
                print(f"{'game' if active else 'clear'}: {why}")
            elif active and not paused:
                if _pause(settings) == 0:
                    paused = True
                    log.info(f"watch: paused ({why})")
            elif not active and paused:
                if quiet_since is None:
                    quiet_since = time.monotonic()
                elif time.monotonic() - quiet_since >= clear:
                    if _resume(settings) == 0:
                        paused = False
                        quiet_since = None
                        log.info("watch: resumed; the screen is clear")
            else:
                quiet_since = None
            time.sleep(max(0.5, interval))
    except KeyboardInterrupt:
        return 0
    finally:
        if paused:
            _resume(settings)


def _pause(settings: configuration.Config) -> int:
    from . import control

    return control.pause(settings)


def _resume(settings: configuration.Config) -> int:
    from . import control

    return control.resume(settings)
