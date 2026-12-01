"""A CPU ceiling for one process tree, without a kernel quota.

macOS has no cgroup and no per-process CPU percentage.  The scheduler offers
QoS classes, which yield under load but do not bound a process, and `rlimit`
counts total CPU seconds, not a rate.  So this samples the tree's CPU time and,
when it has used more than its share of the last window, stops the tree for the
rest of the window.  It is a duty cycle, not a quota: one window can overshoot
before the stop lands.

    python -m vigo.cap --pid 1234 --percent 65 --paused-percent 35 \
        --state ~/.local/state/vigo/state.json --interval 0.25

`--percent` is a share of the whole machine, so 65 on ten cores is 6.5 cores.
The paused share is read from the daemon's state file, so `vigo pause` lowers
the ceiling without this process being signalled.  A tree that is gone ends
the loop.
"""

from __future__ import annotations

import argparse
import json
import os
import signal
import subprocess
import sys
import time
from pathlib import Path

STOPPED: set[int] = set()


def _seconds(text: str) -> float:
    """`106:47.13`, `1:02:03.45` or `12.34` as seconds."""
    text = text.strip()
    if not text:
        return 0.0
    days = 0.0
    if "-" in text:
        head, text = text.split("-", 1)
        try:
            days = float(head) * 86400.0
        except ValueError:
            days = 0.0
    parts = text.split(":")
    try:
        values = [float(part) for part in parts]
    except ValueError:
        return days
    total = 0.0
    for value in values:
        total = total * 60.0 + value
    return days + total


def _snapshot() -> dict[int, tuple[int, float]]:
    """pid -> (parent pid, CPU seconds), for every process this user can see."""
    try:
        done = subprocess.run(
            ["ps", "-Ao", "pid=,ppid=,time="],
            capture_output=True, text=True, timeout=10,
        )
    except (OSError, subprocess.SubprocessError):
        return {}
    found: dict[int, tuple[int, float]] = {}
    for line in done.stdout.splitlines():
        parts = line.split()
        if len(parts) < 3:
            continue
        try:
            pid, parent = int(parts[0]), int(parts[1])
        except ValueError:
            continue
        found[pid] = (parent, _seconds(parts[2]))
    return found


def _tree(root: int, snapshot: dict[int, tuple[int, float]]) -> set[int]:
    """The root and everything descended from it."""
    alive = {root}
    changed = True
    while changed:
        changed = False
        for pid, (parent, _) in snapshot.items():
            if parent in alive and pid not in alive:
                alive.add(pid)
                changed = True
    return alive


def _budget(interval: float, percent: float, cores: int) -> float:
    """Core-seconds allowed in one window."""
    return max(0.0, interval * cores * percent / 100.0)


def _paused(path: Path | None) -> bool:
    if path is None:
        return False
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return bool(data.get("paused")) if isinstance(data, dict) else False


def _flagged(path: Path | None) -> bool:
    """A plain flag file, for a cap that cannot read the daemon's state.

    The agent's uid cannot read the owner's state directory, so `vigo pause`
    writes one world-readable line for it.
    """
    if path is None:
        return False
    try:
        text = path.read_text(encoding="utf-8").strip().lower()
    except OSError:
        return False
    return text in ("1", "true", "yes", "on")


def _signal(pids: set[int], number: int) -> None:
    for pid in pids:
        try:
            os.kill(pid, number)
        except (ProcessLookupError, PermissionError):
            continue


def _stop(root: int, snapshot: dict[int, tuple[int, float]]) -> set[int]:
    """Stop the tree, never this process or its own children."""
    tree = _tree(root, snapshot) - _tree(os.getpid(), snapshot)
    _signal(tree, signal.SIGSTOP)
    return tree


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="vigo.cap", description=__doc__)
    parser.add_argument("--pid", type=int, required=True)
    parser.add_argument("--percent", type=float, default=65.0)
    parser.add_argument("--paused-percent", type=float, default=35.0)
    parser.add_argument("--interval", type=float, default=0.25)
    parser.add_argument("--state", type=Path, default=None)
    parser.add_argument("--flag", type=Path, default=None,
                        help="a plain 'paused' file, for a cap in another uid")
    args = parser.parse_args(argv)

    cores = os.cpu_count() or 1
    interval = max(0.05, args.interval)
    held: set[int] = set()

    def release(*_: object) -> None:
        _signal(held, signal.SIGCONT)
        held.clear()

    for number in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
        try:
            signal.signal(number, lambda *_: sys.exit(0))
        except (OSError, ValueError):
            pass

    previous: float | None = None
    try:
        while True:
            snapshot = _snapshot()
            if args.pid not in snapshot:
                return 0
            now = sum(cpu for pid, (_, cpu) in snapshot.items()
                      if pid in _tree(args.pid, snapshot))
            if previous is None:
                previous = now
                time.sleep(interval)
                continue
            used = max(0.0, now - previous)
            previous = now
            paused = _paused(args.state) or _flagged(args.flag)
            percent = args.paused_percent if paused else args.percent
            if percent >= 100.0:
                time.sleep(interval)
                continue
            budget = _budget(interval, percent, cores)
            if used <= budget:
                time.sleep(interval)
                continue
            rate = max(1e-6, cores * percent / 100.0)
            pause = min(2.0 * interval, (used - budget) / rate)
            held = _stop(args.pid, snapshot)
            time.sleep(pause)
            _signal(held, signal.SIGCONT)
            held = set()
    finally:
        release()


if __name__ == "__main__":
    raise SystemExit(main())
