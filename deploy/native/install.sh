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
[ -d /Users/Shared/vigo/projects ] \
    || die "/Users/Shared/vigo/projects is missing; run setup-users.sh --apply --move-projects"
[ -d /Users/Shared/vigo/cache ] \
    || die "/Users/Shared/vigo/cache is missing; run setup-users.sh --apply"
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
install -m 755 "$here/upgrade.sh" "$apps/upgrade.sh"
install -m 755 "$here/share-data.sh" "$apps/share-data.sh"
install -m 755 "$here/secrets.py" "$apps/secrets.py"
install -m 755 "$here/selftest.sh" "$apps/selftest.sh"
install -m 644 "$here/known_hosts" "$apps/known_hosts"
install -m 644 "$repo/vigo/cap.py" "$apps/cap.py"
if [ -x "$owner_home/.opencode/bin/opencode" ]; then
    install -m 755 "$owner_home/.opencode/bin/opencode" "$apps/opencode"
else
    say "note: no opencode binary to copy; the agent will not start"
fi
say "installed the wrappers in $apps"

# --- the daemon -------------------------------------------------------------
install -d -m 700 -o "$daemon_user" -g staff "$daemon_home/vigo"
cp -R "$owner_checkout/." "$daemon_home/vigo/"
chown -R "$daemon_user":staff "$daemon_home/vigo"
chmod -R a-w "$daemon_home/vigo"
install -d -m 700 -o "$daemon_user" -g staff \
    "$daemon_home/.config/vigo" "$daemon_home/.local/state" "$daemon_home/tmp"

# The daemon does not update itself, so it has no key and no writable code.
install -d -m 755 -o root -g wheel /usr/local/etc/vigo "$etc/empty-hooks"
if [ -f "$owner_home/.config/git/allowed_signers" ]; then
    install -m 600 -o root -g wheel \
        "$owner_home/.config/git/allowed_signers" "$etc/allowed_signers"
    say "updater allowed signers: copied from the owner"
else
    say "note: no ~/.config/git/allowed_signers; the updater will refuse until it exists"
fi
if [ ! -f /usr/local/etc/vigo/update_key ]; then
    /usr/bin/ssh-keygen -q -t ed25519 -N "" -C "vigo-updater@$(hostname)" \
        -f /usr/local/etc/vigo/update_key
fi
chmod 600 /usr/local/etc/vigo/update_key
install -m 644 "$here/known_hosts" /usr/local/etc/vigo/known_hosts
cat > /usr/local/etc/vigo/ssh_config <<SSH
Host github.com github-read github-write
    HostName github.com
    User git
    IdentityFile /usr/local/etc/vigo/update_key
    IdentitiesOnly yes
    UserKnownHostsFile /usr/local/etc/vigo/known_hosts
    StrictHostKeyChecking yes
    BatchMode yes
SSH
chmod 600 /usr/local/etc/vigo/ssh_config
say "updater public key, add it read-only to VIGO-VI:"
cat /usr/local/etc/vigo/update_key.pub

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
import json, os, sys
source, target, secrets = sys.argv[1:4]
with open(source, encoding="utf-8") as handle:
    data = json.load(handle)
root = os.path.realpath("/Users/Shared/vigo/projects")
name = data.get("device")
for entry in data.get("devices", []):
    if entry.get("name") == name:
        directory = os.path.realpath(entry.get("directory", ""))
        if directory != root and not directory.startswith(root + os.sep):
            raise SystemExit(
                f"vigo: {name!r} directory {entry.get('directory')!r} "
                f"is not under {root}"
            )
        entry["directory"] = directory
        break
else:
    raise SystemExit(f"vigo: the device {name!r} is not in devices")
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
    if "passwordFile" in device:
        path = device.pop("passwordFile")
        if not os.path.isabs(path):
            path = os.path.join(os.path.dirname(source), path)
        try:
            with open(path, encoding="utf-8") as handle:
                device["password"] = handle.read().strip()
        except OSError as error:
            raise SystemExit(
                f"vigo: devices[{index}] password file {path}: {error.strerror}"
            )
    if "passwordCommand" in device:
        raise SystemExit(
            f"vigo: devices[{index}] uses a password command; "
            "a native install needs a password file or a plain password"
        )
data["upgrade"] = False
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
    "$agent_home/.config/gh" "$agent_home/.local/share" \
    "$agent_home/.local/share/opencode" "$agent_home/.local/state" \
    "$agent_home/.cache" "$agent_home/tmp"
install -d -m 700 -o "$agent_user" -g staff \
    "$agent_home/Library/Application Support"
ln -sfn /Users/Shared/vigo/switch "$agent_home/.switch"
ln -sfn /Users/Shared/vigo/scarletnx \
    "$agent_home/Library/Application Support/scarletnx"
chown -h "$agent_user":staff "$agent_home/.switch" \
    "$agent_home/Library/Application Support/scarletnx"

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
import ipaddress, json, socket, sys
from urllib.parse import urlsplit
with open(sys.argv[1], encoding="utf-8") as handle:
    data = json.load(handle)
name = data.get("device")
host = "127.0.0.1"
for entry in data.get("devices", []):
    if entry.get("name") == name:
        host = urlsplit(entry.get("url", "")).hostname or "127.0.0.1"
        break
try:
    infos = socket.getaddrinfo(host, None)
except OSError:
    raise SystemExit(f"vigo: cannot resolve the agent bind {host!r}")
tailnet = ipaddress.ip_network("100.64.0.0/10")
for info in infos:
    address = ipaddress.ip_address(info[4][0])
    if not (address.is_loopback or address in tailnet):
        raise SystemExit(f"vigo: the agent bind {host!r} is not loopback or the tailnet")
print(host)
PY
)
cat > "$agent_home/.config/vigo/agent.json" <<EOF
{"bind": "$bind", "port": 4096}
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
elif [ "${VIGO_SEED_AGENT:-0}" = 1 ] \
        && [ -f "$owner_home/.local/share/opencode/auth.json" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.local/share/opencode/auth.json" \
        "$agent_home/.local/share/opencode/auth.json"
    say "agent model credential seeded because VIGO_SEED_AGENT=1; a separate key is better"
else
    say "note: no agent model credential; create ~/.config/vigo/agent-auth.json"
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
elif [ "${VIGO_SEED_AGENT:-0}" = 1 ] \
        && [ -f "$owner_home/.config/gh/hosts.yml" ]; then
    install -m 600 -o "$agent_user" -g staff \
        "$owner_home/.config/gh/hosts.yml" "$agent_home/.config/gh/hosts.yml"
    say "agent gh credential seeded because VIGO_SEED_AGENT=1; a separate token is better"
else
    say "note: no agent gh token; create ~/.config/vigo/agent-gh-token"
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
install -d -m 700 -o root -g wheel /Library/Logs/Vigo
for name in bot agent; do
    install -m 644 "$here/dev.vigo.$name.plist.in" \
        "/Library/LaunchDaemons/dev.vigo.$name.plist"
    launchctl bootout "system/dev.vigo.$name" 2>/dev/null || true
    launchctl bootstrap system "/Library/LaunchDaemons/dev.vigo.$name.plist" \
        || say "note: system/dev.vigo.$name did not load"
done
for log in vigo.err vigo.out agent.err agent.out; do
    touch "/Library/Logs/Vigo/$log"
    chown root:wheel "/Library/Logs/Vigo/$log"
    chmod 600 "/Library/Logs/Vigo/$log"
    chflags uappend "/Library/Logs/Vigo/$log" 2>/dev/null \
        || say "note: $log is not append-only (clear it with chflags nouappend)"
done
say "loaded both LaunchDaemons"

# --- the egress ceiling -----------------------------------------------------
install -m 755 "$here/pf.sh" "$apps/pf.sh"
install -d -m 755 /etc/pf.anchors
install -m 644 "$here/pf-vigo.conf" /etc/pf.anchors/vigo
if ! grep -q 'anchor "vigo"' /etc/pf.conf; then
    cp /etc/pf.conf /etc/pf.conf.vigo-backup
    awk 'BEGIN { done = 0 }
         /^anchor "com\.apple\/\*"/ && !done {
             print "# Vigo: egress ceiling for the two service users."
             print "anchor \"vigo\""
             print "load anchor \"vigo\" from \"/etc/pf.anchors/vigo\""
             done = 1
         }
         { print }' /etc/pf.conf > /etc/pf.conf.vigo-new
    mv /etc/pf.conf.vigo-new /etc/pf.conf
    chown root:wheel /etc/pf.conf
    chmod 644 /etc/pf.conf
    say "pf.conf: vigo anchor added before com.apple, backup at /etc/pf.conf.vigo-backup"
fi
install -m 644 "$here/dev.vigo.pf.plist.in" /Library/LaunchDaemons/dev.vigo.pf.plist
launchctl bootout system/dev.vigo.pf 2>/dev/null || true
launchctl bootstrap system /Library/LaunchDaemons/dev.vigo.pf.plist \
    || say "note: the pf reload daemon did not load"
grep -q 'anchor "vigo"' /etc/pf.conf \
    || die "pf.conf does not reference the vigo anchor"
/sbin/pfctl -f /etc/pf.conf
/sbin/pfctl -a vigo -f /etc/pf.anchors/vigo
/sbin/pfctl -E >/dev/null
/sbin/pfctl -s References | grep -Eq 'References[[:space:]]*:[[:space:]]*[1-9]' \
    || die "pf is loaded but not enabled"
install -d -m 755 /Users/Shared/vigo
boot=$(/usr/sbin/sysctl -n kern.boottime | sed -E 's/.*sec = ([0-9]+).*/\1/')
printf '%s\n' "$boot" > /Users/Shared/vigo/pf-ready
chmod 644 /Users/Shared/vigo/pf-ready
say "egress ceiling loaded: agent 22/443/53, daemon 22/443/4096/4098/53"

say "prove the boundary with: sudo $apps/selftest.sh"
