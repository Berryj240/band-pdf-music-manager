--[[--
Band Draughts: runs a computer player's search without ever holding up the screen.

The search runs as a coroutine in short slices (~60 ms), with the screen free in between,
so taps and "Back to music" are never held up. Used by Draughts (from the kids' Games plugin).

    local t = Think.new()
    t:run(function(opts) return best, info end, seconds, function(best, info) ... end)
        -- opts.yield(): call often (every few hundred positions); pauses when the slice is used up
        -- opts.deadline(): true once `seconds` have gone; finish with the best found so far
        -- the callback is never called after cancel()
    t:cancel()   -- forget the current search (Take back, New game, leaving the game)
    t.thinking   -- true while a search is running
]]

local UIManager = require("ui/uimanager")
local logger = require("logger")
local time = require("ui/time")

local SLICE_S = 0.06

local Think = {}
Think.__index = Think

function Think.new()
    return setmetatable({ token = 0, thinking = false }, Think)
end

function Think:cancel()
    self.token = self.token + 1
    self.thinking = false
end

--- fallback(): something to return if the search itself fails (never leave a player stuck).
function Think:run(job, seconds, done, fallback)
    self:cancel()
    local token = self.token
    self.thinking = true
    local started = time.now()
    local slice_start = started
    local limit = time.s(seconds or 5)
    local slice = time.s(SLICE_S)
    local co = coroutine.create(function()
        return job({
            yield = function()
                if time.now() - slice_start >= slice then coroutine.yield() end
            end,
            deadline = function() return time.now() - started >= limit end,
        })
    end)
    local function finish(a, b)
        if token ~= self.token then return end
        self.thinking = false
        done(a, b)
    end
    local function step()
        if token ~= self.token then return end -- cancelled: just drop the coroutine
        slice_start = time.now()
        local ok, a, b = coroutine.resume(co)
        if not ok then
            logger.warn("Band Draughts: the computer failed:", a)
            finish(fallback and fallback() or nil, { error = true })
        elseif coroutine.status(co) == "dead" then
            b = type(b) == "table" and b or {}
            b.seconds = time.to_s(time.now() - started)
            finish(a, b)
        else
            UIManager:scheduleIn(0.005, step)
        end
    end
    UIManager:nextTick(step)
end

return Think
