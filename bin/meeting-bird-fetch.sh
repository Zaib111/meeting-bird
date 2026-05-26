#!/bin/zsh
# Launchd-fired wrapper that invokes the meeting-bird-fetch skill via `claude -p`.
# Writes the result JSON to ~/.claude/state/meeting-bird/events.json (the skill does the actual write).
# Logs go to ~/.claude/logs/meeting-bird/fetch-YYYY-MM-DD.log so we can debug failed fetches without
# polluting the events cache itself.

set -u

LOG_DIR="$HOME/.claude/logs/meeting-bird"
mkdir -p "$LOG_DIR"
LOG="$LOG_DIR/fetch-$(date +%Y-%m-%d).log"

CLAUDE_BIN="$HOME/.local/state/tec/profiles/base/current/global/bin/claude"
if [ ! -x "$CLAUDE_BIN" ]; then
  echo "$(date -Iseconds) ERROR: claude binary not found at $CLAUDE_BIN" >> "$LOG"
  exit 1
fi

echo "$(date -Iseconds) starting fetch" >> "$LOG"
"$CLAUDE_BIN" -p "/meeting-bird-fetch" >> "$LOG" 2>&1
RC=$?
echo "$(date -Iseconds) fetch exit=$RC" >> "$LOG"
exit $RC
