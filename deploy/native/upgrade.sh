#!/bin/sh
# Update the daemon's code with a key only root can read, then restart it.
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
[ -d "$checkout/.git" ] || { printf 'vigo: %s is missing\n' "$checkout" >&2; exit 2; }
[ -r "$etc/update_key" ] || { printf 'vigo: %s/update_key is missing\n' "$etc" >&2; exit 2; }

/usr/bin/chflags -R nouchg "$checkout" 2>/dev/null || true
GIT_SSH_COMMAND="/usr/bin/ssh -F $etc/ssh_config" \
    /usr/bin/git -C "$checkout" -c "safe.directory=$checkout" pull --ff-only

chown -R _vigo_daemon:staff "$checkout"
chmod -R a-w "$checkout"
/usr/bin/launchctl kickstart -k system/dev.vigo.bot
printf 'vigo: updated and restarted\n'
