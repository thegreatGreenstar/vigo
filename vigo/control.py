"""Control both halves of Vigo from one command.

    vigo on       start the daemon and the agent
    vigo off      stop both
    vigo pause    refuse new questions, let the running one finish, and drop
                  the agent's CPU ceiling from 65% to 35%
    vigo resume   accept questions again, and restore 65%
    vigo status   what is running, and whether it is paused

The daemon holds the paused flag in its state file, so it survives a restart
and the CPU cap reads it without a second channel.  `pause` and `resume` go
through the peer API, which every daemon already serves on its own port.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
from pathlib import Path

from . import __version__, config as configuration, log
from .peer import PeerClient
from .state import State

NATIVE_LABELS = ("dev.vigo.agent", "dev.vigo.bot")
CONTAINER_LABELS = ("dev.vigo.container",)
AGENT_LABEL = "dev.vigo.agent"

# A game gets the rest.  The cap reads the paused flag and lowers the agent.
AGENT_CPU = 65
AGENT_CPU_PAUSED = 35
DAEMON_CPU = 5

# The agent's uid cannot read the daemon's state, so the paused flag the cap
# reads lives in a file both can reach.  It is not a secret.
PAUSE_FLAG = Path(os.environ.get("VIGO_PAUSE_FLAG", "/Users/Shared/vigo/paused"))


def _set_flag(paused: bool) -> None:
    try:
        PAUSE_FLAG.parent.mkdir(parents=True, exist_ok=True)
        PAUSE_FLAG.write_text("1\n" if paused else "0\n", encoding="utf-8")
    except OSError as error:
        log.error(f"pause: cannot write {PAUSE_FLAG} ({error.strerror})")


def _agents_dir(home: Path | None = None) -> Path:
    return (home or Path.home()) / "Library" / "LaunchAgents"


def backend(home: Path | None = None) -> str:
    """Which supervisor owns Vigo here: native, container, systemd, or none."""
    if Path("/Library/LaunchDaemons/dev.vigo.bot.plist").exists():
        return "native"
    agents = _agents_dir(home)
    if (agents / "dev.vigo.bot.plist").exists():
        return "native"
    if (agents / "dev.vigo.container.plist").exists():
        return "container"
    if sys.platform.startswith("linux") and shutil.which("systemctl"):
        done = subprocess.run(
            ["systemctl", "--user", "cat", "vigo.service"],
            capture_output=True, text=True,
        )
        if done.returncode == 0:
            return "systemd"
    return "none"


def labels(name: str) -> tuple[str, ...]:
    if name == "native":
        return NATIVE_LABELS
    if name == "container":
        return CONTAINER_LABELS
    return ()


def launchd_state(label: str) -> tuple[bool, int | None]:
    """Whether the job is loaded, and its pid when it is running."""
    if sys.platform != "darwin":
        return (False, None)
    for domain in (f"system/{label}", f"gui/{os.getuid()}/{label}"):
        done = subprocess.run(
            ["launchctl", "print", domain],
            capture_output=True, text=True,
        )
        if done.returncode != 0:
            continue
        pid: int | None = None
        for line in done.stdout.splitlines():
            text = line.strip()
            if text.startswith("pid = "):
                try:
                    pid = int(text.split("=", 1)[1].strip())
                except ValueError:
                    pid = None
        return (True, pid)
    return (False, None)


def _plist(label: str, home: Path | None = None) -> Path:
    system = Path("/Library/LaunchDaemons") / f"{label}.plist"
    if system.exists():
        return system
    return _agents_dir(home) / f"{label}.plist"


def _system_domain(label: str) -> bool:
    return (Path("/Library/LaunchDaemons") / f"{label}.plist").exists()


def _start_jobs(name: str, home: Path | None = None) -> int:
    if sys.platform == "darwin":
        for label in labels(name):
            loaded, pid = launchd_state(label)
            if not loaded:
                path = _plist(label, home)
                if not path.exists():
                    log.error(f"on: {path} is missing; run deploy/native/install.sh")
                    return 2
                if _system_domain(label):
                    command = ["sudo", "launchctl", "bootstrap", "system", str(path)]
                else:
                    command = ["launchctl", "bootstrap", f"gui/{os.getuid()}", str(path)]
                done = subprocess.run(command, capture_output=True, text=True)
                if done.returncode != 0:
                    log.error(f"on: {label} did not start ({done.stderr.strip()})")
                    return 1
            elif pid is None:
                if _system_domain(label):
                    command = ["sudo", "launchctl", "kickstart", "-k", f"system/{label}"]
                else:
                    command = ["launchctl", "kickstart", "-k", f"gui/{os.getuid()}/{label}"]
                subprocess.run(command, capture_output=True)
        return 0
    if name == "systemd":
        if subprocess.run(["systemctl", "--user", "start", "vigo.service"]).returncode != 0:
            log.error("on: systemctl refused to start vigo")
            return 1
        return 0
    log.error("on: no Vigo job is installed here")
    return 2


def _stop_jobs(name: str) -> int:
    if sys.platform == "darwin":
        for label in labels(name):
            if _system_domain(label):
                command = ["sudo", "launchctl", "bootout", f"system/{label}"]
            else:
                command = ["launchctl", "bootout", f"gui/{os.getuid()}/{label}"]
            subprocess.run(command, capture_output=True)
        return 0
    if name == "systemd":
        subprocess.run(["systemctl", "--user", "stop", "vigo.service"], capture_output=True)
        return 0
    log.error("off: no Vigo job is installed here")
    return 2


def peer_url(settings: configuration.Config) -> str:
    host = settings.peer_host
    if host in ("", "0.0.0.0", "::", "[::]"):
        host = "127.0.0.1"
    return f"http://{host}:{settings.peer_port}"


def _client(settings: configuration.Config) -> PeerClient:
    return PeerClient(peer_url(settings), settings.password)


def _cpu(pid: int) -> str:
    done = subprocess.run(
        ["ps", "-o", "%cpu=", "-p", str(pid)], capture_output=True, text=True,
    )
    text = done.stdout.strip()
    return f"{text}% cpu" if text else "unknown cpu"


def pause(settings: configuration.Config) -> int:
    if not settings.peer_port:
        log.error("pause: the settings need 'peerPort' so the daemon can be reached")
        return 2
    try:
        _client(settings).pause()
    except OSError as error:
        log.error(f"pause: the daemon did not answer ({error}); is it running?")
        return 1
    _set_flag(True)
    log.info(f"pause: new questions are refused; the agent is held to {AGENT_CPU_PAUSED}%")
    return 0


def resume(settings: configuration.Config) -> int:
    if not settings.peer_port:
        log.error("resume: the settings need 'peerPort' so the daemon can be reached")
        return 2
    try:
        _client(settings).resume()
    except OSError as error:
        log.error(f"resume: the daemon did not answer ({error}); is it running?")
        return 1
    _set_flag(False)
    log.info(f"resume: questions are accepted again; the agent is back to {AGENT_CPU}%")
    return 0


def on(settings: configuration.Config, home: Path | None = None) -> int:
    name = backend(home)
    if name == "none":
        log.error("on: no Vigo job is installed here")
        return 2
    _set_flag(False)
    # A start is a fresh start: clear the paused flag before the daemon reads
    # it, or go through the API when it is already running.
    loaded, pid = launchd_state("dev.vigo.bot")
    if loaded and pid is not None and settings.peer_port:
        try:
            _client(settings).resume()
        except OSError:
            pass
    else:
        try:
            State().set_paused(False)
        except OSError:
            pass
    started = _start_jobs(name, home)
    if started == 0:
        log.info(f"on: {name} is starting")
    return started


def off(name: str | None = None, home: Path | None = None) -> int:
    which = name or backend(home)
    if which == "none":
        log.error("off: no Vigo job is installed here")
        return 2
    stopped = _stop_jobs(which)
    if stopped == 0:
        log.info(f"off: {which} stopped")
    return stopped


def status(settings: configuration.Config, home: Path | None = None) -> int:
    name = backend(home)
    print(f"backend: {name}")
    if name in ("native", "container"):
        for label in labels(name):
            loaded, pid = launchd_state(label)
            if loaded and pid is not None:
                print(f"{label}: running (pid {pid}, {_cpu(pid)})")
            elif loaded:
                print(f"{label}: loaded, not running")
            else:
                print(f"{label}: stopped")
    elif name == "systemd":
        done = subprocess.run(
            ["systemctl", "--user", "is-active", "vigo.service"],
            capture_output=True, text=True,
        )
        print(f"vigo.service: {done.stdout.strip() or 'unknown'}")
    try:
        paused = State().is_paused() or (
            PAUSE_FLAG.exists() and PAUSE_FLAG.read_text(encoding="utf-8").strip() == "1"
        )
    except OSError:
        paused = False
    print(f"vigo: {__version__}")
    print(f"paused: {'yes' if paused else 'no'}")
    if name == "native":
        print(f"cpu cap: daemon {DAEMON_CPU}%, agent {AGENT_CPU}% "
              f"({AGENT_CPU_PAUSED}% while paused)")
    return 0


def upgrade() -> int:
    """Run the root-only updater, which pulls the daemon's code and restarts it."""
    script = Path("/usr/local/libexec/vigo/upgrade.sh")
    if not script.exists():
        log.error("upgrade: /usr/local/libexec/vigo/upgrade.sh is missing")
        return 2
    done = subprocess.run(["sudo", str(script)])
    return done.returncode


def command(name: str, settings: configuration.Config, home: Path | None = None) -> int:
    if name == "on":
        return on(settings, home)
    if name == "off":
        return off(None, home)
    if name == "pause":
        return pause(settings)
    if name == "resume":
        return resume(settings)
    if name == "status":
        return status(settings, home)
    if name == "upgrade":
        return upgrade()
    log.error(f"unknown command {name!r}")
    return 2
