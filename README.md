# meeting-bird

A bird carrying a flag that says **"Meeting in 10 minutes"** flies across the screen 10 minutes before each Google Calendar event. macOS only.

## Why

I wanted ambient notification of upcoming meetings that I could actually see — Calendar.app's banners disappear too quickly and don't grab attention. The bird is fun and impossible to miss.

## How it works

```
┌──────────────────────────────────┐         ┌───────────────────────────────┐
│ launchd  (every 15 min)          │ ──────▶ │ bin/meeting-bird-fetch.sh     │
└──────────────────────────────────┘         │   └─ invokes `claude -p`      │
                                             │       runs the skill →        │
                                             │       gws_calendar_list →     │
                                             │       atomic write JSON       │
                                             └────────────┬──────────────────┘
                                                          │
                                                          ▼
                                  ~/.claude/state/meeting-bird/events.json
                                                          │
                                                          ▼
┌──────────────────────────────────────────────────────────────────────────┐
│ Hammerspoon  (polls cache every 30s)                                     │
│   - finds events where 9.5min ≤ time_until_start ≤ 10.5min               │
│   - skips events whose id is already in fired.json                       │
│   - suppresses if Zoom/Teams meeting window exists, or Chrome has a      │
│     meet.google.com tab open (don't fly during screen-share)             │
│   - else: animates 🐦  ⚐  Meeting in 10 minutes  across the screen       │
└──────────────────────────────────────────────────────────────────────────┘
```

The split is intentional. Calendar API access is annoying to set up natively (OAuth flow, credentials, refresh tokens), but Claude Code already has an authenticated Google Calendar MCP tool via `tool-gateway`. Reusing it via `claude -p` once every 15 minutes is cheaper and simpler than maintaining a parallel OAuth client. Hammerspoon then handles the always-on, low-latency animation and screen-share suppression.

## Files

| Path in repo                                       | Lives at (symlink)                                              | What it is                                              |
|----------------------------------------------------|-----------------------------------------------------------------|---------------------------------------------------------|
| `hammerspoon/init.lua`                             | `~/.hammerspoon/init.lua`                                       | Cache poller + bird animation + screen-share detection  |
| `skill/SKILL.md`                                   | `~/.claude/skills/meeting-bird-fetch/SKILL.md`                  | Claude skill that calls the calendar API and writes JSON|
| `bin/meeting-bird-fetch.sh`                        | `~/.claude/scripts/meeting-bird-fetch.sh`                       | launchd-fired wrapper around `claude -p`                |
| `launchd/com.shahmeer.meeting-bird-fetch.plist`    | `~/Library/LaunchAgents/com.shahmeer.meeting-bird-fetch.plist`  | Schedules the wrapper every 15 minutes                  |

State files (not in repo, written at runtime):

- `~/.claude/state/meeting-bird/events.json` — the cache the skill writes
- `~/.claude/state/meeting-bird/fired.json`  — set of event IDs the bird has already fired for
- `~/.claude/logs/meeting-bird/`             — fetch logs by date

## Install

```sh
git clone https://github.com/Zaib111/meeting-bird.git ~/src/meeting-bird
cd ~/src/meeting-bird
./install.sh
```

Then:

1. Grant Hammerspoon **Accessibility** permission when prompted (System Settings → Privacy & Security → Accessibility). Required only for the screen-share detection — the bird itself works without it.
2. The first time the Google Meet detection fires, macOS will ask Hammerspoon for **Automation** permission for Chrome. Allow it. Without this, the bird won't be suppressed during Meet calls.
3. `~/.claude/settings.json` needs to permit the tools the skill uses:

   ```json
   "permissions": {
     "allow": [
       "Bash(mv:*)",
       "Bash(mkdir:*)",
       "mcp__tool-gateway__gws_calendar_list",
       "Write(/Users/<you>/.claude/state/**)"
     ]
   }
   ```

## Tuning

- **Bird text** — change `label` in `hammerspoon/init.lua` (search for `Meeting in 10 minutes`). It already supports embedding the meeting title; just swap in `meetingTitle`.
- **Lead time** — `FIRE_WINDOW_LOW` and `FIRE_WINDOW_HIGH` in `init.lua`. Defaults to 9.5–10.5 minutes; widen if you change `POLL_SECONDS` from 30.
- **Polling cost** — the launchd fetcher takes ~60s per run (cold `claude -p` startup). Every 15 min is cheap; bumping below 10 min isn't worth it.
- **Add more video-conf apps to the suppression heuristic** — extend `isInActiveMeeting()` in `init.lua`. The Zoom/Teams checks use window titles; the Meet check uses Chrome's AppleScript URL list. Arc/Safari Meet calls are NOT detected — patches welcome.

## Manual test

```sh
hs -c '_flyBird("Test meeting")'    # fly the bird right now
launchctl kickstart -k gui/$(id -u)/com.shahmeer.meeting-bird-fetch    # refresh cache now
cat ~/.claude/state/meeting-bird/events.json    # see what the cache holds
tail -f ~/.claude/logs/meeting-bird/fetch-$(date +%Y-%m-%d).log    # watch fetches
```

## Known limitations

- **Bird won't fire if Mac was asleep at T-10.** The Hammerspoon timer fires only while the system is awake; missed firings are not made up. Acceptable for a "10 minutes from now" alert — by the time you wake the lid, the meeting is already starting.
- **15-minute fetch granularity.** Meetings added <15 minutes before they start may not appear in the cache in time. Fine for normal calendar workflows.
- **Coarse suppression.** Any active Zoom/Teams meeting suppresses the bird, not just when you're presenting. Trade-off chosen to never embarrass during a screen-share, at the cost of occasionally missing a heads-up while passively in a call.
