#!/bin/sh
# Prove the profiles still deny what they are supposed to deny.
#
#   deploy/native/selftest.sh
#
# It runs no network command and starts nothing.  A profile that stops applying
# a rule fails here, which is what turns a silent change in a macOS release into
# a refusal instead of a quiet hole.  run.sh runs the same checks at start.
set -u

here=$(cd "$(dirname "$0")/../.." && pwd)
native=$here/deploy/native
home=${HOME:?}
state_root=${VIGO_STATE_HOME:-${XDG_STATE_HOME:-$home/.local/state}}
state=$state_root/vigo
projects=${VIGO_PROJECTS:-$home/Projects}
tmpdir=$(cd "${TMPDIR:-/tmp}" && pwd -P)
sandbox=/usr/bin/sandbox-exec
ssh_dir=$state/native/ssh

pass=0
fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }

daemon_profile() {
    "$sandbox" -D "CHECKOUT=$here" -D "STATE=$state" -D "SSH_DIR=$ssh_dir" \
        -D "TMPDIR=$tmpdir" -D "SSH_AUTH_SOCK=$state/native/ssh-agent.sock" \
        -f "$native/vigo.sb" "$@"
}

agent_profile() {
    "$sandbox" -D "AGENT_HOME=${VIGO_AGENT_HOME:-$home/.local/share/vigo-agent}" \
        -D "PROJECTS=$projects" -D "OPENCODE_DIR=$home/.opencode" \
        -D "TMPDIR=$tmpdir" -D "HOME_DIR=$home" -D "LOCAL_DIR=$home/.local" \
        -D "SHARE_DIR=$home/.local/share" \
        -f "$native/agent.sb" "$@"
}

denied() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then
        bad "$label (it was allowed)"
    else
        ok "$label"
    fi
}

allowed() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then
        ok "$label"
    else
        bad "$label (it was refused)"
    fi
}

work=$tmpdir/vigo-selftest.$$
mkdir -p "$work"

echo "daemon"
allowed "reads the checkout" daemon_profile /bin/cat "$here/README.md"
denied "cannot read ~/.ssh/id_ed25519_read" daemon_profile /bin/cat "$home/.ssh/id_ed25519_read"
denied "cannot read the settings" daemon_profile /bin/cat "$home/.config/vigo/vigo.json"
denied "cannot read ~/Documents" daemon_profile /bin/cat "$home/Documents"
denied "cannot start security" daemon_profile /usr/bin/security list-keychains
denied "cannot start launchctl" daemon_profile /bin/launchctl list
denied "cannot write a LaunchAgent" daemon_profile /bin/sh -c \
    "echo x > \"$home/Library/LaunchAgents/vigo-selftest.plist\""
allowed "writes its state" daemon_profile /bin/sh -c "echo x > \"$state/.selftest\" && rm -f \"$state/.selftest\""
denied "cannot write outside its trees" daemon_profile /bin/sh -c "echo x > \"$home/.vigo-selftest-outside\""

echo "agent"
printf 'outside\n' > "$work/secret"
ln -s "$home/.ssh/id_ed25519_read" "$work/link" 2>/dev/null || true
allowed "writes a project file" agent_profile /bin/sh -c "echo x > \"$work/project\""
denied "cannot read ~/.ssh/id_ed25519_read" agent_profile /bin/cat "$home/.ssh/id_ed25519_read"
denied "cannot read it through a symlink" agent_profile /bin/cat "$work/link"
denied "cannot read the settings" agent_profile /bin/cat "$home/.config/vigo/vigo.json"
denied "cannot read the daemon state" agent_profile /bin/cat "$state/state.json"
denied "cannot start security" agent_profile /usr/bin/security list-keychains
mkdir -p "$work/repo/.git/hooks"
denied "cannot write .git/hooks" agent_profile /bin/sh -c "echo x > \"$work/repo/.git/hooks/pre-commit\""
denied "cannot write .git/config" agent_profile /bin/sh -c "echo x > \"$work/repo/.git/config\""

rm -r "$work" 2>/dev/null || true

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
