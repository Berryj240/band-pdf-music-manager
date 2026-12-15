--[[--
Band Metronome's rules, in plain Lua (no KOReader modules, so they can be tested on their own).

Beats are worked out from the time the metronome started, never by adding up delays: beat n is
at start + n × interval. A beat that comes late (the Kobo was busy) is shown late, but the next
one is still on time, so the tempo never drifts. Beats missed altogether (a long hold-up) are
skipped, not played in a rush.
]]

local M = {}

M.MIN_BPM = 30
M.MAX_BPM = 250
M.DEFAULT_BPM = 100
M.MIN_BEATS = 1
M.MAX_BEATS = 12
M.DEFAULT_BEATS = 4

--- A beat is counted as "this one" when the clock is at most this many seconds short of it
-- (timers can fire a hair early).
M.EARLY = 0.004

local function round(x) return math.floor(x + 0.5) end

function M.clampBpm(bpm)
    bpm = tonumber(bpm)
    if not bpm or bpm ~= bpm then return M.DEFAULT_BPM end
    return math.max(M.MIN_BPM, math.min(M.MAX_BPM, round(bpm)))
end

function M.clampBeats(n)
    n = tonumber(n)
    if not n or n ~= n then return M.DEFAULT_BEATS end
    return math.max(M.MIN_BEATS, math.min(M.MAX_BEATS, round(n)))
end

--- Seconds between beats.
function M.interval(bpm)
    return 60 / M.clampBpm(bpm)
end

--- The beat that has just come (0 = the first), at time `now`, for a metronome started at `start`.
function M.beatAt(start, interval, now)
    if now < start then return -1 end
    return math.floor((now - start + M.EARLY) / interval)
end

--- When beat n is due.
function M.timeOf(start, interval, n)
    return start + n * interval
end

--- Where beat n falls in the bar: 1 … beats (1 = the first beat of the bar).
function M.inBar(n, beats)
    beats = M.clampBeats(beats)
    if n < 0 then return 0 end
    return n % beats + 1
end

--- How long to wait from `now` until the beat after n.
function M.waitAfter(start, interval, n, now)
    return math.max(0, M.timeOf(start, interval, n + 1) - now)
end

--- The tempo changed while running: a new start for the new interval that keeps the beat count
-- and puts the next beat one new interval after the last one played (at `last_time`, beat `last_n`).
function M.rebase(last_time, last_n, new_interval)
    return last_time - last_n * new_interval
end

--- The usual Italian name for a tempo (a rough guide; books differ a little).
local NAMES = {
    { 40, "Grave" }, { 60, "Largo" }, { 66, "Larghetto" }, { 76, "Adagio" },
    { 108, "Andante" }, { 120, "Moderato" }, { 168, "Allegro" }, { 200, "Presto" },
}
function M.tempoName(bpm)
    bpm = M.clampBpm(bpm)
    for _i, row in ipairs(NAMES) do
        if bpm < row[1] then return row[2] end
    end
    return "Prestissimo"
end

--- Frontlight pulse: what to flash to from the light's level now, so the flash always shows.
-- A dim or off light flashes bright; a bright light blinks dark.
function M.flashLevel(now_level, min, max)
    if now_level >= min + (max - min) * 0.6 then return min end
    return max
end

--- How long a light flash lasts: long on the bar's first beat, short on the others, never more than
-- half the time between beats (so each flash ends before the next).
M.FLASH_SHORT = 0.07
M.FLASH_LONG = 0.2
function M.flashSeconds(interval, long)
    local s = long and M.FLASH_LONG or M.FLASH_SHORT
    return math.min(s, interval * 0.5)
end

return M
