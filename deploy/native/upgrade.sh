#!/bin/sh
# Update the daemon's code with a key only root can read, verify the commit,
# then restart it.  A failed verification or a failed restart rolls back.
#
#   sudo /usr/local/libexec/vigo/upgrade.sh
#
# The daemon has no SSH key and no writable checkout, so a compromised daemon
# cannot change its own code or reach the forge.  This script is the only path
# to an update, and it is root's.
set -eu

[ "$(id -u)" = 0 ] || { printf 'vigo: run this with sudo\n' >&2; exit 2; }

checkout=/Users/_vigo_daemon/vigo
etc=/usr/local/etc/vigo
hooks=$etc/empty-hooks
signers=$etc/allowed_signers

die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ -d "$checkout/.git" ] || die "$checkout is missing"
[ -r "$etc/update_key" ] || die "$etc/update_key is missing"
[ -r "$signers" ] || die "$signers is missing, so an update cannot be verified"
[ -d "$hooks" ] || die "$hooks is missing"

writable() {
    /usr/bin/chflags -R nouchg "$checkout" 2>/dev/null || true
    /usr/bin/chmod -R u+w "$checkout"
}

old=$(/usr/bin/git -C "$checkout" rev-parse HEAD)
writable

GIT_SSH_COMMAND="/usr/bin/ssh -F $etc/ssh_config" \
    /usr/bin/git -C "$checkout" \
    -c "safe.directory=$checkout" \
    -c "core.hooksPath=$hooks" \
    -c core.fsmonitor=false \
    pull --ff-only

new=$(/usr/bin/git -C "$checkout" rev-parse HEAD)

if [ "$new" = "$old" ]; then
    /usr/bin/git -C "$checkout" -c "core.hooksPath=$hooks" clean -fdx
    /usr/bin/chown -R _vigo_daemon:staff "$checkout"
    /usr/bin/chmod -R a-w "$checkout"
    printf 'vigo: already current at %s\n' "$new"
    exit 0
fi

if ! /usr/bin/git -C "$checkout" \
        -c gpg.format=ssh \
        -c "gpg.ssh.allowedSignersFile=$signers" \
        verify-commit "$new"; then
    writable
    /usr/bin/git -C "$checkout" reset --hard "$old"
    /usr/bin/git -C "$checkout" -c "core.hooksPath=$hooks" clean -fdx
    /usr/bin/chown -R _vigo_daemon:staff "$checkout"
    /usr/bin/chmod -R a-w "$checkout"
    die "the update at $new is not signed by an allowed key; rolled back to $old"
fi

/usr/bin/git -C "$checkout" -c "core.hooksPath=$hooks" clean -fdx
/usr/bin/chown -R _vigo_daemon:staff "$checkout"
/usr/bin/chmod -R a-w "$checkout"

if ! /usr/bin/launchctl kickstart -k system/dev.vigo.bot; then
    writable
    /usr/bin/git -C "$checkout" reset --hard "$old"
    /usr/bin/git -C "$checkout" -c "core.hooksPath=$hooks" clean -fdx
    /usr/bin/chown -R _vigo_daemon:staff "$checkout"
    /usr/bin/chmod -R a-w "$checkout"
    /usr/bin/launchctl kickstart -k system/dev.vigo.bot || true
    die "the new code did not start; rolled back to $old"
fi

printf 'vigo: updated %s -> %s and restarted\n' "$old" "$new"
