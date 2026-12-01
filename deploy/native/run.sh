#!/bin/sh
# Run one half of Vigo as its own service user.
#
#   run.sh daemon   as _vigo_daemon
#   run.sh agent    as _vigo_agent
#
# The boundary is POSIX and launchd, both shipped with macOS and covered by its
# security updates.  Each service owns its home with mode 0700.  The agent has
# group write on ~/Projects and search on the owner's home, and nothing else.
# Neither can read the owner's login Keychain or start a job as the owner.
#
# There is no sandbox API here, no entitlement and no container.  `setup-users.sh`
# creates the two users, and `install.sh` fills their homes.
set -eu

role=${1:-daemon}
apps=${VIGO_APPS:-/usr/local/libexec/vigo}
python=${VIGO_PYTHON:-/opt/homebrew/bin/python3.14}
pause_flag=${VIGO_PAUSE_FLAG:-/Users/Shared/vigo/paused}

say() { printf 'vigo: %s\n' "$*" >&2; }
die() { say "$*"; exit 2; }

json_value() {
    "$python" - "$1" "$2" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        value = json.load(handle)
    for part in sys.argv[2].split("."):
        value = value[part]
    print(value)
except Exception:
    raise SystemExit(1)
PY
}

[ -x "$python" ] || die "$python is not executable"

case "$role" in
daemon)
    home=${HOME:?}
    checkout=$home/vigo
    config=$home/.config/vigo/vigo.json
    state_root=$home/.local/state
    state=$state_root/vigo
    [ -d "$checkout" ] || die "$checkout is missing"
    [ -f "$config" ] || die "$config is missing"

    peer_host=$(json_value "$config" peerHost 2>/dev/null || printf '127.0.0.1')
    case "$peer_host" in
    0.0.0.0|"::"|"[::]")
        die "a native install needs peerHost 127.0.0.1 or a tailnet address, not $peer_host"
        ;;
    esac

    mkdir -p "$home/.ssh"
    chmod 700 "$home/.ssh"
    cp "$apps/known_hosts" "$home/.ssh/known_hosts"
    cat > "$home/.ssh/config" <<EOF
Host github.com github-read github-write
    HostName github.com
    User git
    IdentityFile $home/.ssh/vigo_ed25519
    IdentitiesOnly yes
    UserKnownHostsFile $home/.ssh/known_hosts
    StrictHostKeyChecking yes
    BatchMode yes
EOF

    "$python" "$apps/cap.py" --pid $$ --percent 5 --paused-percent 5 \
        --state "$state/state.json" --interval 1.0 &
    cap_pid=$!
    trap 'kill "$cap_pid" 2>/dev/null || true' EXIT INT TERM

    export VIGO_SUPERVISOR=exit
    export VIGO_CONFIG=$config
    export XDG_STATE_HOME=$state_root
    export GIT_CONFIG_GLOBAL=/dev/null
    export GIT_CONFIG_SYSTEM=/dev/null
    export GIT_SSH_COMMAND="/usr/bin/ssh -F $home/.ssh/config"
    export PYTHONPATH=$checkout
    export PYTHONDONTWRITEBYTECODE=1

    exec "$python" -m vigo
    ;;
agent)
    home=${HOME:?}
    config=$home/.config/vigo/agent.json
    password_file=$home/.config/vigo/agent-password
    [ -f "$config" ] || die "$config is missing"
    bind=$(json_value "$config" bind) || die "$config has no 'bind'"
    port=$(json_value "$config" port) || port=4096
    owner_home=$(json_value "$config" ownerHome) || die "$config has no 'ownerHome'"
    [ -r "$password_file" ] || die "$password_file is not readable"
    password=$(cat "$password_file")
    [ -n "$password" ] || die "$password_file is empty"

    export OPENCODE_PASSWORD=$password
    export PYTHONDONTWRITEBYTECODE=1

    "$python" "$apps/cap.py" --pid $$ --percent 65 --paused-percent 35 \
        --flag "$pause_flag" --interval 0.25 &
    cap_pid=$!
    trap 'kill "$cap_pid" 2>/dev/null || true' EXIT INT TERM

    exec "$owner_home/.opencode/bin/opencode" serve \
        --hostname "$bind" --port "$port"
    ;;
*)
    die "role '$role' is not daemon or agent"
    ;;
esac
