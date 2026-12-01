#!/bin/sh
# One-time setup for the agent's dedicated uid.
#
#   sudo deploy/native/setup-agent-user.sh --apply
#
# This is the POSIX half of the isolation.  App Sandbox bounds the agent's
# files and network.  A separate uid bounds what its tools can reach: `security`
# runs as _vigo_agent, so it cannot read the owner's login Keychain, and a job
# it starts belongs to _vigo_agent, not the owner.
#
# It changes the group and mode of ~/Projects, and adds a search ACL on the
# owner's home so the agent can reach Projects and the OpenCode install.  It
# prints every change and does nothing without --apply.
set -eu

owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
projects=${VIGO_PROJECTS:-$owner_home/Projects}
agent_user=_vigo_agent
agent_home=/Users/$agent_user
group=vigoagent
apps=/usr/local/libexec/vigo
apply=0
[ "${1:-}" = "--apply" ] && apply=1

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run this with sudo"
[ -d "$projects" ] || die "$projects is missing"
[ "$owner" != "$agent_user" ] || die "SUDO_USER is the agent user"

say "owner:    $owner ($owner_home)"
say "projects: $projects"
say "agent:    $agent_user ($agent_home)"
[ "$apply" -eq 1 ] || { say "dry run; add --apply"; exit 0; }

if ! id "$agent_user" >/dev/null 2>&1; then
    sysadminctl -addUser "$agent_user" -fullName "Vigo Agent" \
        -shell /usr/bin/false -home "$agent_home" -password -
fi
mkdir -p "$agent_home"
chown "$agent_user":staff "$agent_home"
chmod 700 "$agent_home"

dseditgroup -o create "$group" >/dev/null 2>&1 || true
dseditgroup -o edit -a "$agent_user" -t user "$group"
say "created $group and added $agent_user"

# Projects: group-writable, so the agent can build, and nothing else in the
# owner's home becomes writable.
chgrp -R "$group" "$projects"
chmod -R g+rwX "$projects"
say "gave $group write on $projects"

# The owner's home stays 0700 to everyone but the owner and root, except that
# _vigo_agent may search it to reach Projects and the OpenCode install.
chmod +a "$agent_user allow search" "$owner_home" 2>/dev/null \
    || say "note: the search ACL already exists"
say "gave $agent_user search on $owner_home"

mkdir -p /Users/Shared/vigo
chmod 755 /Users/Shared/vigo
if [ ! -f /Users/Shared/vigo/paused ]; then
    printf '0\n' > /Users/Shared/vigo/paused
fi
chown "$owner":staff /Users/Shared/vigo/paused
chmod 644 /Users/Shared/vigo/paused
say "pause flag: /Users/Shared/vigo/paused"

mkdir -p /etc/sudoers.d
cat > /etc/sudoers.d/vigo-agent <<EOF
$owner ALL=($agent_user) NOPASSWD: $apps/run.sh agent
EOF
chmod 440 /etc/sudoers.d/vigo-agent
visudo -c -q || die "the sudoers rule is invalid"
say "sudoers: $owner may run the agent as $agent_user without a password"
