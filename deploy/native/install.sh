#!/bin/sh
# Install the App Sandbox launchers and both jobs.
#
#   sudo deploy/native/install.sh
#
# Run setup-agent-user.sh first if _vigo_agent does not exist.  This needs root
# only for /usr/local, /Library and the agent's password file.  The daemon
# stays the owner's process.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
uid=$(id -u "$owner")
apps=/usr/local/libexec/vigo
etc=/usr/local/etc/vigo
agent_user=_vigo_agent
agent_home=/Users/$agent_user
python=${VIGO_PYTHON:-/opt/homebrew/bin/python3.14}
config=$owner_home/.config/vigo/vigo.json
checkout=${VIGO_CHECKOUT:-$owner_home/.local/share/vigo/checkout}
build=${VIGO_BUILD:-/private/tmp/vigo-native-build}
dry=0
[ "${1:-}" = "--check" ] && dry=1

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run this with sudo"
id "$agent_user" >/dev/null 2>&1 || die "run setup-agent-user.sh --apply first"
[ -d "$checkout" ] || die "$checkout is missing"
[ -f "$config" ] || die "$config is missing"
[ -x "$python" ] || die "$python is missing"

say "owner:    $owner"
say "checkout: $checkout"
say "apps:     $apps"
if [ "$dry" -eq 1 ]; then
    say "dry run; nothing written"
    exit 0
fi

HOME=$owner_home VIGO_AGENT_HOME=$agent_home "$here/build.sh" "$build"

install -d -m 755 "$apps" "$etc"
rm -rf "$apps/VigoDaemon.app" "$apps/VigoAgent.app"
cp -R "$build/VigoDaemon.app" "$build/VigoAgent.app" "$apps/"
install -m 755 "$here/run.sh" "$apps/run.sh"
install -m 755 "$here/secrets.py" "$apps/secrets.py"
install -m 644 "$here/known_hosts" "$apps/known_hosts"
install -m 644 "$repo/vigo/cap.py" "$apps/cap.py"
say "installed the launchers in $apps"

# The agent's own settings: where to bind, which password, and where the
# owner's OpenCode lives.  Only _vigo_agent can read them.
install -d -m 750 -o "$agent_user" -g staff "$etc"
bind=$(/usr/bin/sudo -u "$owner" "$python" - "$config" <<'PY'
import json, sys
from urllib.parse import urlsplit
with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
name = data.get("device")
for entry in data.get("devices", []):
    if entry.get("name") == name:
        print(urlsplit(entry.get("url", "")).hostname or "127.0.0.1")
        break
else:
    print("127.0.0.1")
PY
)
# Written by the owner, never printed, then moved into the agent's file.
password_tmp=$owner_home/.local/state/vigo/.agent-password.$$
rm -f "$password_tmp"
/usr/bin/sudo -u "$owner" env PYTHONPATH="$repo" \
    "$python" "$here/secrets.py" --config "$config" \
    --write password --out "$password_tmp" >/dev/null
[ -s "$password_tmp" ] || die "the settings name no password for the agent"
install -m 600 -o "$agent_user" -g staff "$password_tmp" "$etc/agent-password"
rm -f "$password_tmp"
cat > "$etc/agent.json" <<EOF
{"bind": "$bind", "port": 4096, "ownerHome": "$owner_home",
 "passwordFile": "$etc/agent-password"}
EOF
chown "$agent_user":staff "$etc/agent.json"
chmod 600 "$etc/agent.json"
say "agent settings: $etc/agent.json (bind $bind)"

# The agent's OpenCode runs inside its app container, so seed the settings and
# the model credential there, owned by the agent.
container=$agent_home/Library/Containers/com.vigo.agent/Data
/usr/bin/sudo -u "$agent_user" mkdir -p \
    "$container/.config/opencode" "$container/.local/share/opencode" \
    "$container/.local/state" "$container/.cache"
if [ -f "$owner_home/.config/opencode/opencode.json" ]; then
    install -m 644 -o "$agent_user" -g staff \
        "$owner_home/.config/opencode/opencode.json" \
        "$container/.config/opencode/opencode.json"
fi
if [ -f "$owner_home/.local/share/opencode/auth.json" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.local/share/opencode/auth.json" \
        "$container/.local/share/opencode/auth.json"
fi
say "seeded the agent container"

for name in bot agent; do
    sed -e "s|__OWNER_HOME__|$owner_home|g" \
        "$here/dev.vigo.$name.plist.in" \
        > "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist"
    chown "$owner":staff "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist"
    chmod 644 "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist"
done
say "wrote both plists"

for name in bot agent; do
    launchctl bootout "gui/$uid/dev.vigo.$name" 2>/dev/null || true
    launchctl asuser "$uid" launchctl bootstrap "gui/$uid" \
        "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist" \
        || say "note: bootstrap dev.vigo.$name as $owner when it is convenient"
done
say "loaded both jobs"
say "check them with: sudo -u $owner vigo status"
