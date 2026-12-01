#!/usr/bin/env python3.14
"""Resolve one of Vigo's secrets, as the owner, and write it for a service user.

The services run under their own uids, so they cannot read the owner's login
Keychain.  The installer runs this as the owner, which can, and hands the value
to the service as a 0600 file.  Nothing here prints a value.

    secrets.py --config vigo.json --write password --out FILE
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent.parent))

from vigo import config as configuration  # noqa: E402

MODE = 0o600


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(prog="secrets")
    parser.add_argument("--config", required=True)
    parser.add_argument("--write", required=True,
                        choices=("token", "password", "peerPassword"))
    parser.add_argument("--out", required=True)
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

    value = configuration.secret(raw, args.write, "the file", base)
    if not value:
        print(f"vigo: the settings name no {args.write}", file=sys.stderr)
        return 2

    out = Path(os.path.expanduser(args.out))
    handle = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, MODE)
    try:
        os.write(handle, (value + "\n").encode())
    finally:
        os.close(handle)
    os.chmod(out, MODE)
    print(f"wrote {out}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
