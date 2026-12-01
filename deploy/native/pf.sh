#!/bin/sh
# Load the main ruleset, then Vigo's anchor, and enable pf.
#
#   /usr/local/libexec/vigo/pf.sh
#
# Run at boot by /Library/LaunchDaemons/dev.vigo.pf.plist.  The anchor is also
# referenced from /etc/pf.conf, which install.sh appends once.
#
# The services refuse to start without /Users/Shared/vigo/pf-ready, so a
# failure here stops Vigo instead of leaving it unfiltered.
set -eu

flag=/Users/Shared/vigo/pf-ready
rm -f "$flag"

[ -f /etc/pf.anchors/vigo ] || {
    printf 'vigo: /etc/pf.anchors/vigo is missing\n' >&2
    exit 1
}
grep -q 'anchor "vigo"' /etc/pf.conf || {
    printf 'vigo: /etc/pf.conf does not reference the vigo anchor\n' >&2
    exit 1
}

/sbin/pfctl -f /etc/pf.conf
/sbin/pfctl -a vigo -f /etc/pf.anchors/vigo
/sbin/pfctl -E >/dev/null

if ! /sbin/pfctl -s References 2>/dev/null | grep -Eq 'References[[:space:]]*:[[:space:]]*[1-9]'; then
    printf 'vigo: pf is loaded but not enabled\n' >&2
    exit 1
fi

install -d -m 755 /Users/Shared/vigo
boot=$(/usr/sbin/sysctl -n kern.boottime | sed -E 's/.*sec = ([0-9]+).*/\1/')
printf '%s\n' "$boot" > "$flag"
chmod 644 "$flag"
printf 'vigo: pf anchor loaded and enabled\n'
