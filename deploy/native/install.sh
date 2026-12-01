#!/bin/sh
# Install the native macOS jobs: the daemon and the second OpenCode.
#
#   deploy/native/install.sh            # fill the plists and load both jobs
#   deploy/native/install.sh --check    # print what it would do
#
# The container job and the host runner are not touched here.  Move their
# plists out of ~/Library/LaunchAgents first, or two daemons answer Discord.
set -eu

here=$(cd "$(dirname "$0")/../.." && pwd)
home=${HOME:?}
checkout=${VIGO_CHECKOUT:-$home/.local/share/vigo/checkout}
agent_home=${VIGO_AGENT_HOME:-$home/.local/share/vigo-agent}
agents=$home/Library/LaunchAgents
dry=0
[ "${1:-}" = "--check" ] && dry=1

say() { printf '%s\n' "$*"; }
die() { printf 'vigo: %s\n' "$*" >&2; exit 2; }

[ -d "$checkout" ] || die "$checkout is missing"
[ -x "$checkout/deploy/native/run.sh" ] || die "$checkout/deploy/native/run.sh is missing"
[ -f "$home/.config/vigo/vigo.json" ] || die "$home/.config/vigo/vigo.json is missing"
[ -f "$home/.ssh/id_ed25519_read.pub" ] || die "$home/.ssh/id_ed25519_read.pub is missing"
[ -x /opt/homebrew/bin/python3.14 ] || die "/opt/homebrew/bin/python3.14 is missing"
[ -x "$home/.opencode/bin/opencode" ] || die "$home/.opencode/bin/opencode is missing"

# The agent's own home: its settings, its model credential and its sessions.
# A copy, not a link, so your OpenCode and this one never write each other.
if [ "$dry" -eq 0 ]; then
    mkdir -p "$agent_home/.config/opencode" "$agent_home/.local/share/opencode" \
        "$agent_home/.local/state" "$agent_home/.cache"
    chmod 700 "$agent_home"
    if [ ! -f "$agent_home/.config/opencode/opencode.json" ]; then
        install -m 644 "$home/.config/opencode/opencode.json" \
            "$agent_home/.config/opencode/opencode.json"
        say "agent settings copied from your OpenCode"
    fi
    if [ ! -f "$agent_home/.local/share/opencode/auth.json" ] \
            && [ -f "$home/.local/share/opencode/auth.json" ]; then
        install -m 600 "$home/.local/share/opencode/auth.json" \
            "$agent_home/.local/share/opencode/auth.json"
        say "agent model credential copied; use a separate key when you can"
    fi
    if [ ! -f "$agent_home/.gitconfig" ]; then
        cat > "$agent_home/.gitconfig" <<EOF
[user]
	name = Vigo's agent
	email = vigo@localhost
[init]
	defaultBranch = main
EOF
        say "agent git identity written"
    fi
fi

for name in bot agent; do
    source=$here/deploy/native/dev.vigo.$name.plist.in
    target=$agents/dev.vigo.$name.plist
    if [ "$dry" -eq 1 ]; then
        say "would write $target"
        continue
    fi
    mkdir -p "$agents"
    sed -e "s|__CHECKOUT__|$checkout|g" -e "s|__HOME__|$home|g" "$source" > "$target"
    chmod 644 "$target"
    say "wrote $target"
done

if [ "$dry" -eq 1 ]; then
    say "would bootstrap dev.vigo.bot and dev.vigo.agent"
    exit 0
fi

for name in bot agent; do
    launchctl bootout "gui/$(id -u)/dev.vigo.$name" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$agents/dev.vigo.$name.plist"
    say "loaded dev.vigo.$name"
done
