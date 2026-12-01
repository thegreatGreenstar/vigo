#!/bin/sh
# One-time setup for the two service users.
#
#   sudo deploy/native/setup-users.sh --apply
#
# _vigo_daemon owns the daemon, its checkout, its settings and its state.
# _vigo_agent owns the agent, its OpenCode data, and group write on ~/Projects.
# Both homes are 0700.  The owner's home stays 0700 too, except that the agent
# may search it to reach Projects and the shared OpenCode install.
#
# It prints every change and does nothing without --apply.
set -eu

owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
projects=${VIGO_PROJECTS:-$owner_home/Projects}
daemon_user=_vigo_daemon
agent_user=_vigo_agent
group=vigoagent
apps=/usr/local/libexec/vigo
apply=0
[ "${1:-}" = "--apply" ] && apply=1

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run this with sudo"
[ -d "$projects" ] || die "$projects is missing"

say "owner:   $owner ($owner_home)"
say "daemon:  $daemon_user (/Users/$daemon_user)"
say "agent:   $agent_user (/Users/$agent_user)"
say "projects: $projects (group $group, write for the agent)"
[ "$apply" -eq 1 ] || { say "dry run; add --apply"; exit 0; }

for user in "$daemon_user" "$agent_user"; do
    if ! id "$user" >/dev/null 2>&1; then
        sysadminctl -addUser "$user" -fullName "Vigo ${user#_vigo_}" \
            -shell /usr/bin/false -home "/Users/$user" -password -
    fi
    mkdir -p "/Users/$user"
    chown "$user":staff "/Users/$user"
    chmod 700 "/Users/$user"
done

dseditgroup -o create "$group" >/dev/null 2>&1 || true
dseditgroup -o edit -a "$agent_user" -t user "$group"
say "created $group and added $agent_user"

chgrp -R "$group" "$projects"
chmod -R g+rwX "$projects"
say "gave $group write on $projects"

chmod +a "$agent_user allow search" "$owner_home" 2>/dev/null \
    || say "note: the agent's search ACL already exists"
say "gave $agent_user search on $owner_home"

mkdir -p /Users/Shared/vigo
chmod 755 /Users/Shared/vigo
[ -f /Users/Shared/vigo/paused ] || printf '0\n' > /Users/Shared/vigo/paused
chown "$owner":staff /Users/Shared/vigo/paused
chmod 644 /Users/Shared/vigo/paused
say "pause flag: /Users/Shared/vigo/paused"

mkdir -p /etc/sudoers.d
cat > /etc/sudoers.d/vigo <<EOF
$owner ALL=($daemon_user) NOPASSWD: $apps/run.sh daemon
$owner ALL=($agent_user) NOPASSWD: $apps/run.sh agent
EOF
chmod 440 /etc/sudoers.d/vigo
visudo -c -q || die "the sudoers rule is invalid"
say "sudoers: $owner may run each service, and nothing else, as its own user"
