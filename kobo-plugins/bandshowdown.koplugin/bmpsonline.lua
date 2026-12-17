--[[--
Mouthpiece Showdown online: two band members on their own devices, through Band Tools & Games' lobby
(bconline.lua: challenges, whose turn it is, moves to and from the band website).

The lobby's game state is a bmpscore game (ids only, a few hundred characters):
    side "you"  = the lobby's first player (g.players[1]), who picks first,
    side "kobo" = the second player (g.players[2]).
One move = one round: the player whose turn it is picks a category; the round is played on their device
(bmpscore.play), the new state is sent, and the turn stays with them if they won (keep_turn), else
passes to the other player, just as the lobby expects. A finished game is sent as the move's result
{winner = name | nil, reason = "cards"}. Short games (30 rounds) always. The deck is the challenger's (their ⋯ → Deck), kept for a rematch.

Both players see each round: when a state arrives with more rounds than this device has shown for that game,
the round is shown face up first (both cards, the category in black) with "Next card"; which rounds were seen
is kept in the plugin's settings ("online_seen" {game id: rounds}), so a reopened game doesn't show it again.
The state is shared, so in principle a device could read the other's cards; the screen only ever shows your
own top card and the cards already played.
]]

local Cards = require("bmpscards")
local Core = require("bmpscore")
local T = require("ffi/util").template
local _ = require("gettext")

local M = {}

--- A new online game's state (the lobby asks when a challenge is made, and for a rematch).
--- A rematch keeps the game's deck; a new challenge uses the deck chosen in the ⋯ menu.
function M.onlineState(settings, prev)
    local deck = type(prev) == "table" and prev.deck or nil
    if not Cards.DECK_BY_ID[deck] then
        local s = settings and settings:readSetting("showdown")
        deck = type(s) == "table" and s.deck or nil
    end
    return Core.newGame(Core.SHORT_ROUNDS, nil, deck)
end

local function copy(t)
    if type(t) ~= "table" then return t end
    local out = {}
    for k, v in pairs(t) do out[k] = copy(v) end
    return out
end

local View = {}
View.__index = View

--- game_mod = bmpsgame (for the shared card, panel and layout code).
function M.newOnline(game_mod, settings, host, g)
    local self = setmetatable({ settings = settings, host = host, online = g, G = game_mod }, View)
    return self
end

function View:side()
    local g = self.online
    if not g.players then return nil end
    return g.players[1] == self.host:me() and "you" or "kobo"
end

local function otherSide(side) return side == "you" and "kobo" or "you" end

function View:nameOf(side)
    local g = self.online
    return g.players and g.players[side == "you" and 1 or 2] or "?"
end

--- The game's state as the website has it, or nil if it can't be read.
function View:state()
    local st = self.online.state
    if type(st) == "table" and Core.valid(st) then return st end
    return nil
end

function View:seen()
    local seen = self.settings:readSetting("online_seen")
    return type(seen) == "table" and seen or {}
end

--- Rounds already shown on this device for this game.
function View:seenRounds()
    return tonumber(self:seen()[self.online.id]) or 0
end

function View:markSeen(rounds)
    local seen = self:seen()
    -- forget games long gone: keep at most 40
    local n = 0
    for _k in pairs(seen) do n = n + 1 end
    if n > 40 then seen = {} end
    seen[self.online.id] = rounds
    self.settings:saveSetting("online_seen", seen)
    self.settings:flush()
end

--- Showing the round just played (both cards face up), before going on.
function View:revealing(st)
    if not st.last then return false end
    if self.online.status ~= "active" then return true end   -- a finished game keeps its last round on show
    return st.rounds > self:seenRounds()
end

function View:choose(key)
    local g, host = self.online, self.host
    local st = self:state()
    local me = self:side()
    if not (st and me) or not host:canMove(g) or st.phase ~= "choose" or st.turn ~= me then return end
    if self:revealing(st) then return end
    local ns = copy(st)
    Core.play(ns, key)
    if ns.phase ~= "over" then Core.next(ns) end
    local result
    if ns.phase == "over" then
        local winner = nil
        if ns.winner == "you" or ns.winner == "kobo" then winner = self:nameOf(ns.winner) end
        result = { winner = winner, reason = "cards" }
    end
    -- the turn stays with the chooser after a win; a loss or a draw passes it over
    local keep = ns.phase ~= "over" and ns.turn == me
    host:sendMove(g, ns, result, keep)
end

function View:nextCard()
    local st = self:state()
    if not st then return end
    self:markSeen(st.rounds)
    self.host:refresh("ui")
end

--- What happened in the last round, from this player's side.
function View:roundText(st)
    local last = st.last
    if not last then return "" end
    local me = self:side()
    local other = otherSide(me)
    local cat = Core.CAT[last.cat]
    local mine, theirs = Core.card(last[me]), Core.card(last[other])
    local function say(card)
        if Core.value(card, last.cat) == nil then return _("unpublished one") end
        return Core.show(card, last.cat)
    end
    local vm, vt = say(mine), say(theirs)
    local them = self:nameOf(other)
    if last.result == "tie" then
        if Core.value(mine, last.cat) == nil then
            return T(_("%1: neither is published, a tie. Both cards go in the middle."), cat.name)
        end
        return T(_("%1: %2 each, a tie. Both cards go in the middle."), cat.name, vm)
    end
    if last.result == me then
        return T(_("%1: your %2 beats %3's %4. You win both cards!"), cat.name, vm, them, vt)
    end
    return T(_("%1: %2's %3 beats your %4. %2 wins both cards."), cat.name, them, vt, vm)
end

function View:countsText(st, sep)
    local me = self:side()
    local other = otherSide(me)
    local parts = { T(_("You: %1 cards"), #st[me]), T(_("%1: %2 cards"), self:nameOf(other), #st[other]) }
    table.insert(parts, T(_("Deck: %1"), Cards.deckName(st.deck)))
    if #st.pot > 0 then table.insert(parts, T(_("In the middle: %1"), #st.pot)) end
    local n = st.rounds + (st.phase == "choose" and 1 or 0)
    if st.max_rounds then
        table.insert(parts, T(_("Round %1 of %2"), math.min(n, st.max_rounds), st.max_rounds))
    else
        table.insert(parts, T(_("Round %1"), n))
    end
    return table.concat(parts, sep)
end

function View:statusText(st, reveal)
    local g, host = self.online, self.host
    local me = self:side()
    local them = self:nameOf(otherSide(me))
    if st.phase == "over" then
        if st.winner == me then return _("You win the game!") end
        if st.winner == "you" or st.winner == "kobo" then return T(_("%1 wins the game."), them) end
        return _("A draw: you have the same number of cards.")
    end
    if g.status ~= "active" then return host:endText(g) end
    if reveal then return self:roundText(st) end
    if st.turn == me then
        if host.s and host.s.pending then return _("Sending…") end
        return _("Your turn: tap a category on your card.")
    end
    return T(_("Waiting for %1 to choose…"), them)
end

function View:build(w, h, frame)
    local G = self.G
    local g, host = self.online, self.host
    local st, me = self:state(), self:side()
    local z = G.sizes(w, h)
    local wide = not z.landscape
    if not (st and me) then
        local texts = { { text = _("This game was dealt by another version of Mouthpiece Showdown, so it can't be shown here. Both players need the same version: update your games (More games), then start a new game."), size = 20 } }
        local panel = G.panelOf(z.panel_w, z.panel_h, wide, texts, { host:gameButtons(g) }, frame)
        return G.arrange(z, G.faceDown(self, z.card_w, z.card_h, 0, "?", ""), G.faceDown(self, z.card_w, z.card_h, 0, "?", ""), panel)
    end
    local other = otherSide(me)
    local them = self:nameOf(other)
    local reveal = self:revealing(st)
    local left, right
    if reveal then
        local cat = st.last.cat
        left = G.faceUp(self, Core.card(st.last[me]), z.card_w, z.card_h, { cat = cat })
        right = G.faceUp(self, Core.card(st.last[other]), z.card_w, z.card_h, { cat = cat })
    else
        local mine = Core.top(st, me)
        local can = g.status == "active" and st.phase == "choose" and st.turn == me and host:canMove(g)
        self.rows = {}
        left = mine and G.faceUp(self, mine, z.card_w, z.card_h, {
            choose = can, on_choose = function(key) self:choose(key) end,
        }) or G.faceDown(self, z.card_w, z.card_h, #st[me], _("Your card"))
        right = G.faceDown(self, z.card_w, z.card_h, #st[other], T(_("%1's card"), them),
            T(_("%1 cards in %2's pile"), #st[other], them))
    end
    local texts = { { text = self:statusText(st, reveal), size = 22, bold = true } }
    table.insert(texts, { text = self:countsText(st, wide and " · " or "\n"), size = 18 })
    if reveal and st.phase ~= "over" and g.status == "active" then
        local who = st.turn == me and _("You choose next.") or T(_("%1 chooses next."), them)
        table.insert(texts, { text = who, size = 18 })
    end
    if st.phase == "over" and st.last then
        table.insert(texts, { text = T(_("Last round: %1"), self:roundText(st)), size = 17 })
    end
    local info = host:infoText(g)
    if info ~= "" then table.insert(texts, { text = info, size = 16 }) end
    local rows = {}
    if reveal and g.status == "active" then
        table.insert(rows, { { text = _("Next card"), callback = function() self:nextCard() end } })
    end
    table.insert(rows, host:gameButtons(g))
    return G.arrange(z, left, right, G.panelOf(z.panel_w, z.panel_h, wide, texts, rows, frame))
end

return M
