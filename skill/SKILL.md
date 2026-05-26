---
name: meeting-bird-fetch
description: Fetch the next ~90 minutes of Google Calendar events for the current user and write them to ~/.claude/state/meeting-bird/events.json. Used by a launchd-fired wrapper every 15 minutes — Hammerspoon polls the resulting JSON and fires the "meeting in 10 minutes" bird animation at T-10. Atomic write; never partial files.
allowed-tools: mcp__tool-gateway__gws_calendar_list, Bash(mv:*), Bash(mkdir:*), Bash(cat:*), Bash(date:*), Write
---

# Meeting Bird Fetch

Fetch upcoming calendar events and write them to a JSON cache that the Hammerspoon bird-watcher reads.

## Output contract

Write **only** to `~/.claude/state/meeting-bird/events.json`. The file is the single source of truth for the Hammerspoon side. Format:

```json
{
  "generated_at": "2026-05-26T10:13:00-04:00",
  "events": [
    {
      "id": "abc123",
      "summary": "Buyer-profile-tfidf sync with Pico",
      "start": "2026-05-26T11:30:00-04:00",
      "has_meet": true
    }
  ]
}
```

Fields:
- `generated_at` — RFC3339 timestamp. Hammerspoon uses this to detect a stale cache and back off the bird if the fetcher has been failing.
- `events` — array, **chronologically sorted by start**.
- `id` — the Google event ID, used by Hammerspoon to track "already fired" so the bird doesn't repeat across polls.
- `summary` — event title. Used in the flag text if longer than "Meeting".
- `start` — RFC3339 start time. **Skip all-day events** (no time component) — they shouldn't trigger a T-10 alert.
- `has_meet` — boolean; informational, not used for filtering right now (the bird fires for in-person and virtual alike).

## Steps

1. Compute `now` and `now + 90 minutes` in RFC3339 (`date -Iseconds` on macOS uses `+%FT%T%z`; tweak format to insert the colon in the offset if needed, or trust ISO-without-colon — Google's API accepts both).

2. Call `mcp__tool-gateway__gws_calendar_list` with:
   - `calendarId`: `primary`
   - `timeMin`: now (RFC3339)
   - `timeMax`: now + 90 minutes (RFC3339)
   - `maxResults`: 20

3. From the response, build the `events` array:
   - **Skip** events whose `start` is a date-only string (all-day events).
   - **Skip** events where the current user's `responseStatus` is `declined`. Accepted/tentative/needsAction all fire the bird.
   - **Skip** events marked as `transparency: "transparent"` (free time blocks) if that field is present.
   - For each kept event, emit `{id, summary, start, has_meet}`. Set `has_meet` to `true` if the event has any attachment, hangoutLink, or conferenceData.
   - Sort by `start` ascending.

4. Compose the full JSON object with `generated_at` set to now (RFC3339).

5. **Atomic write**: write JSON to `~/.claude/state/meeting-bird/events.json.tmp` via the Write tool, then `mv ~/.claude/state/meeting-bird/events.json.tmp ~/.claude/state/meeting-bird/events.json`. Hammerspoon reads on a 30-second timer — a partial file would crash the Lua JSON decoder.

6. Print exactly one line: `Wrote N events through <timeMax> to ~/.claude/state/meeting-bird/events.json`. Nothing else — the launchd log file collects this output.

## Notes

- Don't include event descriptions, locations, attendees, or other PII. Title + start time are all Hammerspoon needs.
- If the calendar tool returns zero events, still write the file (with `events: []`) so Hammerspoon sees a fresh `generated_at` and knows the fetcher is healthy.
- Don't query other calendars (work + personal merging is out of scope). `primary` is whatever the tool-gateway session is authenticated against — that's the right default.
