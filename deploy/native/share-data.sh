#!/bin/sh
# Copy the ScarletNX keys and data into the shared read-only roots.
#
#   sudo deploy/native/share-data.sh
#
# The agent reads the copies through ~/.switch and
# ~/.local/share/scarletnx.  It never sees the owner's live files, and it
# cannot write the copies.  Run this again when the data changes.
set -eu

owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
shared=/Users/Shared/vigo
switch_src=$owner_home/.switch
if [ -d "$owner_home/Library/Application Support/scarletnx" ]; then
    data_src=$owner_home/Library/Application Support/scarletnx
else
    data_src=$owner_home/.local/share/scarletnx
fi
switch_dst=$shared/switch
data_dst=$shared/scarletnx
group=vigoagent

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run this with sudo"
[ -d "$switch_dst" ] || die "$switch_dst is missing; run setup-users.sh --apply"
[ -d "$data_dst" ] || die "$data_dst is missing; run setup-users.sh --apply"

if [ -d "$switch_src" ]; then
    for key in prod.keys title.keys; do
        if [ -f "$switch_src/$key" ]; then
            install -m 640 -o "$owner" -g "$group" \
                "$switch_src/$key" "$switch_dst/$key"
            say "copied $key read-only for the agent"
        fi
    done
else
    say "note: $switch_src is missing, so no keys were copied"
fi

if [ -d "$data_src" ]; then
    /usr/bin/rsync -a --delete "$data_src/" "$data_dst/"
    chown -R "$owner":"$group" "$data_dst"
    chmod -R g+rX,o-rwx "$data_dst"
    chmod -R g-w "$data_dst"
    say "mirrored $data_src to $data_dst read-only for the agent"
else
    say "note: $data_src is missing, so no ScarletNX data was copied"
fi

say "the agent reads the copies at $switch_dst and $data_dst"
