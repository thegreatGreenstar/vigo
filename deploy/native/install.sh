#!/bin/sh
# Fill the two service homes and load both jobs.
#
#   sudo deploy/native/install.sh
#
# Run setup-users.sh --apply first.  This needs root to write /usr/local, to
# own the service homes, and to read the owner's Keychain through the owner's
# own account.  Neither service ever reads a secret as the owner.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
uid=$(id -u "$owner")
daemon_user=_vigo_daemon
agent_user=_vigo_agent
daemon_home=/Users/$daemon_user
agent_home=/Users/$agent_user
apps=/usr/local/libexec/vigo
python=${VIGO_PYTHON:-/opt/homebrew/bin/python3.14}
source_config=$owner_home/.config/vigo/vigo.json
owner_checkout=${VIGO_CHECKOUT:-$owner_home/.local/share/vigo/checkout}
dry=0
[ "${1:-}" = "--check" ] && dry=1

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run this with sudo"
for user in "$daemon_user" "$agent_user"; do
    id "$user" >/dev/null 2>&1 || die "run setup-users.sh --apply first ($user is missing)"
done
[ -d "$owner_checkout" ] || die "$owner_checkout is missing"
[ -f "$source_config" ] || die "$source_config is missing"
[ -x "$python" ] || die "$python is missing"

say "owner:  $owner"
say "daemon: $daemon_user ($daemon_home)"
say "agent:  $agent_user ($agent_home)"
if [ "$dry" -eq 1 ]; then
    say "dry run; nothing written"
    exit 0
fi

install -d -m 755 "$apps"
install -m 755 "$here/run.sh" "$apps/run.sh"
install -m 755 "$here/secrets.py" "$apps/secrets.py"
install -m 755 "$here/selftest.sh" "$apps/selftest.sh"
install -m 644 "$here/known_hosts" "$apps/known_hosts"
install -m 644 "$repo/vigo/cap.py" "$apps/cap.py"
say "installed the wrappers in $apps"

# --- the daemon -------------------------------------------------------------
install -d -m 700 -o "$daemon_user" -g staff "$daemon_home/vigo"
cp -R "$owner_checkout/." "$daemon_home/vigo/"
chown -R "$daemon_user":staff "$daemon_home/vigo"
install -d -m 700 -o "$daemon_user" -g staff \
    "$daemon_home/.config/vigo" "$daemon_home/.local/state" "$daemon_home/.ssh"

if [ "${VIGO_REUSE_CONTAINER_KEY:-0}" = 1 ] \
        && [ -f "$owner_home/.ssh/vigo_container_ed25519" ]; then
    install -m 600 -o "$daemon_user" -g staff \
        "$owner_home/.ssh/vigo_container_ed25519" "$daemon_home/.ssh/vigo_ed25519"
    [ -f "$owner_home/.ssh/vigo_container_ed25519.pub" ] && install -m 644 \
        -o "$daemon_user" -g staff "$owner_home/.ssh/vigo_container_ed25519.pub" \
        "$daemon_home/.ssh/vigo_ed25519.pub"
    say "daemon key: reused the container key"
else
    if [ ! -f "$daemon_home/.ssh/vigo_ed25519" ]; then
        /usr/bin/sudo -u "$daemon_user" /usr/bin/ssh-keygen -q -t ed25519 -N "" \
            -C "vigo-daemon@$(hostname)" -f "$daemon_home/.ssh/vigo_ed25519"
    fi
    chown "$daemon_user":staff "$daemon_home/.ssh/vigo_ed25519"*
    chmod 600 "$daemon_home/.ssh/vigo_ed25519"
    say "daemon public key, add it to VIGO-VI:"
    cat "$daemon_home/.ssh/vigo_ed25519.pub"
fi

tmp=$owner_home/.local/state/vigo/.native.$$
rm -rf "$tmp"
install -d -m 700 -o "$owner" -g staff "$tmp"
for secret in token password peerPassword; do
    out=$tmp/$secret
    /usr/bin/sudo -u "$owner" env PYTHONPATH="$repo" \
        "$python" "$here/secrets.py" --config "$source_config" \
        --write "$secret" --out "$out" >/dev/null 2>&1 || continue
    install -m 600 -o "$daemon_user" -g staff "$out" \
        "$daemon_home/.config/vigo/$(echo "$secret" | sed 's/peerPassword/peer-password/')"
done
[ -f "$daemon_home/.config/vigo/token" ] || die "the settings name no token"
[ -f "$daemon_home/.config/vigo/password" ] || die "the settings name no password"
say "daemon secrets written, 0600, owned by $daemon_user"

/usr/bin/sudo -u "$owner" "$python" - "$source_config" \
    "$daemon_home/.config/vigo/vigo.json" "$daemon_home/.config/vigo" <<'PY'
import json, sys
source, target, secrets = sys.argv[1:4]
with open(source, encoding="utf-8") as handle:
    data = json.load(handle)
for key in ("token", "tokenFile", "tokenCommand"):
    data.pop(key, None)
for key in ("password", "passwordFile", "passwordCommand"):
    data.pop(key, None)
for key in ("peerPassword", "peerPasswordFile", "peerPasswordCommand"):
    data.pop(key, None)
data["tokenFile"] = f"{secrets}/token"
data["passwordFile"] = f"{secrets}/password"
if __import__("os").path.exists(f"{secrets}/peer-password"):
    data["peerPasswordFile"] = f"{secrets}/peer-password"
for index, device in enumerate(data.get("devices", [])):
    if any(k in device for k in ("passwordCommand", "passwordFile")):
        raise SystemExit(
            f"vigo: devices[{index}] uses a password command or file; "
            "a native install needs a plain password for each peer"
        )
with open(target, "w", encoding="utf-8") as handle:
    json.dump(data, handle, indent=2)
PY
install -m 600 -o "$daemon_user" -g staff "$tmp/vigo.json" \
    "$daemon_home/.config/vigo/vigo.json"
rm -rf "$tmp"
say "daemon settings rewritten to files it owns"

# --- the agent --------------------------------------------------------------
install -d -m 700 -o "$agent_user" -g staff \
    "$agent_home/.config/vigo" "$agent_home/.config/opencode" \
    "$agent_home/.config/gh" "$agent_home/.local/share/opencode" \
    "$agent_home/.local/state" "$agent_home/.cache"

tmp=$owner_home/.local/state/vigo/.native-agent.$$
rm -rf "$tmp"
install -d -m 700 -o "$owner" -g staff "$tmp"
/usr/bin/sudo -u "$owner" env PYTHONPATH="$repo" \
    "$python" "$here/secrets.py" --config "$source_config" \
    --write password --out "$tmp/password" >/dev/null
install -m 600 -o "$agent_user" -g staff "$tmp/password" \
    "$agent_home/.config/vigo/agent-password"
rm -rf "$tmp"

bind=$(/usr/bin/sudo -u "$owner" "$python" - "$source_config" <<'PY'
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
cat > "$agent_home/.config/vigo/agent.json" <<EOF
{"bind": "$bind", "port": 4096, "ownerHome": "$owner_home"}
EOF
chown "$agent_user":staff "$agent_home/.config/vigo/agent.json"
chmod 600 "$agent_home/.config/vigo/agent.json"

if [ -f "$owner_home/.config/opencode/opencode.json" ]; then
    install -m 644 -o "$agent_user" -g staff \
        "$owner_home/.config/opencode/opencode.json" \
        "$agent_home/.config/opencode/opencode.json"
fi
if [ -f "$owner_home/.config/vigo/agent-auth.json" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.config/vigo/agent-auth.json" \
        "$agent_home/.local/share/opencode/auth.json"
    say "agent model credential: its own file"
elif [ -f "$owner_home/.local/share/opencode/auth.json" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.local/share/opencode/auth.json" \
        "$agent_home/.local/share/opencode/auth.json"
    say "agent model credential seeded from the owner; a separate key is better"
fi
if [ -f "$owner_home/.config/vigo/agent-gh-token" ]; then
    agent_token=$(cat "$owner_home/.config/vigo/agent-gh-token")
    cat > "$agent_home/.config/gh/hosts.yml" <<EOF
github.com:
    oauth_token: $agent_token
    user: VIGO-VI
    git_protocol: ssh
EOF
    chown "$agent_user":staff "$agent_home/.config/gh/hosts.yml"
    chmod 600 "$agent_home/.config/gh/hosts.yml"
    say "agent gh credential: its own token"
elif [ -f "$owner_home/.config/gh/hosts.yml" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.config/gh/hosts.yml" "$agent_home/.config/gh/hosts.yml"
    say "agent gh credential seeded from the owner; a separate token is better"
fi
install -d -m 700 -o "$agent_user" -g staff "$agent_home/.ssh"
install -m 644 -o "$agent_user" -g staff "$here/known_hosts" "$agent_home/.ssh/known_hosts"
if [ "${VIGO_REUSE_CONTAINER_KEY:-0}" = 1 ] \
        && [ -f "$owner_home/.ssh/vigo_container_ed25519" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.ssh/vigo_container_ed25519" "$agent_home/.ssh/vigo_ed25519"
    [ -f "$owner_home/.ssh/vigo_container_ed25519.pub" ] && install -m 644 \
        -o "$agent_user" -g staff "$owner_home/.ssh/vigo_container_ed25519.pub" \
        "$agent_home/.ssh/vigo_ed25519.pub"
    say "agent key: reused the container key"
else
    if [ ! -f "$agent_home/.ssh/vigo_ed25519" ]; then
        /usr/bin/sudo -u "$agent_user" /usr/bin/ssh-keygen -q -t ed25519 -N "" \
            -C "vigo-agent@$(hostname)" -f "$agent_home/.ssh/vigo_ed25519"
    fi
    chown "$agent_user":staff "$agent_home/.ssh/vigo_ed25519"*
    chmod 600 "$agent_home/.ssh/vigo_ed25519"
    say "agent public key, add it to VIGO-VI:"
    cat "$agent_home/.ssh/vigo_ed25519.pub"
fi
if [ -f "$agent_home/.ssh/vigo_ed25519" ]; then
    cat > "$agent_home/.ssh/config" <<SSH
Host github.com github-read github-write
    HostName github.com
    User git
    IdentityFile ~/.ssh/vigo_ed25519
    IdentitiesOnly yes
    UserKnownHostsFile ~/.ssh/known_hosts
    StrictHostKeyChecking yes
    BatchMode yes
SSH
    chown "$agent_user":staff "$agent_home/.ssh/config"
    chmod 600 "$agent_home/.ssh/config"
    say "agent git key seeded from the container key; a separate key is better"
fi
say "agent home filled (bind $bind)"

# --- the jobs ---------------------------------------------------------------
for name in bot agent; do
    sed -e "s|__OWNER_HOME__|$owner_home|g" \
        "$here/dev.vigo.$name.plist.in" \
        > "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist"
    chown "$owner":staff "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist"
    chmod 644 "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist"
done

for name in bot agent; do
    launchctl bootout "gui/$uid/dev.vigo.$name" 2>/dev/null || true
    launchctl asuser "$uid" launchctl bootstrap "gui/$uid" \
        "$owner_home/Library/LaunchAgents/dev.vigo.$name.plist" \
        || say "note: bootstrap dev.vigo.$name as $owner when convenient"
done
say "loaded both jobs"

# --- the egress ceiling -----------------------------------------------------
install -m 755 "$here/pf.sh" "$apps/pf.sh"
install -d -m 755 /etc/pf.anchors
install -m 644 "$here/pf-vigo.conf" /etc/pf.anchors/vigo
if ! grep -q 'anchor "vigo"' /etc/pf.conf; then
    cp /etc/pf.conf /etc/pf.conf.vigo-backup
    {
        printf '\n# Vigo: egress ceiling for the two service users.\n'
        printf 'anchor "vigo"\n'
        printf 'load anchor "vigo" from "/etc/pf.anchors/vigo"\n'
    } >> /etc/pf.conf
    say "pf.conf: anchor added, backup at /etc/pf.conf.vigo-backup"
fi
install -d -m 755 /Library/Logs/Vigo
install -m 644 "$here/com.vigo.pf.plist.in" /Library/LaunchDaemons/com.vigo.pf.plist
launchctl bootout system/com.vigo.pf 2>/dev/null || true
launchctl bootstrap system /Library/LaunchDaemons/com.vigo.pf.plist \
    || say "note: the pf reload daemon did not load"
/sbin/pfctl -f /etc/pf.conf
/sbin/pfctl -a vigo -f /etc/pf.anchors/vigo
/sbin/pfctl -E >/dev/null 2>&1 || true
say "egress ceiling loaded: agent 22/443/53, daemon 22/443/4096/4098/53"

say "prove the boundary with: sudo $apps/selftest.sh"
