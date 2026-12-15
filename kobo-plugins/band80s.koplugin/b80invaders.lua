--[[--
Band 80s Games: Sky Raiders. Rules in b80invcore.lua; the console (b80console.lua) runs the
clock and the buttons.

◀ ▶ move the cannon a square (swipes on the field too), A or B fires, START pauses and goes on.
The invaders, the cannon and the mystery ship are our own little pictures, drawn square by
square (no copies of the arcade's).

Saved under "invaders" in koreader/settings/band80s.lua:
    { state = b80invcore state (always saved paused), speed = "slow" | "normal" | "fast",
      best = { [speed] = score }, played = n }
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("b80invcore")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local SPEEDS = {
    { id = "slow", name = _("Slow"), seconds = 0.33 },
    { id = "normal", name = _("Normal"), seconds = 0.25 },
    { id = "fast", name = _("Fast"), seconds = 0.18 },
}

local function speedOf(id)
    for _i, sp in ipairs(SPEEDS) do
        if sp.id == id then return sp end
    end
    return SPEEDS[2]
end

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
-- Only black and white (0.4.0): e-ink's quick refresh shows no greys, so grey things vanished.

-- Little pictures, 8 wide (two leg positions each).
local SPRITES = {
    { -- kind 1 (top row)
        { "...##...", "..####..", ".##..##.", "########", "..#..#..", ".#.##.#." },
        { "...##...", "..####..", ".##..##.", "########", ".#.##.#.", "#......#" },
    },
    { -- kind 2
        { ".#....#.", "..####..", ".######.", "##.##.##", "########", "#.#..#.#" },
        { ".#....#.", "#.####.#", "########", "##.##.##", ".######.", ".#....#." },
    },
    { -- kind 3
        { "..####..", ".######.", "##.##.##", "########", ".##..##.", "##....##" },
        { "..####..", ".######.", "##.##.##", "########", "..#..#..", ".#.##.#." },
    },
}
local CANNON = { "....#....", "...###...", ".#######.", "#########", "#########" }
local UFO = { "...####...", ".########.", "##.#..#.##", ".###..###." }
local BOOM = { "#..#..#", ".#.#.#.", "..###..", "###.###", "..###..", ".#.#.#.", "#..#..#" }

-- Draw a picture centred in a cell-sized box (px, py, box), as big as fits with a margin.
local function sprite(bb, rows, px, py, box, c, fill)
    local sw, sh = #rows[1], #rows
    local u = math.max(1, math.floor(box * (fill or 0.8) / sw))
    local ox = px + math.floor((box - u * sw) / 2)
    local oy = py + math.floor((box - u * sh) / 2)
    for j, line in ipairs(rows) do
        local i = 1
        while i <= sw do
            if line:sub(i, i) == "#" then
                local k = i
                while k < sw and line:sub(k + 1, k + 1) == "#" do k = k + 1 end
                bb:paintRect(ox + (i - 1) * u, oy + (j - 1) * u, (k - i + 1) * u, u, c)
                i = k + 1
            else
                i = i + 1
            end
        end
    end
end

local Invaders = {
    id = "invaders",
    name = _("Sky Raiders"),
    rules = _([[Stop the invaders before they land. They march from side to side, stepping down a row at each edge, and get faster as fewer are left.

◀ ▶ (the arrows on the left, or a swipe on the field) move your cannon at the bottom. A or B fires (one shot at a time). START (or a tap on the field) pauses and goes on.

Hide under the four shields: bombs and your own shots wear them away. Top row 30 points, middle rows 20, bottom rows 10; the mystery ship along the top 50 to 300. Three cannons; a cleared wave brings the next, a little lower.

⋯ menu: New game, Speed (Slow, Normal, Fast), Your best scores, Change game.]]),
}
Invaders.__index = Invaders

function Invaders.new(saved, console)
    local self = setmetatable({ saved = saved, console = console }, Invaders)
    if type(saved.best) ~= "table" then saved.best = {} end
    self.speed = speedOf(saved.speed).id
    self.s = Core.valid(saved.state) and saved.state or Core.new()
    return self
end

function Invaders:interval() return speedOf(self.speed).seconds end
function Invaders:isOver() return self.s.over end
function Invaders:best() return tonumber(self.saved.best[self.speed]) or 0 end

function Invaders:newGame()
    self.s = Core.new()
    self.started = false
    self.new_best = false
end

function Invaders:starts(what)
    return what == "left" or what == "right" or what == "a" or what == "b"
end

function Invaders:press(what, _running)
    self.started = true
    if what == "left" or what == "right" then return Core.move(self.s, what) end
    if what == "a" or what == "b" then return Core.fire(self.s) end
    return false
end

function Invaders:step()
    self.started = true
    local wave, lives = self.s.wave, self.s.lives
    local res = Core.step(self.s)
    if res == "over" then return "end" end
    if res == "score" then
        return (self.s.wave ~= wave or self.s.lives ~= lives) and "clean" or "status"
    end
end

function Invaders:finish()
    self.saved.played = (tonumber(self.saved.played) or 0) + 1
    if self.s.score > self:best() then
        self.saved.best[self.speed] = self.s.score
        self.new_best = true
    end
end

function Invaders:data()
    self.saved.state = self.s
    self.saved.speed = self.speed
    return self.saved
end

function Invaders:statusText(running)
    local s = self.s
    local score = T(_("Score %1   Best %2"), s.score, math.max(self:best(), s.score))
    local hint
    if s.over then
        local why = s.invaded and _("The invaders have landed.") or _("Game over.")
        hint = why .. " " .. (self.new_best and _("A new best! ") or "") .. _("Tap START to play again.")
    elseif running then
        hint = T(_("Wave %1 · cannons left: %2"), s.wave, s.lives)
    elseif not self.started and s.score == 0 and s.ticks == 0 then
        hint = _("Tap START, A or B to begin.")
    else
        hint = T(_("Paused (wave %1, cannons left: %2). Tap START to go on."), s.wave, s.lives)
    end
    return score, hint
end

function Invaders:captions(running)
    return { a = _("Fire"), b = _("Fire"), start = running and _("Pause") or (self.s.over and _("Play again") or _("Go")) }
end

function Invaders:paint(bb, x, y, size)
    local s = self.s
    local cell = math.floor((size - 8) / s.w)
    local board = cell * s.w
    local ox = x + math.floor((size - board) / 2)
    local oy = y + math.floor((size - board) / 2)
    local edge = math.max(2, math.floor(cell / 16))
    bb:paintBorder(ox - edge, oy - edge, board + 2 * edge, board + 2 * edge, edge, BLACK)
    local function sq(px, py) return ox + (px - 1) * cell, oy + (py - 1) * cell end
    -- what each square shows (so only the squares that changed get refreshed); several things in one
    -- square add up to one signature
    local cells = {}
    local function note(cx, cy, sig)
        local k = cx .. "," .. cy
        local e = cells[k]
        if e then
            e[1] = e[1] .. "+" .. sig
        else
            local px, py = sq(cx, cy)
            cells[k] = { sig, px, py, cell, cell }
        end
    end
    -- the ground under the cannon
    local gt = math.max(2, math.floor(cell / 12))
    bb:paintRect(ox, oy + board - gt, board, gt, BLACK)
    -- shields: black, with bites taken out of them as they're hit
    for k, hits in pairs(s.shields) do
        local cx, cy = k:match("^(%d+),(%d+)$")
        cx, cy = tonumber(cx), tonumber(cy)
        if cx and cy then
            local px, py = sq(cx, cy)
            bb:paintRect(px, py + math.floor(cell * 0.15), cell, math.floor(cell * 0.85), BLACK)
            if hits < 3 then
                local b = math.floor(cell / 4)
                bb:paintRect(px + b, py + math.floor(cell * 0.15), b, b, WHITE)
                if hits < 2 then
                    bb:paintRect(px + 2 * b, py + cell - b, b, b, WHITE)
                    bb:paintRect(px, py + math.floor(cell * 0.5), b, b, WHITE)
                end
            end
            note(cx, cy, "s" .. hits)
        end
    end
    for _i, a in ipairs(s.aliens) do
        local px, py = sq(a[1], a[2])
        local frames = SPRITES[a[3]] or SPRITES[3]
        sprite(bb, frames[s.frame + 1] or frames[1], px, py, cell, BLACK, 0.78)
        note(a[1], a[2], "a" .. a[3] .. s.frame)
    end
    if s.ufo then
        local px, py = sq(s.ufo[1], 1)
        sprite(bb, UFO, px, py, cell, BLACK, 0.95)
        note(s.ufo[1], 1, "u")
    end
    if s.shot then
        local px, py = sq(s.shot[1], s.shot[2])
        local w = math.max(3, math.floor(cell / 10))
        bb:paintRect(px + math.floor((cell - w) / 2), py + math.floor(cell * 0.15), w, math.floor(cell * 0.7), BLACK)
        note(s.shot[1], s.shot[2], "shot")
    end
    for _i, b in ipairs(s.bombs) do
        local px, py = sq(b[1], b[2])
        local w = math.max(3, math.floor(cell / 9))
        local seg = math.floor(cell / 4)
        local mx = px + math.floor(cell / 2)
        -- a zigzag
        bb:paintRect(mx - w, py + math.floor(cell * 0.1), w, seg, BLACK)
        bb:paintRect(mx, py + math.floor(cell * 0.1) + seg, w, seg, BLACK)
        bb:paintRect(mx - w, py + math.floor(cell * 0.1) + 2 * seg, w, seg, BLACK)
        note(b[1], b[2], "bomb")
    end
    if not (s.respawn > 0 or (s.over and not s.invaded and s.lives <= 0)) then
        local px, py = sq(s.cannon, s.h)
        sprite(bb, CANNON, px, py, cell, BLACK, 0.9)
        note(s.cannon, s.h, "c")
    end
    for _i, b in ipairs(s.boom) do
        local px, py = sq(b[1], b[2])
        sprite(bb, BOOM, px, py, cell, BLACK, 0.8)
        note(b[1], b[2], "boom")
    end
    -- cannons left, small and hollow-looking, in the top-left corner
    local lw = math.floor(cell * 0.6)
    for i = 1, math.max(0, s.lives - 1) do
        local px, py = ox + (i - 1) * lw + 2, oy + 2
        sprite(bb, CANNON, px, py, math.floor(cell * 0.55), BLACK, 0.9)
    end
    cells.lives = { "l" .. s.lives, ox, oy, math.max(1, 3 * lw + 4), math.floor(cell * 0.55) + 4 }
    if self.console and self.console.noteCells then self.console:noteCells(cells) end
end

function Invaders:menuItems(console)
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
            text = _("Your best scores"),
            callback = function()
                local lines = {}
                for _i, sp in ipairs(SPEEDS) do
                    table.insert(lines, T(_("%1: %2"), sp.name, tonumber(self.saved.best[sp.id]) or 0))
                end
                table.insert(lines, "")
                table.insert(lines, T(_("Games played: %1"), tonumber(self.saved.played) or 0))
                UIManager:show(InfoMessage:new{ text = table.concat(lines, "\n") })
            end,
        },
    }
end

return Invaders
