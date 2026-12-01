#!/bin/sh
# Load the main ruleset, then Vigo's anchor, and enable pf.
#
#   /usr/local/libexec/vigo/pf.sh
#
# Run at boot by /Library/LaunchDaemons/com.vigo.pf.plist.  The anchor is also
# referenced from /etc/pf.conf, which install.sh appends once.
set -eu

[ -f /etc/pf.anchors/vigo ] || exit 0
/sbin/pfctl -f /etc/pf.conf
/sbin/pfctl -a vigo -f /etc/pf.anchors/vigo
/sbin/pfctl -E >/dev/null 2>&1 || true
