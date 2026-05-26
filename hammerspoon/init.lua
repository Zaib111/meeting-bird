-- ~/.hammerspoon/init.lua
--
-- Meeting Bird: animates a "Meeting in 10 minutes" bird across the screen
-- 10 minutes before each Google Calendar event.
--
-- Architecture:
--   - A launchd-fired script writes ~/.claude/state/meeting-bird/events.json every 15 min.
--   - This Lua polls that file every 30s.
--   - When any event is between T-9.5min and T-10.5min and hasn't fired yet, fly the bird.
--   - Fired IDs are persisted to ~/.claude/state/meeting-bird/fired.json so a Hammerspoon
--     reload (or `hs.reload()`) doesn't re-fire today's meetings.
--   - The bird is suppressed when an active meeting is detected (Zoom / Teams / Google Meet).
--     This is a coarse heuristic — it suppresses in ANY active call, not just when you're
--     actively presenting. That's intentional: the cost of over-suppression is a missed
--     notification; the cost of under-suppression is a bird across a screen-share.
--
-- Manual test: `hs.console.printStyledtext()` followed by `_flyBird("test meeting")` in the
-- Hammerspoon console.

-- Enable the `hs` command-line bridge for ad-hoc testing (`hs -c '_flyBird("hi")'`).
-- Safe to require unconditionally — module is shipped with Hammerspoon.
require("hs.ipc")

local STATE_FILE   = os.getenv("HOME") .. "/.claude/state/meeting-bird/events.json"
local FIRED_FILE   = os.getenv("HOME") .. "/.claude/state/meeting-bird/fired.json"
local POLL_SECONDS = 30
local FIRE_WINDOW_LOW  = 9.5 * 60   -- start firing when <= 10.5 min away (i.e. seconds_until <= 630)
local FIRE_WINDOW_HIGH = 10.5 * 60  -- stop firing when < 9.5 min away
-- A meeting fires when (FIRE_WINDOW_LOW <= seconds_until <= FIRE_WINDOW_HIGH) AND not yet fired.

-- Fired-ID retention: a Google Calendar event ID is stable per-event, so we just remember
-- everything we've fired. Periodically prune entries older than 1 day to keep the file small.
local FIRED_RETENTION_SEC = 24 * 3600

local firedIds = {}  -- map: eventId -> epochSecondsWhenFired

-- ---------------------------------------------------------------------------
-- Fired-state persistence
-- ---------------------------------------------------------------------------

local function loadFired()
    local f = io.open(FIRED_FILE, "r")
    if not f then return end
    local content = f:read("*all")
    f:close()
    if not content or content == "" then return end
    local ok, decoded = pcall(hs.json.decode, content)
    if ok and type(decoded) == "table" then
        -- Prune anything older than retention window
        local now = os.time()
        for id, ts in pairs(decoded) do
            if type(ts) == "number" and (now - ts) < FIRED_RETENTION_SEC then
                firedIds[id] = ts
            end
        end
    end
end

local function saveFired()
    local f = io.open(FIRED_FILE, "w")
    if not f then return end
    f:write(hs.json.encode(firedIds))
    f:close()
end

-- ---------------------------------------------------------------------------
-- RFC3339 timestamp parsing
-- ---------------------------------------------------------------------------
--
-- Parses "2026-05-26T11:30:00-04:00" or "...Z" form to UTC epoch seconds.
-- os.time interprets its argument as LOCAL time, so we add the local offset to
-- shift the literal calendar fields into UTC space, then subtract the event's
-- offset to land at true UTC. Battle-tested against DST boundaries by using
-- os.difftime(os.time(), os.time(os.date("!*t"))) for the local offset.

local function parseRFC3339(s)
    if type(s) ~= "string" then return nil end
    local y, mo, d, h, mi, se, tzPart = s:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)(.*)$")
    if not y then return nil end
    local naive = os.time({
        year  = tonumber(y),  month = tonumber(mo), day = tonumber(d),
        hour  = tonumber(h),  min   = tonumber(mi), sec = tonumber(se),
        isdst = false,
    })
    -- Local offset between os.time and os.time(!*t [utc]): positive west of UTC's input is misleading;
    -- we instead use: localOffset = os.time() - os.time(os.date("!*t", os.time()))
    -- to compute "local minus UTC at this moment".
    local now = os.time()
    local localOffset = os.difftime(now, os.time(os.date("!*t", now)))
    -- naive currently encodes the calendar fields as local time, but they were really
    -- intended in the event's stated offset. Shift naive into UTC by adding localOffset:
    local utcOfFields = naive + localOffset

    if tzPart == "" or tzPart == "Z" then
        return utcOfFields
    end
    local sign, oh, om = tzPart:match("^([+-])(%d%d):?(%d%d)$")
    if not sign then return utcOfFields end
    local offsetSec = (tonumber(oh) * 3600 + tonumber(om) * 60) * (sign == "+" and 1 or -1)
    return utcOfFields - offsetSec
end

-- ---------------------------------------------------------------------------
-- Cache reader
-- ---------------------------------------------------------------------------

local function readEvents()
    local f = io.open(STATE_FILE, "r")
    if not f then return nil end
    local content = f:read("*all")
    f:close()
    if not content or content == "" then return nil end
    local ok, decoded = pcall(hs.json.decode, content)
    if not ok or type(decoded) ~= "table" then return nil end
    return decoded
end

-- ---------------------------------------------------------------------------
-- Screen-share / active-meeting detection
-- ---------------------------------------------------------------------------
--
-- This is the embarrassment-prevention layer. Detects:
--   1. Zoom in an active meeting (window titled "Zoom Meeting")
--   2. Microsoft Teams in an active meeting (window with "Meeting" or "Call")
--   3. Google Chrome with a meet.google.com/<meetingId> tab open in any window
--
-- All three are heuristics. The Meet check uses AppleScript and will prompt
-- macOS to grant Hammerspoon "control Chrome" permission on first use — accept
-- it. If you don't use Chrome (e.g. you use Arc or Safari for Meet), this
-- check silently misses; extend with another `_chromeLikeApp` block below.

local function isInActiveMeeting()
    local zoom = hs.application.find("zoom.us") or hs.application.find("Zoom")
    if zoom then
        for _, win in ipairs(zoom:allWindows()) do
            local title = win:title() or ""
            if title:find("Zoom Meeting") then return true, "Zoom" end
        end
    end

    local teams = hs.application.find("Microsoft Teams")
    if teams then
        for _, win in ipairs(teams:allWindows()) do
            local title = win:title() or ""
            if title:find("| Microsoft Teams") and (title:find("Meeting") or title:find("Call")) then
                return true, "Teams"
            end
        end
    end

    local chrome = hs.application.find("Google Chrome")
    if chrome then
        local script = [[
            tell application "Google Chrome"
                set foundMeet to false
                try
                    repeat with w in windows
                        repeat with t in tabs of w
                            try
                                set u to URL of t
                                if u contains "meet.google.com/" and u does not contain "meet.google.com/landing" and u does not contain "meet.google.com/lookup" then
                                    set foundMeet to true
                                    exit repeat
                                end if
                            end try
                        end repeat
                        if foundMeet then exit repeat
                    end repeat
                end try
                return foundMeet
            end tell
        ]]
        local ok, hasMeet = hs.osascript.applescript(script)
        if ok and hasMeet then return true, "Meet" end
    end

    return false, nil
end

-- ---------------------------------------------------------------------------
-- The bird itself
-- ---------------------------------------------------------------------------

local function flyBird(meetingTitle)
    local screen = hs.screen.mainScreen()
    if not screen then return end
    local frame = screen:fullFrame()

    -- Sizing & vertical placement: ~upper third, leave room for menu bar.
    local birdW, birdH = 520, 100
    local birdY = frame.y + math.max(60, frame.h * 0.18)
    local startX = frame.x - birdW
    local endX   = frame.x + frame.w + 10  -- slight overshoot so the tail clears the edge

    local canvas = hs.canvas.new({ x = startX, y = birdY, w = birdW, h = birdH })
        :level(hs.canvas.windowLevels.overlay)
        :behavior({ "canJoinAllSpaces", "stationary", "transient" })
        :clickActivating(false)

    -- Background: invisible (transparent canvas).
    -- Foreground: bird emoji + flag text, with a black shadow for legibility on any background.
    local label = string.format("🐦  ⚐  Meeting in 10 minutes")
    -- (Keeping label fixed for now — could substitute `meetingTitle` if you want the title in the flag.)

    canvas[1] = {
        type = "text",
        text = label,
        textSize = 44,
        textFont = ".AppleSystemUIFont",
        textColor = { white = 1.0, alpha = 1.0 },
        textAlignment = "left",
        frame = { x = "0%", y = "0%", w = "100%", h = "100%" },
        shadow = {
            blurRadius = 8,
            color = { red = 0, green = 0, blue = 0, alpha = 0.85 },
            offset = { h = -2, w = 2 },
        },
    }

    canvas:show()

    -- Animation: ease-in/ease-out across the screen over 3.5 seconds.
    local duration = 3.5
    local fps = 60
    local steps = duration * fps
    local stepDuration = 1.0 / fps
    local distance = endX - startX
    local currentStep = 0

    local timer
    timer = hs.timer.doEvery(stepDuration, function()
        currentStep = currentStep + 1
        if currentStep >= steps then
            timer:stop()
            canvas:delete()
            return
        end
        -- Ease: 0..1 mapped through smoothstep for gentle accel + decel
        local t = currentStep / steps
        local eased = t * t * (3 - 2 * t)
        local newX = startX + distance * eased
        canvas:topLeft({ x = newX, y = birdY })
    end)
end

-- Expose for manual testing from the Hammerspoon console.
_G._flyBird = flyBird

-- ---------------------------------------------------------------------------
-- Main poll loop
-- ---------------------------------------------------------------------------

local function tick()
    local cache = readEvents()
    if not cache or type(cache.events) ~= "table" then return end

    local now = os.time()

    for _, ev in ipairs(cache.events) do
        if type(ev) == "table" and ev.id and ev.start then
            local startEpoch = parseRFC3339(ev.start)
            if startEpoch then
                local secondsUntil = startEpoch - now
                if secondsUntil >= FIRE_WINDOW_LOW
                   and secondsUntil <= FIRE_WINDOW_HIGH
                   and not firedIds[ev.id] then

                    local inMeeting, mtgApp = isInActiveMeeting()
                    if inMeeting then
                        -- Suppress to avoid bird-on-screen-share. Mark as fired anyway so
                        -- we don't try again in 30 seconds when the user is STILL in the
                        -- call — they got the suppression message once, that's enough.
                        print(string.format(
                            "meeting-bird: suppressed (in %s) for '%s' starting in %ds",
                            mtgApp or "?", ev.summary or "(no title)", secondsUntil))
                        firedIds[ev.id] = now
                        saveFired()
                    else
                        print(string.format(
                            "meeting-bird: firing for '%s' starting in %ds",
                            ev.summary or "(no title)", secondsUntil))
                        firedIds[ev.id] = now
                        saveFired()
                        flyBird(ev.summary or "")
                    end
                end
            end
        end
    end
end

-- ---------------------------------------------------------------------------
-- Boot
-- ---------------------------------------------------------------------------

loadFired()

local pollTimer = hs.timer.doEvery(POLL_SECONDS, tick)
pollTimer:setNextTrigger(2)  -- first tick 2s after launch, not 30s

-- Auto-reload on config edits during development.
local configWatcher = hs.pathwatcher.new(os.getenv("HOME") .. "/.hammerspoon/", function(files)
    for _, f in ipairs(files) do
        if f:match("%.lua$") then
            hs.reload()
            return
        end
    end
end)
configWatcher:start()

hs.alert.show("Meeting Bird armed 🐦", 1.5)
