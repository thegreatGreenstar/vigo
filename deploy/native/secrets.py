#!/usr/bin/env python3.14
"""Resolve Vigo's secrets outside the sandbox, then run a command inside it.

The daemon cannot reach the Keychain and must not read a secret from a file:
a file of the same user can be hardlinked into a directory the sandbox allows,
and then read.  So the launcher, which is not sandboxed, resolves the secrets
with the rules the settings already use (`tokenCommand`, `passwordCommand`,
`tokenFile`, ...), writes a runtime copy of the settings that names two
descriptors instead of the values, and passes those descriptors to the daemon.

The descriptors are opened on unlinked files.  There is no path left, so no
hardlink can find them, and the daemon closes each one after reading it.

    secrets.py --config vigo.json --runtime vigo.native.json -- VigoDaemon.app/...

    secrets.py --config vigo.json --write password --out FILE

Nothing here prints a secret.  The write form exists for the agent's password,
which another uid must read and this process must never show.
"""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from vigo import config as configuration  # noqa: E402

RUNTIME_MODE = 0o600


def _resolved(raw: dict, base: Path, key: str, where: str) -> str:
    return configuration.secret(raw, key, where, base)


def _runtime(raw: dict, base: Path) -> dict:
    """The settings with every command and file form resolved, and no values."""
    runtime = json.loads(json.dumps(raw))
    runtime.pop("token", None)
    runtime.pop("tokenFile", None)
    runtime.pop("tokenCommand", None)
    runtime.pop("password", None)
    runtime.pop("passwordFile", None)
    runtime.pop("passwordCommand", None)
    runtime.pop("peerPassword", None)
    runtime.pop("peerPasswordFile", None)
    runtime.pop("peerPasswordCommand", None)

    if not _resolved(raw, base, "token", "the file"):
        raise SystemExit("vigo: the settings name no token")

    for index, entry in enumerate(runtime.get("devices", [])):
        if not isinstance(entry, dict):
            continue
        if any(key in entry for key in ("passwordFile", "passwordCommand")):
            value = _resolved(entry, base, "password", f"devices[{index}]")
            entry.pop("passwordFile", None)
            entry.pop("passwordCommand", None)
            entry["password"] = value
    return runtime


def _anonymous(value: str, directory: Path) -> int:
    """A descriptor on a file that has no name and is deleted at once."""
    handle, path = tempfile.mkstemp(dir=directory, prefix=".secret-")
    try:
        os.write(handle, value.encode())
        os.lseek(handle, 0, 0)
    finally:
        os.unlink(path)
    # Move it above the range used for descriptors 3 and 4, so assigning one
    # target can never close the other source.
    high = fcntl.fcntl(handle, fcntl.F_DUPFD, 100)
    os.close(handle)
    return high


def build(config_path: Path, runtime_path: Path) -> tuple[str, str, str]:
    base = config_path.parent
    try:
        raw = json.loads(config_path.read_text(encoding="utf-8"))
    except OSError as error:
        raise SystemExit(f"vigo: {config_path}: cannot be read ({error.strerror})")
    except json.JSONDecodeError as error:
        raise SystemExit(f"vigo: {config_path}: not JSON ({error.msg})")

    runtime = _runtime(raw, base)
    token = _resolved(raw, base, "token", "the file")
    password = _resolved(raw, base, "password", "the file") or ""

    peer = _resolved(raw, base, "peerPassword", "the file")
    runtime["tokenFd"] = 3
    if password:
        runtime["passwordFd"] = 4
    else:
        runtime.pop("passwordFd", None)
    if peer:
        runtime["peerPasswordFd"] = 5
    else:
        runtime.pop("peerPasswordFd", None)

    runtime_path.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(runtime, indent=2) + "\n"
    handle = os.open(runtime_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, RUNTIME_MODE)
    try:
        os.write(handle, text.encode())
    finally:
        os.close(handle)
    os.chmod(runtime_path, RUNTIME_MODE)
    return token, password, peer


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="secrets")
    parser.add_argument("--config", required=True)
    parser.add_argument("--runtime")
    parser.add_argument("--write", choices=("token", "password", "peerPassword"))
    parser.add_argument("--out")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args(argv)

    config_path = Path(os.path.expanduser(args.config))
    base = config_path.parent
    try:
        raw = json.loads(config_path.read_text(encoding="utf-8"))
    except OSError as error:
        print(f"vigo: {config_path}: cannot be read ({error.strerror})", file=sys.stderr)
        return 2
    except json.JSONDecodeError as error:
        print(f"vigo: {config_path}: not JSON ({error.msg})", file=sys.stderr)
        return 2

    if args.write:
        if not args.out:
            parser.error("--out is needed with --write")
        out = Path(os.path.expanduser(args.out))
        value = _resolved(raw, base, args.write, "the file")
        if not value:
            print(f"vigo: the settings name no {args.write}", file=sys.stderr)
            return 2
        handle = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(handle, (value + "\n").encode())
        finally:
            os.close(handle)
        os.chmod(out, 0o600)
        print(f"wrote {out}")
        return 0

    if not args.runtime or not args.command:
        parser.error("--runtime and a command are both needed")
    runtime_path = Path(os.path.expanduser(args.runtime))
    token, password, peer = build(config_path, runtime_path)

    token_fd = _anonymous(token, runtime_path.parent)
    password_fd = _anonymous(password, runtime_path.parent) if password else -1
    peer_fd = _anonymous(peer, runtime_path.parent) if peer else -1
    for target, source in ((3, token_fd), (4, password_fd), (5, peer_fd)):
        if source < 0:
            continue
        os.dup2(source, target)
        os.close(source)
        os.set_inheritable(target, True)

    command = list(args.command)
    if command and command[0] == "--":
        command = command[1:]
    try:
        os.execv(command[0], command)
    except OSError as error:
        print(f"vigo: cannot run {command[0]}: {error.strerror}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
