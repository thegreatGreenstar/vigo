#!/bin/sh
# Build and ad-hoc sign the two sandboxed launchers.
#
#   deploy/native/build.sh [output dir]
#
# No Developer ID and no provisioning profile are needed: the entitlement is in
# the ad-hoc signature and the kernel enforces it.  The bundle identifiers must
# stay stable, because each app's container is named after its identifier.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
home=${HOME:?}
agent_home=${VIGO_AGENT_HOME:-/Users/_vigo_agent}
out=${1:-$here/build}
cc=${CC:-/usr/bin/clang}

die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }
[ -x "$cc" ] || die "$cc is missing; the Command Line Tools are needed to sign the launchers"
[ -f "$here/launch.c" ] || die "$here/launch.c is missing"

rm -rf "$out"
for app in VigoDaemon VigoAgent; do
    mkdir -p "$out/$app.app/Contents/MacOS"
    cat > "$out/$app.app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.vigo.$(echo "$app" | tr 'A-Z' 'a-z' | sed 's/vigodaemon/daemon/;s/vigoagent/agent/')</string>
<key>CFBundleExecutable</key><string>launch</string>
<key>CFBundleName</key><string>$app</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSBackgroundOnly</key><true/>
<key>LSUIElement</key><true/>
</dict></plist>
EOF
    "$cc" -O2 -o "$out/$app.app/Contents/MacOS/launch" "$here/launch.c"
done

sed -e "s|@HOME@|$home|g" -e "s|@AGENT_HOME@|$agent_home|g" \
    "$here/daemon.entitlements.in" > "$out/daemon.entitlements"
sed -e "s|@HOME@|$home|g" -e "s|@AGENT_HOME@|$agent_home|g" \
    "$here/agent.entitlements.in" > "$out/agent.entitlements"

codesign --force --sign - --identifier com.vigo.daemon \
    --entitlements "$out/daemon.entitlements" "$out/VigoDaemon.app" >/dev/null
codesign --force --sign - --identifier com.vigo.agent \
    --entitlements "$out/agent.entitlements" "$out/VigoAgent.app" >/dev/null

for app in VigoDaemon VigoAgent; do
    codesign -d --entitlements :- "$out/$app.app" 2>/dev/null \
        | grep -q "com.apple.security.app-sandbox" \
        || die "$app was signed without the sandbox entitlement"
done
printf 'built and signed %s\n' "$out"
