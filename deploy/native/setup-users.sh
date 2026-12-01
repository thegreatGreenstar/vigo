#!/bin/sh
# One-time setup for the two service users.
#
#   sudo deploy/native/setup-users.sh --apply [--move-projects]
#
# _vigo_daemon owns the daemon, its checkout, its settings and its state.
# _vigo_agent owns the agent, its OpenCode data, and group write on
# /Users/Shared/vigo/projects.  Both homes are 0700.  The owner's home stays
# 0700 and the agent has no search on it.
#
# It prints every change and does nothing without --apply.
set -eu

owner=${SUDO_USER:-$(stat -f '%Su' /dev/console)}
owner_home=$(dscl . -read "/Users/$owner" NFSHomeDirectory | awk '{print $2}')
shared=${VIGO_SHARED:-/Users/Shared/vigo}
projects=${VIGO_PROJECTS:-$shared/projects}
cache=${VIGO_CACHE:-$shared/cache}
switch=${VIGO_SWITCH:-$shared/switch}
scarletnx=${VIGO_SCARLETNX:-$shared/scarletnx}
daemon_user=_vigo_daemon
agent_user=_vigo_agent
daemon_uid=495
agent_uid=496
group=vigoagent
apps=/usr/local/libexec/vigo
apply=0
move_projects=0

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

add_group_acl() {
    entry="group:$group allow read,write,execute,delete,append,readattr,writeattr,readextattr,writeextattr,file_inherit,directory_inherit"
    chmod -R +a "$entry" "$1" || die "cannot add the $group ACL to $1"
}

for arg in "$@"; do
    case "$arg" in
    --apply) apply=1 ;;
    --move-projects) move_projects=1 ;;
    *) die "unknown option $arg" ;;
    esac
done

[ "$(id -u)" = 0 ] || die "run this with sudo"
[ -d "$owner_home" ] || die "$owner_home is missing"

say "owner:   $owner ($owner_home)"
say "daemon:  $daemon_user (/Users/$daemon_user)"
say "agent:   $agent_user (/Users/$agent_user)"
say "projects: $projects (group $group, write for the agent)"
[ "$apply" -eq 1 ] || { say "dry run; add --apply"; exit 0; }

for pair in "daemon:$daemon_user:$daemon_uid" "agent:$agent_user:$agent_uid"; do
    role=${pair%%:*}
    rest=${pair#*:}
    user=${rest%%:*}
    uid=${rest##*:}
    if id "$user" >/dev/null 2>&1; then
        have_uid=$(dscl . -read "/Users/$user" UniqueID 2>/dev/null | awk '{print $2}')
        have_shell=$(dscl . -read "/Users/$user" UserShell 2>/dev/null | awk '{print $2}')
        [ "$have_uid" = "$uid" ] \
            || die "$user exists with UID ${have_uid:-none}, expected $uid; remove it and rerun"
        [ "$have_shell" = "/usr/bin/false" ] \
            || die "$user has shell ${have_shell:-none}, expected /usr/bin/false"
        say "$user already exists as a role account"
    else
        sysadminctl -addUser "$user" -fullName "Vigo ${role}" -UID "$uid" \
            -roleAccount -shell /usr/bin/false -home "/Users/$user"
    fi
    dscl . -create "/Users/$user" IsHidden 1
    dscl . -create "/Users/$user" NFSHomeDirectory "/Users/$user"
    mkdir -p "/Users/$user"
    chown "$user":staff "/Users/$user"
    chmod 700 "/Users/$user"
done

dseditgroup -o create "$group" >/dev/null 2>&1 || true
dseditgroup -o edit -a "$agent_user" -t user "$group" 2>/dev/null || true
dscl . -read "/Groups/$group" GroupMembership 2>/dev/null | grep -qw "$agent_user" \
    || die "$agent_user is not in $group"
dseditgroup -o edit -a "$owner" -t user "$group" 2>/dev/null || true
dscl . -read "/Groups/$group" GroupMembership 2>/dev/null | grep -qw "$owner" \
    || die "$owner is not in $group"
gid=$(dscl . -read "/Groups/$group" PrimaryGroupID | awk '{print $2}')
dscl . -create "/Users/$agent_user" PrimaryGroupID "$gid"
chown -R "$agent_user":"$group" "/Users/$agent_user"
say "created $group, made it $agent_user's primary group, and added $owner"

install -d -m 755 -o root -g wheel "$shared"
install -d -m 2770 -o "$owner" -g "$group" "$projects"
say "shared projects root: $projects"

if [ "$move_projects" -eq 1 ]; then
    if [ -L "$owner_home/Projects" ]; then
        target=$(readlink "$owner_home/Projects")
        [ "$target" = "$projects" ] \
            || die "$owner_home/Projects points to $target, not $projects"
        say "$owner_home/Projects already points at $projects"
    elif [ -d "$owner_home/Projects" ]; then
        if [ -n "$(ls -A "$projects" 2>/dev/null)" ]; then
            die "$projects is not empty; move $owner_home/Projects by hand"
        fi
        rmdir "$projects"
        mv "$owner_home/Projects" "$projects"
        ln -s "$projects" "$owner_home/Projects"
        say "moved $owner_home/Projects to $projects and linked it back"
    else
        ln -s "$projects" "$owner_home/Projects"
        say "linked $owner_home/Projects to $projects"
    fi
    chown -h "$owner":staff "$owner_home/Projects" 2>/dev/null || true
else
    say "note: pass --move-projects to move $owner_home/Projects and link it"
fi

chgrp -R "$group" "$projects"
chmod -R g+rwX "$projects"

# The agent may write projects, but not the hooks the owner's git runs.
mkdir -p /usr/local/etc/vigo/empty-hooks
chmod 755 /usr/local/etc/vigo/empty-hooks
find "$projects" -type d -path '*/.git/hooks' -exec chmod 755 {} \; 2>/dev/null || true
find "$projects" -type f -path '*/.git/hooks/*' -exec chmod 644 {} \; 2>/dev/null || true
find "$projects" -type d -name .git -prune \
    -exec /usr/bin/sudo -u "$owner" /usr/bin/git -C "{}/.." \
    config core.hooksPath /usr/local/etc/vigo/empty-hooks \; 2>/dev/null || true
find "$projects" -type d -name .git -prune \
    -exec chmod 644 "{}/config" \; 2>/dev/null || true
add_group_acl "$projects"
# The group ACL would otherwise let the agent rewrite the hooks path.
find "$projects" -type f -path '*/.git/config' -exec chmod -N {} \; 2>/dev/null || true
find "$projects" -type f -path '*/.git/config' -exec chmod 644 {} \; 2>/dev/null || true
say "gave $group write on $projects, and kept it out of .git/hooks"

install -d -m 2770 -o "$owner" -g "$group" "$cache"
add_group_acl "$cache"
for name in ccache sccache pip npm xdg; do
    install -d -m 2770 -o "$owner" -g "$group" "$cache/$name"
done
say "shared caches: $cache (ccache, sccache, pip, npm, xdg)"

install -d -m 2750 -o "$owner" -g "$group" "$switch" "$scarletnx"
say "read-only data roots: $switch, $scarletnx"

chmod -a "$agent_user allow search" "$owner_home" 2>/dev/null || true
if /bin/ls -le "$owner_home" 2>/dev/null | grep -q "$agent_user"; then
    die "the agent still has an ACL on $owner_home; remove it before continuing"
fi
say "the agent has no ACL on $owner_home"

mkdir -p /Users/Shared/vigo
chmod 755 /Users/Shared/vigo
[ -f /Users/Shared/vigo/paused ] || printf '0\n' > /Users/Shared/vigo/paused
chown "$owner":staff /Users/Shared/vigo/paused
chmod 644 /Users/Shared/vigo/paused
say "pause flag: /Users/Shared/vigo/paused"

