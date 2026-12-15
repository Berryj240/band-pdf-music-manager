--[[--
Band 80s Games: Snake (from Band Snake 0.1.0). Rules in b80snakecore.lua; the console
(b80console.lua) runs the clock and the buttons.

Arrows steer (swipes on the field too); A, B and Start all pause and go on; an arrow starts a
paused game heading that way, or a new one after a crash.

Saved under "snake" in koreader/settings/band80s.lua (the shape Band Snake used):
    { state = b80snakecore state (always saved paused), speed = "slow" | "normal" | "fast",
      wrap = bool, best = { ["<speed>/<walls|wrap>"] = score }, played = n }
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("b80snakecore")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local SPEEDS = {
    { id = "slow", name = _("Slow"), seconds = 0.5 },
    { id = "normal", name = _("Normal"), seconds = 0.33 },
    { id = "fast", name = _("Fast"), seconds = 0.22 },
}

local function speedOf(id)
    for _i, sp in ipairs(SPEEDS) do
        if sp.id == id then return sp end
    end
    return SPEEDS[2]
end

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
local GRAY = Blitbuffer.COLOR_GRAY

local Snake = {
    id = "snake",
    name = _("Snake"),
    aliases = { a = "start", b = "start" },
    rules = _([[Steer the snake to the round food. Each one eaten makes it a square longer. Don't hit the walls or the snake itself.

Steer with the arrows on the left (or swipe on the field). START, A or B (or a tap on the field) pauses the game and starts it again; an arrow starts it too, heading that way.

⋯ menu: New game, Speed (Slow, Normal, Fast), Walls or Wrap around (going off one side comes back on the other), Your best scores, Change game.

The snake only moves while the game is on screen: Back to music, the ⋯ menu, the 80s Games list and the Kobo going to sleep all pause it.]]),
}
Snake.__index = Snake

function Snake.new(saved, console)
    local self = setmetatable({ saved = saved, console = console }, Snake)
    if type(saved.best) ~= "table" then saved.best = {} end
    self.speed = speedOf(saved.speed).id
    self.wrap = saved.wrap == true
    self.s = Core.valid(saved.state) and saved.state or Core.new()
    return self
end

function Snake:interval() return speedOf(self.speed).seconds end
function Snake:isOver() return self.s.over end

function Snake:bestKey() return self.speed .. "/" .. (self.wrap and "wrap" or "walls") end
function Snake:best() return tonumber(self.saved.best[self:bestKey()]) or 0 end

function Snake:newGame()
    self.s = Core.new()
    self.started = false
    self.new_best = false
end

function Snake:starts(what) return Core.DIRS[what] ~= nil end

function Snake:press(what, running)
    if not Core.DIRS[what] then return false end
    self.started = true
    if not running then
        -- starting (or going on) in the direction pressed, when it can go that way at once
        if Core.canGo(self.s, what) then
            self.s.queue = {}
            Core.turn(self.s, what)
        end
        return true
    end
    Core.turn(self.s, what)
    return false
end

function Snake:step()
    self.started = true
    local res = Core.step(self.s, self.wrap)
    if res == "dead" or res == "won" then return "end" end
    if res == "eat" then return "status" end
end

function Snake:finish()
    self.saved.played = (tonumber(self.saved.played) or 0) + 1
    if self.s.score > self:best() then
        self.saved.best[self:bestKey()] = self.s.score
        self.new_best = true
    end
end

function Snake:data()
    self.saved.state = self.s
    self.saved.speed = self.speed
    self.saved.wrap = self.wrap
    return self.saved
end

function Snake:statusText(running)
    local s = self.s
    local score = T(_("Score %1   Best %2"), s.score, math.max(self:best(), s.score))
    local hint
    if s.won then
        hint = _("The snake fills the field: you've won! Tap an arrow to play again.")
    elseif s.over then
        hint = self.new_best and _("Game over, and a new best! Tap an arrow to play again.")
            or _("Game over. Tap an arrow to play again.")
    elseif running then
        hint = T(_("%1 speed"), speedOf(self.speed).name)
    elseif s.score == 0 and #s.snake == 3 and not self.started then
        hint = _("Tap an arrow or START to begin.")
    else
        hint = _("Paused. Tap an arrow or START to go on.")
    end
    return score, hint
end

function Snake:captions(running)
    local word = running and _("Pause") or (self.s.over and _("Play again") or _("Go"))
    return { a = word, b = word, start = word }
end

function Snake:paint(bb, x, y, size)
    local s = self.s
    local n = s.n
    local cell = math.floor((size - 8) / n)
    local board = cell * n
    local ox = x + math.floor((size - board) / 2)
    local oy = y + math.floor((size - board) / 2)
    -- The edge: solid black with walls, thin when the snake wraps around.
    local edge = self.wrap and math.max(2, math.floor(cell / 16)) or math.max(4, math.floor(cell / 8))
    bb:paintBorder(ox - edge, oy - edge, board + 2 * edge, board + 2 * edge, edge, BLACK)
    local gap = math.max(2, math.floor(cell / 10))
    local function sq(px, py) return ox + (px - 1) * cell, oy + (py - 1) * cell end
    -- the food: a black ring with a dot in it (0.4.0: black and white only, and drawn from rectangles:
    -- paintCircle put shapes in the wrong place on a Kobo Libra)
    if s.food then
        local fx, fy = sq(s.food[1], s.food[2])
        local r = math.floor(cell / 2 - gap)
        local cx, cy = fx + math.floor(cell / 2), fy + math.floor(cell / 2)
        local t = math.max(2, gap)
        local inner = r - t
        local dot = math.floor(r / 3)
        for dy = -r, r do
            local w = math.floor(math.sqrt(r * r - dy * dy) + 0.5)
            if math.abs(dy) > inner then
                bb:paintRect(cx - w, cy + dy, 2 * w + 1, 1, BLACK)
            else
                local wi = math.floor(math.sqrt(inner * inner - dy * dy) + 0.5)
                bb:paintRect(cx - w, cy + dy, w - wi, 1, BLACK)
                bb:paintRect(cx + wi + 1, cy + dy, w - wi, 1, BLACK)
                if math.abs(dy) <= dot then
                    local wd = math.floor(math.sqrt(dot * dot - dy * dy) + 0.5)
                    bb:paintRect(cx - wd, cy + dy, 2 * wd + 1, 1, BLACK)
                end
            end
        end
    end
    -- the snake: squares joined to their neighbours, so it reads as one body
    for i, p in ipairs(s.snake) do
        local px, py = sq(p[1], p[2])
        bb:paintRect(px + gap, py + gap, cell - 2 * gap, cell - 2 * gap, BLACK)
        local q = s.snake[i + 1]
        if q and math.abs(q[1] - p[1]) + math.abs(q[2] - p[2]) == 1 then
            local qx, qy = sq(q[1], q[2])
            local lx, ly = math.min(px, qx), math.min(py, qy)
            if q[1] ~= p[1] then
                bb:paintRect(lx + gap, ly + gap, cell * 2 - 2 * gap, cell - 2 * gap, BLACK)
            else
                bb:paintRect(lx + gap, ly + gap, cell - 2 * gap, cell * 2 - 2 * gap, BLACK)
            end
        end
    end
    -- the head: white eyes looking the way it's going (a cross when it has crashed)
    local h = s.snake[1]
    if h then
        local hx, hy = sq(h[1], h[2])
        local e = math.max(3, math.floor(cell / 6))
        local c1, c2 = math.floor(cell * 0.3), math.floor(cell * 0.7)
        local d = Core.DIRS[s.dir]
        local ex1, ey1, ex2, ey2
        if d[1] ~= 0 then
            local ex = d[1] > 0 and c2 or c1
            ex1, ey1, ex2, ey2 = ex, c1, ex, c2
        else
            local ey = d[2] > 0 and c2 or c1
            ex1, ey1, ex2, ey2 = c1, ey, c2, ey
        end
        if s.over and not s.won then
            for k = gap, cell - gap do
                bb:paintRect(hx + k - 2, hy + k - 2, 4, 4, WHITE)
                bb:paintRect(hx + cell - k - 2, hy + k - 2, 4, 4, WHITE)
            end
        else
            bb:paintRect(hx + ex1 - math.floor(e / 2), hy + ey1 - math.floor(e / 2), e, e, WHITE)
            bb:paintRect(hx + ex2 - math.floor(e / 2), hy + ey2 - math.floor(e / 2), e, e, WHITE)
        end
    end
end

function Snake:menuItems(console)
    local ButtonDialog = require("ui/widget/buttondialog")
    local InfoMessage = require("ui/widget/infomessage")
    return {
        {
            text = T(_("Speed: %1"), speedOf(self.speed).name),
            callback = function()
                local dialog
                local rows = {}
                for _i, sp in ipairs(SPEEDS) do
                    table.insert(rows, { {
                        text = (sp.id == self.speed and "✓ " or "") .. sp.name,
                        callback = function()
                            UIManager:close(dialog)
                            self.speed = sp.id
                            console:save()
                            console:refreshAll()
                        end,
                    } })
                end
                dialog = ButtonDialog:new{ title = _("Speed"), title_align = "center", buttons = rows, width_factor = 0.4 }
                UIManager:show(dialog)
            end,
        },
        {
            text = self.wrap and _("Edges: wrap around (change to walls)") or _("Edges: walls (change to wrap around)"),
            callback = function()
                self.wrap = not self.wrap
                console:save()
                console:refreshAll()
            end,
        },
        {
            text = _("Your best scores"),
            callback = function()
                local lines = {}
                for _i, sp in ipairs(SPEEDS) do
                    local walls = tonumber(self.saved.best[sp.id .. "/walls"]) or 0
                    local wrap = tonumber(self.saved.best[sp.id .. "/wrap"]) or 0
                    table.insert(lines, T(_("%1: %2 with walls, %3 wrapping around"), sp.name, walls, wrap))
                end
                table.insert(lines, "")
                table.insert(lines, T(_("Games played: %1"), tonumber(self.saved.played) or 0))
                UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
            end,
        },
    }
end

return Snake
