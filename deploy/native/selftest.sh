#!/bin/sh
# Prove App Sandbox still denies what it must.
#
#   deploy/native/selftest.sh
#
# It runs no network command and starts nothing.  The agent's uid check is done
# by install.sh, which is the only step that runs as root.
set -u

apps=${VIGO_APPS:-/usr/local/libexec/vigo}
home=${HOME:?}
checkout=${VIGO_CHECKOUT:-$home/.local/share/vigo/checkout}
state_root=${VIGO_STATE_HOME:-${XDG_STATE_HOME:-$home/.local/state}}
state=$state_root/vigo
config=$home/.config/vigo/vigo.json
projects=${VIGO_PROJECTS:-$home/Projects}
daemon=$apps/VigoDaemon.app/Contents/MacOS/launch
agent=$apps/VigoAgent.app/Contents/MacOS/launch

pass=0
fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }

allowed() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label (refused)"; fi
}

denied() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then bad "$label (allowed)"; else ok "$label"; fi
}

[ -x "$daemon" ] || { printf 'vigo: %s is missing; run install.sh\n' "$daemon" >&2; exit 2; }
[ -x "$agent" ] || { printf 'vigo: %s is missing; run install.sh\n' "$agent" >&2; exit 2; }

echo "daemon"
allowed "reads the checkout" "$daemon" /bin/cat "$checkout/README.md"
allowed "reads the settings" "$daemon" /bin/cat "$config"
allowed "writes its state" "$daemon" /bin/sh -c \
    "echo x > \"$state/.selftest\" && rm -f \"$state/.selftest\""
denied "cannot read ~/.ssh" "$daemon" /bin/cat "$home/.ssh/config"
denied "cannot read ~/Documents" "$daemon" /bin/cat "$home/Documents"
denied "cannot write the home" "$daemon" /bin/sh -c \
    "echo x > \"$home/.vigo-selftest\""

echo "agent"
mkdir -p "$home/Library/Containers/com.vigo.daemon/Data"
printf 'secret\n' > "$home/Library/Containers/com.vigo.daemon/Data/secret"
printf 'x\n' > "$projects/.vigo-selftest-read" 2>/dev/null || true
allowed "reads a project" "$agent" /bin/cat "$projects/.vigo-selftest-read"
rm -f "$projects/.vigo-selftest-read"
allowed "writes a project" "$agent" /bin/sh -c \
    "echo x > \"$projects/.vigo-selftest\" && rm -f \"$projects/.vigo-selftest\""
denied "cannot read ~/.ssh" "$agent" /bin/cat "$home/.ssh/config"
denied "cannot read the settings" "$agent" /bin/cat "$config"
denied "cannot read the daemon container" "$agent" /bin/cat \
    "$home/Library/Containers/com.vigo.daemon/Data/secret"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
