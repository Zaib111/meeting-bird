#!/bin/zsh
# install.sh — symlink meeting-bird source files into their canonical macOS locations.
#
# Idempotent. Safe to re-run after pulling changes — existing symlinks pointing into the
# repo are left alone; existing real files at the destinations are backed up with .bak.

set -eu

REPO_DIR="${REPO_DIR:-$(cd "$(dirname "$0")" && pwd)}"
echo "Installing from $REPO_DIR"

# Hammerspoon must be installed (provides the `hs` CLI and the runtime).
if [ ! -d /Applications/Hammerspoon.app ]; then
  echo "Hammerspoon not found. Install with: brew install --cask hammerspoon" >&2
  exit 1
fi

# Required directories for symlink targets and runtime state.
mkdir -p ~/.hammerspoon
mkdir -p ~/.claude/skills/meeting-bird-fetch
mkdir -p ~/.claude/scripts
mkdir -p ~/.claude/state/meeting-bird
mkdir -p ~/.claude/logs/meeting-bird
mkdir -p ~/Library/LaunchAgents

# Symlink one file. If destination is already the correct symlink, no-op. If destination
# is a real file pointing somewhere else, back it up before clobbering.
link_one() {
  local src=$1
  local dst=$2
  if [ -L "$dst" ] && [ "$(readlink "$dst")" = "$src" ]; then
    echo "  ✓ $dst (already linked)"
    return
  fi
  if [ -e "$dst" ] || [ -L "$dst" ]; then
    echo "  ↻ backing up existing $dst → $dst.bak"
    mv "$dst" "$dst.bak"
  fi
  ln -s "$src" "$dst"
  echo "  + $dst → $src"
}

link_one "$REPO_DIR/hammerspoon/init.lua"                           "$HOME/.hammerspoon/init.lua"
link_one "$REPO_DIR/skill/SKILL.md"                                 "$HOME/.claude/skills/meeting-bird-fetch/SKILL.md"
link_one "$REPO_DIR/bin/meeting-bird-fetch.sh"                      "$HOME/.claude/scripts/meeting-bird-fetch.sh"
link_one "$REPO_DIR/launchd/com.shahmeer.meeting-bird-fetch.plist"  "$HOME/Library/LaunchAgents/com.shahmeer.meeting-bird-fetch.plist"

chmod +x "$REPO_DIR/bin/meeting-bird-fetch.sh"

# (Re)load the launchd job so it picks up any plist edits.
LABEL="com.shahmeer.meeting-bird-fetch"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/${LABEL}.plist"
echo "  + launchd job ${LABEL} bootstrapped"

# Start Hammerspoon if not running, and enable auto-launch at login.
if ! pgrep -x Hammerspoon >/dev/null; then
  open -a Hammerspoon
  sleep 2
fi

# `hs -c` only works after init.lua loads `hs.ipc`. Tolerate failure on a fresh install
# where the IPC bridge hasn't bound yet — the next reload will pick it up.
hs -c 'hs.autoLaunch(true)' >/dev/null 2>&1 || true

cat <<'EOF'

Done. Next steps (manual, one-time):

  1. System Settings → Privacy & Security → Accessibility — enable Hammerspoon.
     (Required for window-title-based screen-share detection. The bird itself works
     without this, but Zoom/Teams suppression won't.)

  2. The first time you're in a Google Meet call, macOS will ask Hammerspoon for
     Automation permission for Chrome. Allow it.

  3. Make sure ~/.claude/settings.json allows the tools the skill needs:
       - mcp__tool-gateway__gws_calendar_list
       - Write(/Users/<you>/.claude/state/**)
       - Bash(mv:*)
       - Bash(mkdir:*)

Test the bird right now:   hs -c '_flyBird("Test meeting")'
Refresh cache right now:   launchctl kickstart -k gui/$(id -u)/com.shahmeer.meeting-bird-fetch
EOF
