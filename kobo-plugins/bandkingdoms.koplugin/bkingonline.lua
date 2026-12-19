--[[--
Band Kingdoms online: two band members, each a kingdom (Northvale and Eastmere), through Band Chat &
Games' lobby (bconline.lua). A "move" is a whole turn: the state sent to the website is the whole
world after you press End turn, so the other player's Kobo shows it as it is, and a refused move
("the board changed") just shows the world as the website has it. Nothing is saved on the Kobo until
the turn is sent: close the game mid-turn and the turn starts again from the last sent state.

It is the ordinary game screen (bkinggame.lua) with these differences: you are always your own
side, you can only act on your own go (otherwise you see your map and a "waiting for…" panel),
End turn sends, the computer doesn't play, and the turn limit can't be passed (no Keep playing).
Honour system: the whole world, fog of war included, is in the state, as with any shared save.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Core = require("bkingcore")
local Font = require("ui/font")
local Game = require("bkinggame")
local InfoMessage = require("ui/widget/infomessage")
local Rules = require("bkingrules")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local Size = require("ui/size")
local T = require("ffi/util").template
local _ = require("gettext")

local Online = setmetatable({}, { __index = Game })
Online.__index = Online

local M = {}

local Pack = require("bkingpack")
local Turn = require("bkingturn")

-- (0.12.0) the packing and the order of play are plain Lua files now (bkingpack, bkingturn), shared with the Web Reader
M.pack = Pack.pack
M.unpack = Pack.unpack

--- A new online game's starting world: two people, the first player is Northvale.
function M.onlineState(settings)
    local o = settings and settings:readSetting("new_game") or {}
    local seed = ((os.time() + math.floor((os.clock() * 1e6) % 1e6)) % 2147483000) + 1
    return { s = M.pack(Turn.newOnlineWorld(o.turns, seed)) }
end

function M.newOnline(settings, host, g)
    local self = setmetatable({ settings = settings, host = host, online = g }, Online)
    self.no_keep = true
    local s = type(g.state) == "table" and M.unpack(g.state.s)
    if not s then
        self.broken = true
        s = Core.new{ seed = 1, sides = { { kind = "person" }, { kind = "person" } } }
    end
    self.s = s
    local me = host:me()
    self.me_side = (g.players and g.players[2] == me) and 2 or 1
    if g.players then
        for k = 1, 2 do
            if s.players[k] and g.players[k] then s.players[k].name = g.players[k] end
        end
    end
    self.fresh = true
    self.sel_id = nil
    return self
end

function Online:viewer() return self.me_side end
function Online:save() end

--- Redraw through the lobby, so its title and checks stay right.
function Online:refresh(mode)
    self.host:refresh(mode)
end

--- Is it your go, with the game still on?
function Online:mine()
    local s = self.s
    return not self.broken and not s.over and (s.current or 1) == self.me_side and self.host:canMove(self.online)
end

function Online:otherName()
    local s = self.s
    local o = self.me_side == 1 and 2 or 1
    return s.players[o] and s.players[o].name or "?"
end

--- Send the world as it now is, and the result if that ended the game.
function Online:send()
    local s = self.s
    if s.over then
        s.over.told = s.over.told or {}
        s.over.told[self.me_side] = true
    end
    self.host:sendMove(self.online, { s = M.pack(s) }, Turn.onlineResult(s))
end

--- This go is over: the other kingdom takes theirs, and after the second every city grows and builds.
function Online:endTurn()
    local s = self.s
    if s.over or not self:mine() then return end
    Turn.passOnline(s)
    self.sel_id, self.tile_id = nil, nil
    self:send()
    if s.over then UIManager:nextTick(function() self:showEnd() end) end
end

--- The game ended from a move in your own go (a capture): send it, then say so.
function Online:gameOverCheck()
    local s = self.s
    if s.over and not self.over_sent then
        self.over_sent = true
        self:send()
        UIManager:nextTick(function() self:showEnd() end)
    end
end

function Online:onTile(i, view)
    if (view and view.small) or self:mine() then return Game.onTile(self, i, view) end
    self:onTileInfo(i)
end

function Online:panel(width, height, frame)
    local s = self.s
    local group = VerticalGroup:new{ align = "left" }
    local function text(t, size, bold, gray)
        table.insert(group, TextBoxWidget:new{
            text = t, width = width, face = Font:getFace("cfont", size or 19), bold = bold,
            fgcolor = gray and Blitbuffer.COLOR_DARK_GRAY or nil,
        })
    end
    text(Core.turnLabel(s), 22, true)
    table.insert(group, VerticalSpan:new{ width = Size.padding.large })
    if self.broken then
        text(_("This game's saved world couldn't be read."), 20, true)
    elseif s.over then
        text(_("The game is over."), 20, true)
        text(_("⋯ → Final results"), 18, false, true)
    elseif self.host.s.pending then
        text(_("Sending your turn…"), 20, true)
    elseif (s.current or 1) == self.me_side then
        text(_("Just a moment…"), 20, true)
    else
        text(T(_("Waiting for %1's go…"), self:otherName()), 20, true)
        text(_("You can look round the map and read the scores; your move comes when they've ended their turn."), 18, false, true)
    end
    table.insert(group, VerticalSpan:new{ width = Size.padding.large })
    for owner, p in ipairs(s.players) do
        text(T("%1: %2", p.name, Core.score(s, owner)), 19, owner == self.me_side)
    end
    return group
end

function Online:build(w, h, frame)
    self.frame = frame
    local s = self.s
    if not self.broken and not self.turn_begun and self:mine() then
        self.turn_begun = true
        UIManager:nextTick(function()
            if s.turn == 1 and #s.cities == 0 then
                UIManager:show(InfoMessage:new{
                    text = T(_("Online game: you are %1, %2 is %3.\n\nYour settlers are ready: tap Found city, then explore. When you've finished your go, tap End turn: %3 then takes theirs on their Kobo."),
                        s.players[self.me_side].name, self:otherName(), self:otherName()),
                })
            end
            self:startOfTurn()
        end)
    elseif s.over and not (s.over.told and s.over.told[self.me_side]) and not self.end_shown then
        self.end_shown = true
        s.over.told = s.over.told or {}
        s.over.told[self.me_side] = true
        UIManager:nextTick(function() self:showEnd() end)
    end
    return Game.build(self, w, h, frame)
end

function Online:menuItems(frame)
    local items = {}
    local s = self.s
    if s.over then table.insert(items, { text = _("Final results"), callback = function() self:showEnd() end }) end
    table.insert(items, { text = _("Whole map"), callback = function() self:showWholeMap() end })
    table.insert(items, { text = _("Scores"), callback = function() self:showScores() end })
    if self:mine() then
        table.insert(items, { text = _("Cities…"), callback = function() self:showCities() end })
    end
    for _i, item in ipairs(self.host:gameMenuItems(self.online)) do table.insert(items, item) end
    return items
end

return M
