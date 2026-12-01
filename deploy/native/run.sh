#!/bin/sh
# Run one half of Vigo, under App Sandbox.
#
#   run.sh daemon   the daemon, as the owner
#   run.sh agent    the agent, as _vigo_agent
#
# App Sandbox is Apple's maintained sandbox, applied from the signature of the
# bundle's launcher.  The agent also runs as a dedicated uid, so `security`
# cannot read the owner's login Keychain and a job it starts belongs to the
# agent, not the owner.  Both primitives ship with macOS and get its security
# updates.
#
# This script itself runs outside the sandbox: it reads the Keychain, starts
# the ssh-agent and writes the SSH client config, then execs the signed
# launcher, which applies the sandbox before the real program starts.
set -eu

role=${1:-daemon}
apps=${VIGO_APPS:-/usr/local/libexec/vigo}
python=${VIGO_PYTHON:-/opt/homebrew/bin/python3.14}
state_root=${VIGO_STATE_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}}
state=$state_root/vigo
pause_flag=${VIGO_PAUSE_FLAG:-/Users/Shared/vigo/paused}
tmpdir=$(cd "${TMPDIR:-/tmp}" && pwd -P)

say() { printf 'vigo: %s\n' "$*" >&2; }
die() { say "$*"; exit 2; }

[ -x "$apps/VigoDaemon.app/Contents/MacOS/launch" ] \
    || die "$apps/VigoDaemon.app is missing; run deploy/native/install.sh"
[ -x "$python" ] || die "$python is not executable"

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

case "$role" in
daemon)
    home=${HOME:?}
    checkout=${VIGO_CHECKOUT:-$home/.local/share/vigo/checkout}
    config=${VIGO_CONFIG:-$home/.config/vigo/vigo.json}
    [ -d "$checkout" ] || die "$checkout is missing"
    [ -f "$config" ] || die "$config is missing"

    peer_host=$(json_value "$config" peerHost 2>/dev/null || printf '127.0.0.1')
    case "$peer_host" in
    0.0.0.0|"::"|"[::]")
        die "a native install needs peerHost 127.0.0.1 or a tailnet address, not $peer_host"
        ;;
    esac

    ssh_dir=$state/native/ssh
    sock=$state/native/ssh-agent.sock
    mkdir -p "$ssh_dir"
    chmod 700 "$state" "$state/native" "$ssh_dir" 2>/dev/null || true
    cp "$apps/known_hosts" "$ssh_dir/known_hosts"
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

    rm -f "$sock"
    /usr/bin/ssh-agent -D -a "$sock" >/dev/null 2>&1 &
    agent_pid=$!
    tries=0
    while [ ! -S "$sock" ] && [ "$tries" -lt 50 ]; do
        sleep 0.1
        tries=$((tries + 1))
    done
    if ! SSH_AUTH_SOCK=$sock /usr/bin/ssh-add --apple-use-keychain -q \
            "$home/.ssh/id_ed25519_read"; then
        say "the read key did not load; /vigo upgrade will fail until it does"
    fi

    # Vigo is small.  Five percent of the machine is more than it ever uses.
    "$python" "$apps/cap.py" --pid $$ --percent 5 --paused-percent 5 \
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
    export PYTHONPATH=$checkout
    export PYTHONDONTWRITEBYTECODE=1

    # The Keychain is read here, outside the sandbox, and the values cross on
    # descriptors for unlinked files.  The daemon has no Keychain access and no
    # path for a hardlink to find.
    exec "$python" "$apps/secrets.py" \
        --config "$config" --runtime "$state/native/vigo.json" -- \
        "$apps/VigoDaemon.app/Contents/MacOS/launch" "$python" -m vigo
    ;;
agent)
    agent_etc=${VIGO_AGENT_ETC:-/usr/local/etc/vigo}
    agent_json=$agent_etc/agent.json
    [ -f "$agent_json" ] || die "$agent_json is missing; run deploy/native/install.sh"
    bind=$(json_value "$agent_json" bind) || die "$agent_json has no 'bind'"
    port=$(json_value "$agent_json" port) || port=4096
    owner_home=$(json_value "$agent_json" ownerHome) || die "$agent_json has no 'ownerHome'"
    password_file=$(json_value "$agent_json" passwordFile) || die "$agent_json has no 'passwordFile'"
    [ -r "$password_file" ] || die "$password_file is not readable"
    password=$(cat "$password_file")
    [ -n "$password" ] || die "$password_file is empty"

    export HOME=${HOME:-/Users/_vigo_agent}
    export OPENCODE_PASSWORD=$password
    export PYTHONDONTWRITEBYTECODE=1

    "$python" "$apps/cap.py" --pid $$ --percent 65 --paused-percent 35 \
        --flag "$pause_flag" --interval 0.25 &
    cap_pid=$!
    trap 'kill "$cap_pid" 2>/dev/null || true' EXIT INT TERM

    exec "$apps/VigoAgent.app/Contents/MacOS/launch" \
        "$owner_home/.opencode/bin/opencode" serve \
        --hostname "$bind" --port "$port"
    ;;
*)
    die "role '$role' is not daemon or agent"
    ;;
esac
