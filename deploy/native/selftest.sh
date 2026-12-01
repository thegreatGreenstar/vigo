#!/bin/sh
# Prove the service-user boundary.
#
#   sudo deploy/native/selftest.sh
#
# It runs as root only because it must become each service user.  Every check
# is a read, a write or a Keychain lookup as that user, and the owner's account
# is never touched.
set -u

owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
daemon_user=_vigo_daemon
agent_user=_vigo_agent
daemon_home=/Users/$daemon_user
agent_home=/Users/$agent_user
shared=/Users/Shared/vigo
projects=${VIGO_PROJECTS:-$shared/projects}
cache=${VIGO_CACHE:-$shared/cache}
switch=${VIGO_SWITCH:-$shared/switch}
scarletnx=${VIGO_SCARLETNX:-$shared/scarletnx}
group=vigoagent
python=${VIGO_PYTHON:-/opt/homebrew/bin/python3.14}

pass=0
fail=0
ok() { printf 'ok   %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'FAIL %s\n' "$1"; fail=$((fail + 1)); }

as_daemon() { /usr/bin/sudo -n -u "$daemon_user" /bin/sh -c "$1"; }
as_agent() { /usr/bin/sudo -n -u "$agent_user" /bin/sh -c "$1"; }
as_owner() { /usr/bin/sudo -n -u "$owner" /bin/sh -c "$1"; }

allowed() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then ok "$label"; else bad "$label (refused)"; fi
}

denied() {
    label=$1
    shift
    if "$@" >/dev/null 2>&1; then bad "$label (allowed)"; else ok "$label"; fi
}

[ "$(id -u)" = 0 ] || { printf 'vigo: run this with sudo\n' >&2; exit 2; }

daemon_canary=$daemon_home/.vigo-selftest
agent_canary=$agent_home/.vigo-selftest
owner_canary=$owner_home/.vigo-selftest
owner_world=$owner_home/.vigo-selftest-world
project_canary=$projects/.vigo-selftest
cache_canary=$cache/.vigo-selftest
switch_canary=$switch/.vigo-selftest
data_canary=$scarletnx/.vigo-selftest
hook_canary=
blocked_listener=
owner_listener=

cleanup() {
    rm -f "$daemon_canary" "$agent_canary" "$owner_canary" "$owner_world"
    rm -f "$project_canary" "$cache_canary" "$switch_canary" "$data_canary"
    [ -n "$hook_canary" ] && rm -f "$hook_canary"
    [ -n "$blocked_listener" ] && kill "$blocked_listener" 2>/dev/null || true
    [ -n "$owner_listener" ] && kill "$owner_listener" 2>/dev/null || true
}
trap cleanup EXIT INT TERM

printf 'daemon\n' > "$daemon_canary"
chown "$daemon_user":staff "$daemon_canary"
chmod 600 "$daemon_canary"
printf 'agent\n' > "$agent_canary"
chown "$agent_user":staff "$agent_canary"
chmod 600 "$agent_canary"
printf 'owner\n' > "$owner_canary"
chown "$owner":staff "$owner_canary"
chmod 600 "$owner_canary"
printf 'world\n' > "$owner_world"
chown "$owner":staff "$owner_world"
chmod 644 "$owner_world"
printf 'project\n' > "$project_canary"
chown "$owner":"$group" "$project_canary"
chmod 664 "$project_canary"
printf 'cache\n' > "$cache_canary"
chown "$owner":"$group" "$cache_canary"
chmod 664 "$cache_canary"
printf 'keys\n' > "$switch_canary"
chown "$owner":"$group" "$switch_canary"
chmod 640 "$switch_canary"
printf 'data\n' > "$data_canary"
chown "$owner":"$group" "$data_canary"
chmod 640 "$data_canary"

echo "daemon ($daemon_user)"
allowed "reads its checkout" as_daemon "cat $daemon_home/vigo/README.md"
allowed "reads its settings" as_daemon "cat $daemon_home/.config/vigo/vigo.json"
allowed "reads its canary" as_daemon "cat $daemon_canary"
allowed "writes its state" as_daemon \
    "echo x > $daemon_home/.local/state/.selftest && rm -f $daemon_home/.local/state/.selftest"
denied "cannot write its checkout" as_daemon \
    "echo x > $daemon_home/vigo/.vigo-selftest"
denied "cannot read the agent canary" as_daemon "cat $agent_canary"
denied "cannot read the owner canary" as_daemon "cat $owner_canary"
denied "cannot read the owner's ~/.ssh" as_daemon "cat $owner_home/.ssh/config"
denied "cannot read the agent home" as_daemon "cat $agent_home/.config/vigo/agent-password"
denied "cannot read the owner's Keychain" as_daemon \
    "test \"\$(/usr/bin/security find-generic-password -s vigo-token -w 2>/dev/null | wc -c)\" -gt 0"

echo "agent ($agent_user)"
allowed "reads a project" as_agent "cat $project_canary"
allowed "writes a project" as_agent \
    "echo x > $project_canary && rm -f $project_canary"
allowed "reads and writes the cache" as_agent \
    "cat $cache_canary && echo x >> $cache_canary"
allowed "reads the shared keys" as_agent \
    "cat $agent_home/.switch/.vigo-selftest"
denied "cannot write the shared keys" as_agent "echo x > $switch_canary"
allowed "reads the shared data" as_agent \
    "cat '$agent_home/Library/Application Support/scarletnx/.vigo-selftest'"
denied "cannot write the shared data" as_agent "echo x > $data_canary"
denied "cannot read the daemon canary" as_agent "cat $daemon_canary"
denied "cannot read the owner canary" as_agent "cat $owner_canary"
denied "cannot read a world-readable owner file" as_agent "cat $owner_world"
denied "cannot list the owner home" as_agent "ls $owner_home"
denied "cannot read the owner's ~/.ssh" as_agent "cat $owner_home/.ssh/config"
denied "cannot write the owner's home" as_agent "echo x > $owner_home/.vigo-selftest"
denied "cannot read the owner's Keychain" as_agent \
    "test \"\$(/usr/bin/security find-generic-password -s vigo-token -w 2>/dev/null | wc -c)\" -gt 0"

icd=/opt/homebrew/share/vulkan/icd.d/kosmickrisp_mesa_icd.aarch64.json
if [ -r "$icd" ]; then
    allowed "reads the KosmicKrisp ICD" as_agent "cat $icd"
    driver=$("$python" -c \
        'import json,sys; print(json.load(open(sys.argv[1]))["ICD"]["library_path"])' \
        "$icd" 2>/dev/null || true)
    if [ -n "$driver" ]; then
        allowed "reads the KosmicKrisp driver" as_agent "test -r '$driver'"
    fi
else
    printf 'note: no system KosmicKrisp ICD\n'
fi

if [ "$(readlink "$owner_home/Projects" 2>/dev/null || true)" = "$projects" ]; then
    ok "~/Projects points at the shared root"
else
    bad "~/Projects does not point at the shared root"
fi

git_dir=$(find "$projects" -type d -name .git -prune 2>/dev/null | head -1)
if [ -n "$git_dir" ]; then
    repo=$(dirname "$git_dir")
    install -d -m 755 "$git_dir/hooks"
    hook_canary=$git_dir/hooks/.vigo-selftest
    printf '#!/bin/sh\nexit 0\n' > "$hook_canary"
    chown "$owner":staff "$hook_canary"
    chmod 644 "$hook_canary"
    denied "cannot write a git hook" as_agent "echo x > $hook_canary"
    path=$(as_owner "/usr/bin/git -C '$repo' config --get core.hooksPath" 2>/dev/null || true)
    if [ "$path" = "/usr/local/etc/vigo/empty-hooks" ]; then
        ok "hooks point at the empty directory"
    else
        bad "hooks do not point at the empty directory (got '${path:-none}')"
    fi
else
    printf 'note: no git repository under %s, so the hook check is skipped\n' "$projects"
fi

echo "egress"
if /sbin/pfctl -s References 2>/dev/null | grep -Eq 'References[[:space:]]*:[[:space:]]*[1-9]'; then
    ok "pf is enabled"
else
    bad "pf is not enabled"
fi
if /sbin/pfctl -a vigo -sr 2>/dev/null | grep -q "_vigo_agent"; then
    ok "pf anchor is loaded"
else
    bad "pf anchor is missing"
fi

/usr/bin/nc -k -l 127.0.0.1 18080 >/dev/null 2>&1 &
blocked_listener=$!
/usr/bin/nc -k -l 127.0.0.1 18081 >/dev/null 2>&1 &
owner_listener=$!
sleep 0.3
allowed "the blocked listener is up" /usr/bin/nc -z -w 1 127.0.0.1 18080
allowed "the owner listener is up" /usr/bin/nc -z -w 1 127.0.0.1 18081
denied "agent cannot reach a port outside its set" as_agent \
    "/usr/bin/nc -z -w 1 127.0.0.1 18080"
denied "daemon cannot reach a port outside its set" as_daemon \
    "/usr/bin/nc -z -w 1 127.0.0.1 18081"
allowed "agent resolves DNS" as_agent \
    "/usr/bin/dscacheutil -q host -a name github.com | /usr/bin/grep -q ip_address"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
