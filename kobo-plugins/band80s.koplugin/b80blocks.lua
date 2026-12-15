--[[--
Band 80s Games: Blocks, a falling-block game. Rules in b80blockscore.lua; the console
(b80console.lua) runs the clock and the buttons.

◀ ▶ move, ▼ down a row, ▲ drops it to the bottom, A turns it clockwise, B anticlockwise, START
pauses. Swipes on the field do the same as the arrows. The well is drawn on the left of the
square field with the next piece beside it; a light outline shows where the piece will land.

Saved under "blocks" in koreader/settings/band80s.lua:
    { state = b80blockscore state (always saved paused), speed = "slow" | "normal" | "fast",
      start_level = n, best = { [speed] = score }, played = n }
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("b80blockscore")
local Font = require("ui/font")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local SPEEDS = {
    { id = "slow", name = _("Slow"), factor = 1.35 },
    { id = "normal", name = _("Normal"), factor = 1.0 },
    { id = "fast", name = _("Fast"), factor = 0.75 },
}
local START_LEVELS = { 1, 3, 5, 8 }

local function speedOf(id)
    for _i, sp in ipairs(SPEEDS) do
        if sp.id == id then return sp end
    end
    return SPEEDS[2]
end

local BLACK = Blitbuffer.COLOR_BLACK
local WHITE = Blitbuffer.COLOR_WHITE
-- One square of shape k. Only black and white (0.4.0): e-ink's quick refresh can't show greys, so grey
-- squares vanished. The seven shapes are told apart by patterns instead.
local function stripes(bb, x, y, w, h, b, across)
    local step = b * 2
    if across then
        for yy = y, y + h - 1, step do bb:paintRect(x, yy, w, math.min(b, y + h - yy), BLACK) end
    else
        for xx = x, x + w - 1, step do bb:paintRect(xx, y, math.min(b, x + w - xx), h, BLACK) end
    end
end

local function square(bb, x, y, c, k)
    local g = math.max(1, math.floor(c / 14))
    local inner = c - 2 * g
    local b = math.max(2, math.floor(c / 10))
    local px, py = x + g, y + g
    if k == 1 then          -- I: solid black
        bb:paintRect(px, py, inner, inner, BLACK)
    elseif k == 2 then      -- O: hollow (a frame)
        bb:paintBorder(px, py, inner, inner, b, BLACK)
    elseif k == 3 then      -- T: frame with a black dot
        bb:paintBorder(px, py, inner, inner, b, BLACK)
        local m = math.floor(inner / 3)
        bb:paintRect(px + m, py + m, inner - 2 * m, inner - 2 * m, BLACK)
    elseif k == 4 then      -- S: frame with stripes across
        bb:paintBorder(px, py, inner, inner, b, BLACK)
        stripes(bb, px + b, py + b + b, inner - 2 * b, inner - 3 * b, b, true)
    elseif k == 5 then      -- Z: frame with stripes down
        bb:paintBorder(px, py, inner, inner, b, BLACK)
        stripes(bb, px + b + b, py + b, inner - 3 * b, inner - 2 * b, b, false)
    elseif k == 6 then      -- J: black with a white middle
        bb:paintRect(px, py, inner, inner, BLACK)
        local m = math.floor(inner / 4)
        bb:paintRect(px + m, py + m, inner - 2 * m, inner - 2 * m, WHITE)
    else                    -- L: chequered
        bb:paintBorder(px, py, inner, inner, math.max(1, math.floor(b / 2)), BLACK)
        local n = 3
        local q = math.floor(inner / n)
        for r = 0, n - 1 do
            for col = 0, n - 1 do
                if (r + col) % 2 == 0 then bb:paintRect(px + col * q, py + r * q, q, q, BLACK) end
            end
        end
    end
end

-- Where the piece will land: a dotted black outline (a grey one vanished on e-ink).
local function dotted(bb, x, y, w, h, t)
    local dash = t * 2
    for xx = x, x + w - 1, dash * 2 do
        local l = math.min(dash, x + w - xx)
        bb:paintRect(xx, y, l, t, BLACK)
        bb:paintRect(xx, y + h - t, l, t, BLACK)
    end
    for yy = y, y + h - 1, dash * 2 do
        local l = math.min(dash, y + h - yy)
        bb:paintRect(x, yy, t, l, BLACK)
        bb:paintRect(x + w - t, yy, t, l, BLACK)
    end
end


local Blocks = {
    id = "blocks",
    name = _("Blocks"),
    rules = _([[Falling blocks: fit the pieces together to fill whole rows across the well. A full row disappears; clear several at once for more points (100, 300, 500, 800 times the level). The game ends when the pieces pile up to the top.

◀ ▶ move the piece, ▼ moves it down a row, ▲ drops it all the way. A (alto clef) turns it clockwise, B (bass clef) anticlockwise. START (or a tap on the field) pauses and goes on. Swipes on the field work like the arrows.

A dotted outline shows where the piece will land, and the next piece waits beside the well. Every 10 rows the level goes up and the pieces fall faster. A piece that lands can still be slid for a moment before it settles.

⋯ menu: New game, Speed (Slow, Normal, Fast), Starting level, Your best scores, Change game.]]),
}
Blocks.__index = Blocks

function Blocks.new(saved, console)
    local self = setmetatable({ saved = saved, console = console }, Blocks)
    if type(saved.best) ~= "table" then saved.best = {} end
    self.speed = speedOf(saved.speed).id
    self.start_level = tonumber(saved.start_level) or 1
    self.s = Core.valid(saved.state) and saved.state or Core.new(self.start_level)
    return self
end

function Blocks:interval()
    return Core.interval(self.s.level) * speedOf(self.speed).factor
end

function Blocks:isOver() return self.s.over end
function Blocks:best() return tonumber(self.saved.best[self.speed]) or 0 end

function Blocks:newGame()
    self.s = Core.new(self.start_level)
    self.started = false
    self.new_best = false
end

-- Any button starts a paused game (the press itself only starts it).
function Blocks:starts(what)
    return what == "left" or what == "right" or what == "up" or what == "down" or what == "a" or what == "b"
end

function Blocks:press(what, running)
    self.started = true
    if not running then return false end
    local s = self.s
    if what == "left" or what == "right" then return Core.shift(s, what) end
    if what == "a" then return Core.turn(s, 1) end
    if what == "b" then return Core.turn(s, -1) end
    local lines = s.lines
    if what == "down" then
        local res = Core.softDrop(s)
        if res == "settled" then return s.lines ~= lines and "clean" or "status" end
        return res and true
    end
    if what == "up" then
        if not Core.hardDrop(s) then return false end
        return s.lines ~= lines and "clean" or "status"
    end
    return false
end

function Blocks:step()
    self.started = true
    local lines = self.s.lines
    local res = Core.step(self.s)
    if res == "over" then return "end" end
    if res == "settled" then return self.s.lines ~= lines and "clean" or "status" end
end

function Blocks:finish()
    self.saved.played = (tonumber(self.saved.played) or 0) + 1
    if self.s.score > self:best() then
        self.saved.best[self.speed] = self.s.score
        self.new_best = true
    end
end

function Blocks:data()
    self.saved.state = self.s
    self.saved.speed = self.speed
    self.saved.start_level = self.start_level
    return self.saved
end

function Blocks:statusText(running)
    local s = self.s
    local score = T(_("Score %1   Best %2"), s.score, math.max(self:best(), s.score))
    local hint
    if s.over then
        hint = (self.new_best and _("Game over, and a new best! ") or _("Game over. ")) .. _("Tap START to play again.")
    elseif running then
        hint = T(_("Level %1 · rows %2"), s.level, s.lines)
    elseif not self.started and s.score == 0 and s.lines == 0 then
        hint = _("Tap START or any button to begin.")
    else
        hint = T(_("Paused (level %1, rows %2). Tap START to go on."), s.level, s.lines)
    end
    return score, hint
end

function Blocks:captions(running)
    return { a = _("Turn right"), b = _("Turn left"), start = running and _("Pause") or (self.s.over and _("Play again") or _("Go")) }
end

function Blocks:paint(bb, x, y, size)
    local s = self.s
    local c = math.floor((size - 8) / s.h)
    local well_w, well_h = c * s.w, c * s.h
    local edge = math.max(3, math.floor(c / 8))
    -- the well a little left of centre, the next piece in the space to its right
    local side_w = size - well_w - 2 * edge
    local ox = x + math.floor(side_w * 0.3) + edge
    local oy = y + math.floor((size - well_h) / 2)
    bb:paintBorder(ox - edge, oy - edge, well_w + 2 * edge, well_h + 2 * edge, edge, BLACK)
    -- what each square of the well shows (so only the squares that changed get refreshed)
    local cells = {}
    local function note(col, r, sig)
        cells[col .. "," .. r] = { sig, ox + (col - 1) * c, oy + (r - 1) * c, c, c }
    end
    for r = 1, s.h do
        local row = s.grid[r]
        for col = 1, s.w do
            local k = row[col]
            if k ~= 0 then
                square(bb, ox + (col - 1) * c, oy + (r - 1) * c, c, k)
                note(col, r, "k" .. k)
            end
        end
    end
    local p = s.piece
    if p and not s.over then
        -- where it will land: a dotted outline
        local gy = Core.dropY(s)
        if gy and gy ~= p.y then
            for _i, q in ipairs(Core.cells(p.k, p.r)) do
                local cy = gy + q[2]
                if cy >= 1 then
                    dotted(bb, ox + (p.x + q[1] - 1) * c + 3, oy + (cy - 1) * c + 3, c - 6, c - 6,
                        math.max(2, math.floor(c / 12)))
                    note(p.x + q[1], cy, "ghost")
                end
            end
        end
        for _i, q in ipairs(Core.cells(p.k, p.r)) do
            local cy = p.y + q[2]
            if cy >= 1 then
                square(bb, ox + (p.x + q[1] - 1) * c, oy + (cy - 1) * c, c, p.k)
                note(p.x + q[1], cy, "p" .. p.k)
            end
        end
    end
    -- the next piece
    local nx = ox + well_w + edge + math.max(c, math.floor((x + size - (ox + well_w + edge) - 4 * c) / 2))
    local ny = oy + c
    local label = TextWidget:new{ text = _("Next"), face = Font:getFace("cfont", 18), bold = true }
    label:paintTo(bb, nx, ny)
    local lh = label:getSize().h
    label:free()
    if s.next then
        local sh = Core.SHAPES[s.next]
        for _i, q in ipairs(Core.cells(s.next, 0)) do
            square(bb, nx + q[1] * c + (sh.n == 2 and c or 0), ny + lh + c + q[2] * c, c, s.next)
        end
    end
    cells.next = { "n" .. tostring(s.next), nx, ny + lh, 6 * c, 5 * c }
    if self.console and self.console.noteCells then self.console:noteCells(cells) end
end

function Blocks:menuItems(console)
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
            text = T(_("Starting level: %1"), self.start_level),
            callback = function()
                local dialog
                local rows = {}
                for _i, lv in ipairs(START_LEVELS) do
                    table.insert(rows, { {
                        text = (lv == self.start_level and "✓ " or "") .. T(_("Level %1"), lv),
                        callback = function()
                            UIManager:close(dialog)
                            self.start_level = lv
                            -- takes effect at once if nothing has happened yet in this game
                            if self.s.score == 0 and self.s.lines == 0 then self:newGame() end
                            console:save()
                            console:refreshAll()
                        end,
                    } })
                end
                dialog = ButtonDialog:new{ title = _("Starting level"), title_align = "center", buttons = rows,
                    width_factor = 0.4 }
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

return Blocks
