#!/bin/sh
# Prove the service-user boundary.
#
#   sudo deploy/native/selftest.sh
#
# It runs as root only because it must become each service user.  Every check
# is a read, a write or a Keychain lookup as that user, and the owner's account
# is never touched.
set -u

owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
daemon_user=_vigo_daemon
agent_user=_vigo_agent
daemon_home=/Users/$daemon_user
agent_home=/Users/$agent_user
projects=${VIGO_PROJECTS:-$owner_home/Projects}

pass=0
fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }

as_daemon() { /usr/bin/sudo -n -u "$daemon_user" /bin/sh -c "$1"; }
as_agent() { /usr/bin/sudo -n -u "$agent_user" /bin/sh -c "$1"; }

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

[ "$(id -u)" = 0 ] || { printf 'vigo: run this with sudo\n' >&2; exit 2; }

echo "daemon ($daemon_user)"
allowed "reads its checkout" as_daemon "cat $daemon_home/vigo/README.md"
allowed "reads its settings" as_daemon "cat $daemon_home/.config/vigo/vigo.json"
allowed "writes its state" as_daemon \
    "echo x > $daemon_home/.local/state/.selftest && rm -f $daemon_home/.local/state/.selftest"
denied "cannot read the owner's ~/.ssh" as_daemon "cat $owner_home/.ssh/config"
denied "cannot read the agent home" as_daemon "cat $agent_home/.config/vigo/agent-password"
denied "cannot read the owner's Keychain" as_daemon \
    "test \"\$(/usr/bin/security find-generic-password -s vigo-token -w 2>/dev/null | wc -c)\" -gt 0"

echo "agent ($agent_user)"
allowed "reads a project" as_agent "ls $projects >/dev/null"
allowed "writes a project" as_agent \
    "echo x > $projects/.vigo-selftest && rm -f $projects/.vigo-selftest"
denied "cannot read the daemon token" as_agent "cat $daemon_home/.config/vigo/token"
denied "cannot read the owner's ~/.ssh" as_agent "cat $owner_home/.ssh/config"
denied "cannot write the owner's home" as_agent "echo x > $owner_home/.vigo-selftest"
denied "cannot read the owner's Keychain" as_agent \
    "test \"\$(/usr/bin/security find-generic-password -s vigo-token -w 2>/dev/null | wc -c)\" -gt 0"

echo "egress"
if /sbin/pfctl -s info >/dev/null 2>&1; then
    if /sbin/pfctl -a vigo -sr 2>/dev/null | grep -q "_vigo_agent"; then
        ok "pf anchor is loaded"
    else
        bad "pf anchor is missing"
    fi
else
    bad "pf is not enabled"
fi

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
