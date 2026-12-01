#!/bin/sh
# Run Vigo natively on macOS, under Seatbelt.
#
#   deploy/native/run.sh              # the daemon
#   deploy/native/run.sh agent        # the second OpenCode, for the agent
#   deploy/native/run.sh --check      # read the settings and stop
#
# There is no VM and no Linux layer.  The daemon and the agent are two macOS
# processes, each in its own profile: the daemon cannot see ~/Projects, and the
# agent cannot see the daemon's settings, state or Keychain.  The agent has its
# own home, so it is a second OpenCode rather than a mode of yours.
#
# Secrets are resolved here, outside the sandbox, and cross into the daemon on
# descriptors that point at unlinked files.  The daemon never reads a secret
# from a path, so a hardlink cannot find one.
set -eu

here=$(cd "$(dirname "$0")/../.." && pwd -P)
native=$here/deploy/native
role=${1:-daemon}

home=${HOME:?}
config=${VIGO_CONFIG:-$home/.config/vigo/vigo.json}
state_root=${VIGO_STATE_HOME:-${XDG_STATE_HOME:-$home/.local/state}}
state=$state_root/vigo
python=${VIGO_PYTHON:-/opt/homebrew/bin/python3.14}
sandbox=/usr/bin/sandbox-exec
# The sandbox matches the resolved path: /var/folders is a symlink to
# /private/var/folders, and a rule on the first name never fires.
tmpdir=$(cd "${TMPDIR:-/tmp}" && pwd -P)
port=${VIGO_OPENCODE_PORT:-4096}
agent_home=${VIGO_AGENT_HOME:-$home/.local/share/vigo-agent}
projects=${VIGO_PROJECTS:-$home/Projects}
opencode=${VIGO_OPENCODE:-$home/.opencode/bin/opencode}

say() { printf 'vigo: %s\n' "$*" >&2; }
die() { say "$*"; exit 2; }

[ -x "$python" ] || die "$python is not executable; set VIGO_PYTHON"
[ -x "$sandbox" ] || die "$sandbox is missing; macOS changed and nothing is sandboxed"
[ -f "$config" ] || die "$config is missing"

cd "$here"

if [ "$role" = "--check" ] || [ "$role" = "check" ]; then
    exec "$python" -m vigo --config "$config" --check
fi

mkdir -p "$state/native"
chmod 700 "$state" "$state/native" 2>/dev/null || true

case "$role" in
daemon)
    # A wildcard bind is the container's shape.  Native, the peer must be on
    # loopback or one named address, because Seatbelt pins the port and not
    # the interface.
    peer_host=$("$python" - "$config" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        print(json.load(handle).get("peerHost") or "127.0.0.1")
except Exception:
    print("")
PY
)
    case "$peer_host" in
    0.0.0.0|"::"|"[::]")
        die "a native install needs peerHost 127.0.0.1 or a tailnet address, not $peer_host"
        ;;
    esac

    # The launcher loads the read key into an agent.  The daemon talks to the
    # socket and never reads the private key, so a stolen daemon has no key.
    ssh_dir=$state/native/ssh
    sock=$state/native/ssh-agent.sock
    mkdir -p "$ssh_dir"
    chmod 700 "$ssh_dir"
    cp "$native/known_hosts" "$ssh_dir/known_hosts"
    [ -f "$home/.ssh/id_ed25519_read.pub" ] \
        || die "$home/.ssh/id_ed25519_read.pub is missing"
    cp "$home/.ssh/id_ed25519_read.pub" "$ssh_dir/id_ed25519_read.pub"
    cat > "$ssh_dir/config" <<EOF
Host github.com github-read github-write
    HostName github.com
    User git
    IdentityFile $ssh_dir/id_ed25519_read.pub
    IdentityAgent $sock
    IdentitiesOnly yes
    UserKnownHostsFile $ssh_dir/known_hosts
    StrictHostKeyChecking yes
    BatchMode yes
EOF

    # A macOS update that stops a deny from applying must not start quietly.
    # The selftest takes a few tenths of a second and runs no network command.
    VIGO_STATE_HOME=$state_root VIGO_AGENT_HOME=$agent_home VIGO_PROJECTS=$projects \
        "$native/selftest.sh" >/dev/null 2>&1 \
        || die "the sandbox no longer denies what it must; run deploy/native/selftest.sh"

    rm -f "$sock"
    /usr/bin/ssh-agent -D -a "$sock" >/dev/null 2>&1 &
    agent_pid=$!
    trap 'kill "$agent_pid" 2>/dev/null || true' EXIT INT TERM
    tries=0
    while [ ! -S "$sock" ] && [ "$tries" -lt 50 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
    if ! SSH_AUTH_SOCK=$sock /usr/bin/ssh-add --apple-use-keychain -q \
            "$home/.ssh/id_ed25519_read"; then
        say "the read key did not load; /vigo upgrade will fail until it does"
    fi

    # Vigo is small.  Five percent of the machine is more than it ever uses,
    # and the ceiling only lands when it bursts.
    "$python" -m vigo.cap --pid $$ --percent 5 --paused-percent 5 \
        --state "$state/state.json" --interval 1.0 &
    cap_pid=$!
    trap 'kill "$agent_pid" "$cap_pid" 2>/dev/null || true' EXIT INT TERM

    export VIGO_SUPERVISOR=exit
    export VIGO_CONFIG=$state/native/vigo.json
    export XDG_STATE_HOME=$state_root
    export GIT_CONFIG_GLOBAL=/dev/null
    export GIT_CONFIG_SYSTEM=/dev/null
    export GIT_SSH_COMMAND="/usr/bin/ssh -F $ssh_dir/config"
    export SSH_AUTH_SOCK=$sock
    export PYTHONDONTWRITEBYTECODE=1

    exec "$python" "$native/secrets.py" \
        --config "$config" --runtime "$state/native/vigo.json" -- \
        "$sandbox" \
        -D "CHECKOUT=$here" \
        -D "STATE=$state" \
        -D "SSH_DIR=$ssh_dir" \
        -D "TMPDIR=$tmpdir" \
        -D "SSH_AUTH_SOCK=$sock" \
        -f "$native/vigo.sb" \
        "$python" -m vigo
    ;;
agent)
    # The daemon calls this device at the URL in the settings, so that is the
    # address to bind.  A container published it on the same one.
    bind=${VIGO_OPENCODE_BIND:-$("$python" - "$config" <<'PY'
import json, sys
from urllib.parse import urlsplit
try:
    with open(sys.argv[1], encoding="utf-8") as handle:
        data = json.load(handle)
    name = data.get("device")
    for entry in data.get("devices", []):
        if entry.get("name") == name:
            print(urlsplit(entry.get("url", "")).hostname or "127.0.0.1")
            break
    else:
        print("127.0.0.1")
except Exception:
    print("127.0.0.1")
PY
)}
    password=$("$python" "$native/secrets.py" --config "$config" --value password)
    [ -n "$password" ] || die "the settings name no password for the agent"
    export HOME=$agent_home
    export OPENCODE_PASSWORD=$password
    export PYTHONDONTWRITEBYTECODE=1
    export GIT_CONFIG_GLOBAL=$agent_home/.gitconfig
    mkdir -p "$agent_home"
    chmod 700 "$agent_home"
    # The agent is the one that builds.  It gets 65% of the machine while Vigo
    # is running and 35% while paused, so a game keeps the rest.
    "$python" -m vigo.cap --pid $$ --percent 65 --paused-percent 35 \
        --state "$state/state.json" --interval 0.25 &
    cap_pid=$!
    trap 'kill "$cap_pid" 2>/dev/null || true' EXIT INT TERM
    exec "$sandbox" \
        -D "AGENT_HOME=$agent_home" \
        -D "PROJECTS=$projects" \
        -D "OPENCODE_DIR=$home/.opencode" \
        -D "TMPDIR=$tmpdir" \
        -D "HOME_DIR=$home" \
        -D "LOCAL_DIR=$home/.local" \
        -D "SHARE_DIR=$home/.local/share" \
        -f "$native/agent.sb" \
        "$opencode" serve --hostname "$bind" --port "$port"
    ;;
*)
    die "role '$role' is not daemon or agent"
    ;;
esac
