#!/bin/sh
# Remove the old pf egress and restore the stock ruleset.
#
#   sudo deploy/native/unpf.sh
#
# macOS turns iCloud Private Relay off while any custom pf ruleset exists, so
# this removes the vigo anchor, the reference in /etc/pf.conf, the boot job and
# the readiness flag.  It disables pf; a component that needs pf enables it
# again with its own reference.
set -eu

flag=/Users/Shared/vigo/pf-ready
anchor=/etc/pf.anchors/vigo
backup=/etc/pf.conf.vigo-backup
clean=/tmp/pf.conf.vigo-clean

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run this with sudo"

launchctl bootout system/dev.vigo.pf 2>/dev/null || true
mv /Library/LaunchDaemons/dev.vigo.pf.plist \
    /Library/LaunchDaemons/dev.vigo.pf.plist.off 2>/dev/null || true
rm -f "$flag"
rm -f "$anchor"
/sbin/pfctl -a vigo -F all 2>/dev/null || true

if [ -f "$backup" ]; then
    src=$backup
else
    src=/etc/pf.conf
fi
grep -v -e 'anchor "vigo"' -e 'load anchor "vigo"' \
    -e '^# Vigo: egress ceiling' "$src" > "$clean"
if ! /sbin/pfctl -nf "$clean" >/dev/null 2>&1; then
    printf '%s\n' \
        'scrub-anchor "com.apple/*"' \
        'anchor "com.apple/*"' \
        'load anchor "com.apple" from "/etc/pf.anchors/com.apple"' > "$clean"
fi
cp "$clean" /etc/pf.conf
chown root:wheel /etc/pf.conf
chmod 644 /etc/pf.conf

/sbin/pfctl -f /etc/pf.conf 2>/dev/null || true
/sbin/pfctl -d 2>/dev/null || true
killall -HUP nesessionmanager 2>/dev/null || true
killall -HUP networkserviceproxy 2>/dev/null || true

say "pf: $(/sbin/pfctl -s info 2>/dev/null | grep -m1 Status || echo unknown)"
say "vigo lines in pf.conf: $(grep -c vigo /etc/pf.conf 2>/dev/null || true)"
say "the stock ruleset is back and the vigo anchor is gone"
