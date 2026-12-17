--[[--
Band Kingdoms: the game screen, inside Band Tools & Games' frame (bcframe.lua: Back to music, ⋯ menu).

Landscape: the map on the left, a panel on the right. Portrait: the panel under the map.
Tap one of your units to choose it (its reachable hexes get dotted corners), then tap where
it goes. Tap a city for its screen. Swipe the map to scroll; hold a hex to read about it.
Saved after every action in koreader/settings/bandkingdoms.lua, key "game" (the bkingcore table).
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local City = require("bkingcity")
local ConfirmBox = require("ui/widget/confirmbox")
local Core = require("bkingcore")
local Turn = require("bkingturn")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local LineWidget = require("ui/widget/linewidget")
local Map = require("bkingmap")
local Rules = require("bkingrules")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local View = require("bkingview")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local Game = {}
Game.__index = Game

Game.rules = _([[Build the greatest kingdom in 100 turns. Up to three kingdoms share the world: Catterick (yours, drawn as discs), Tidworth (squares) and Winchester (diamonds); each is a person or the computer, chosen in ⋯ → New game. When people share the Kobo, each takes their go in turn; between goes the map is hidden while the Kobo is passed on.

• Tap one of your units to choose it. The hexes it can reach get dots on their corners; press Move…, then tap one to go there (a tap without Move… only chooses or looks, so crowded hexes are easy). A unit with all its moves can always go one hex.
• Enemies next to the chosen unit get a thick dark frame: after Move…, tap one to see your chance of winning before you attack. The loser is removed; the winner may become a veteran (+50%). Defenders are helped by forest, hills and mountains, by fortifying, by being in a city, and by city walls.
• An enemy city with nobody left in it is taken by moving in.
• Settlers found cities (at least 3 hexes apart) and build roads, farms (grassland, plains) and mines (hills).
• Tap a city to choose what it builds. When units are in it, the first tap chooses a unit, each tap after goes on to the next, and the tap after the last opens the city (or use City… in the panel). Cities grow when their food store fills; Add to queue… in a city lines up what it builds next; a Temple lets them grow past size 6.
• Choose what to research; new techs bring new units and buildings.
• Boats (after Sailing) carry 2 land units: step a unit onto a boat next to it (or board in a city), sail, then tap land next to the boat. A boat you're not using can go on Sentry, so it stops asking for orders; tap it and a hex to sail it again.
• Explore sends a land unit or boat off to the nearest edge of the unknown, a turn at a time, until there's nothing left to find. It shows as a black shape; tap it for Stop exploring. ⋯ → Wake units wakes sentries and explorers when a rival comes near.
• Go to… sends any unit to a hex you've seen, over ground (or sea) you've explored, over as many turns as it takes. It shows as a black shape; tap it for Stop going, or Move… to take over.
• Settlers have Auto work: they make the best farm, mine or road round your cities, one after another, until none are worth making. Tap them for Stop auto work.
• A black shape is a unit that's fortified or working; a second outline means a veteran. Grey cities are your rivals'. Hold a hex to read about it; swipe to scroll; ⋯ → Whole map, Scores.
• End turn when you're done. You win by taking every rival city, or by having the highest score after the last turn (5 a city, its size, 2 a tech). When the turns run out you see charts of how it went and can Keep playing with no turn limit (⋯ → Finish the game when you've had enough). ⋯ → New game sets who plays each side, the difficulty and the length (Short 40, Normal 70 or Long 100 turns). ⋯ → Cities… jumps to any of your cities.

Online: Tools → Band Tools & Games → Kingdoms → Against a band member. Two kingdoms, one go each; End turn sends your go, and you can look round the map while you wait.]])

function Game.new(settings)
    local self = setmetatable({ settings = settings }, Game)
    local saved = settings:readSetting("game")
    if type(saved) == "table" and saved.v == 1 and type(saved.units) == "table" then
        self.s = Core.upgrade(saved)
        -- People sharing the Kobo: whoever opens it might not be whose go it is.
        local _all, left = Core.people(self.s)
        self.handover = left > 1 and not self.s.over
    else
        self:newGame()
    end
    self.scroll_x = settings:readSetting("scroll_x") or 0
    self.scroll_y = settings:readSetting("scroll_y") or 0
    self.sel_id = nil
    return self
end

--- The new-game choices, remembered between games: sides = { "person", "computer" |
--- "person" | "none", "computer" | "person" | "none" } and the people's names.
function Game:options()
    local o = self.settings:readSetting("new_game") or {}
    local sides = { "person", "computer", "computer" }
    if type(o.sides) == "table" then
        for k = 2, 3 do
            local v = o.sides[k]
            if v == "person" or v == "computer" or v == "none" then sides[k] = v end
        end
    elseif tonumber(o.rivals) then
        -- 0.2 kept a number of rivals
        local n = tonumber(o.rivals)
        sides[2] = n >= 1 and "computer" or "none"
        sides[3] = n >= 2 and "computer" or "none"
    end
    local names = {}
    for k = 1, 3 do
        names[k] = (type(o.names) == "table" and type(o.names[k]) == "string") and o.names[k] or ""
    end
    return {
        sides = sides, names = names,
        difficulty = Core.DIFFICULTY[o.difficulty or ""] and o.difficulty or "normal",
        turns = tonumber(o.turns) or Rules.MAX_TURNS,
    }
end

function Game:newGame(opts)
    opts = opts or self:options()
    local seed = (os.time() % 2147483000) + 1
    self.s = Turn.newWorld(opts, seed)
    self.sel_id = nil
    self.scroll_x, self.scroll_y = nil, nil
    self.fresh = true
    self.handover = Core.people(self.s) > 1
end

function Game:state() return self.s end

--- Whose go it is: the side whose map, units and cities are on screen.
function Game:viewer() return self.s.current or 1 end

function Game:selected()
    if not self.sel_id then return nil end
    local u = Core.unitById(self.s, self.sel_id)
    if not u or u.owner ~= self:viewer() then self.sel_id = nil end
    return u
end

function Game:reach()
    local u = self:selected()
    if not u or self.s.over then return {} end
    return Core.reachable(self.s, u)
end

function Game:save()
    self.settings:saveSetting("game", self.s)
    self.settings:saveSetting("scroll_x", self.scroll_x)
    self.settings:saveSetting("scroll_y", self.scroll_y)
    self.settings:flush()
end

---------------------------------------------------------------------------
-- Redrawing
---------------------------------------------------------------------------

function Game:refresh(mode)
    if self.frame then self.frame:refresh(mode) end
end

--- Choose a unit and bring it into view.
function Game:select(u)
    self.sel_id = u and u.id or nil
    self.tile_id = nil
    self.move_id = nil
    if u and self.view then self.view:bringIntoView(u.i) end
end

--- After a unit has acted: if it has nothing left to do, move on to the next one.
function Game:afterAction()
    local u = self:selected()
    if not u or not Core.canAct(u) or (u.on and Core.tile(self.s, u.i) == "w") then
        self:select(Core.nextUnit(self.s, self:viewer(), u and u.id))
    end
    if self.move_id and (not u or self.sel_id ~= self.move_id) then self.move_id = nil end
    self:save()
    self:refresh()
end

---------------------------------------------------------------------------
-- Taps on the map
---------------------------------------------------------------------------

function Game:onTile(i, view)
    if view and view.small then
        -- the Whole map: centre the main view there and close it
        self.scroll_x, self.scroll_y = nil, nil
        if self.whole_map then
            UIManager:close(self.whole_map)
            self.whole_map = nil
        end
        self.centre_on = i
        self:refresh("full")
        return
    end
    local s = self.s
    if s.over then return end
    if self.goto_id then
        local gid = self.goto_id
        self.goto_id = nil
        for _k, g in ipairs(s.units) do
            if g.id == gid and g.owner == self:viewer() then
                local ok, why = Core.goTo(s, g, i)
                if ok == nil and why then UIManager:show(InfoMessage:new{ text = why, timeout = 3 }) end
                self:afterAction()
                return
            end
        end
    end
    local u = self:selected()
    -- (0.9.1) A unit only moves or attacks after Move… (tapping a hex otherwise just selects or looks),
    -- so a crowd of units close together can be told apart. A tap outside its reach ends Move.
    local moving = u and self.move_id == u.id
    local reach = moving and Core.reachable(s, u)[i] or nil
    if moving and not reach then self.move_id = nil end
    if reach and reach.kind == "attack" then
        self:askAttack(u, i)
        return
    end
    if reach then
        local ok, taken = Core.move(s, u, i)
        if ok and taken then
            UIManager:show(InfoMessage:new{ text = T(_("You have taken %1!"), taken.name), timeout = 3 })
            self:gameOverCheck()
        end
        self:afterAction()
        return
    end
    if not s.players[self:viewer()].seen[i] then return end
    -- Your units here: choose one. Another tap on the same hex goes round them, and in your own
    -- city the round ends with the city itself (Band Kingdoms 0.4.0: before, a city with two or
    -- more units in it could only be opened once they'd left).
    local mine = Core.unitsAt(s, i, self:viewer())
    local city = Core.cityAt(s, i)
    if city and city.owner ~= self:viewer() then city = nil end
    local pick
    if #mine > 0 then
        pick = mine[1]
        if u and u.i == i then
            for k, x in ipairs(mine) do
                if x.id == u.id then
                    -- after the last unit: the city (if it's yours), else round to the first again
                    if k == #mine and city then pick = nil else pick = mine[k % #mine + 1] end
                end
            end
        end
    end
    if not pick and city then
        self.sel_id = nil
        self.tile_id = i
        City.showCity(s, city, function() self:save() self:refresh() end)
        self:refresh()
        return
    end
    if pick then
        self.sel_id = pick.id
        self.tile_id = nil
        self:refresh()
        return
    end
    -- Anything else: show what's there in the panel.
    self.sel_id = nil
    self.tile_id = i
    self:refresh()
end

--- What's on a hex that isn't yours: a rival city, rival units you can see now.
function Game:rivalText(i)
    local s = self.s
    local lines = {}
    local c = Core.cityAt(s, i)
    if c and c.owner ~= self:viewer() then
        table.insert(lines, T(_("%1 · size %2 · a city of %3"), c.name, c.size, Core.sideName(s, c.owner)))
        if c.has.walls then table.insert(lines, _("It has city walls.")) end
    end
    local vis = Core.visible(s, self:viewer())
    if vis[i] then
        for _k, u in ipairs(s.units) do
            if u.i == i and u.owner ~= self:viewer() then
                local ut = Rules.UNITS[u.type]
                local notes = {}
                if u.vet then table.insert(notes, _("veteran")) end
                if u.fort then table.insert(notes, _("fortified")) end
                table.insert(lines, Core.Cap(T(_("%1%2 · attack %3, defence %4%5"), Core.whose(s, u.owner, self:viewer()), ut.name,
                    ut.attack, ut.defence, #notes > 0 and (" (" .. table.concat(notes, ", ") .. ")") or "")))
            end
        end
    elseif c and c.owner ~= self:viewer() then
        table.insert(lines, _("You can't see who's in it from here."))
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n")
end

function Game:tileText(i)
    local s = self.s
    local tr = Rules.TERRAIN[Core.tile(s, i)]
    local f, p, sc = Core.tileYield(s, i, self:viewer())
    local extra = {}
    if s.roads[i] then table.insert(extra, _("road")) end
    if s.imps[i] then table.insert(extra, Rules.WORK[s.imps[i]].name:lower()) end
    local line = T(_("%1: food %2, production %3, science %4"), tr.name, f, p, sc)
    if #extra > 0 then line = line .. " (" .. table.concat(extra, ", ") .. ")" end
    if tr.defence > 0 then line = line .. "\n" .. T(_("Defence +%1%"), tr.defence) end
    if tr.water then line = line .. "\n" .. _("Only boats can go on water.") end
    return line
end

function Game:onTileInfo(i)
    if not self.s.players[self:viewer()].seen[i] then
        UIManager:show(InfoMessage:new{ text = _("Nobody has explored here yet."), timeout = 2 })
        return
    end
    local text = self:tileText(i)
    local city = Core.cityAt(self.s, i)
    local rival = self:rivalText(i)
    if city and city.owner == self:viewer() then text = City.cityText(self.s, city) .. "\n\n" .. text end
    if rival then text = rival .. "\n\n" .. text end
    UIManager:show(InfoMessage:new{ text = text })
end

function Game:onScrolled(view)
    UIManager:setDirty(self.frame, function() return "ui", view.dimen end)
end

---------------------------------------------------------------------------
-- Fighting
---------------------------------------------------------------------------

--- What helps the unit defending tile i, in words.
local function defenceNotes(s, d)
    local notes = {}
    local tr = Rules.TERRAIN[Core.tile(s, d.i)]
    if tr.defence > 0 and not tr.water then table.insert(notes, T("%1 +%2%", tr.name:lower(), tr.defence)) end
    local c = Core.cityAt(s, d.i)
    if not Rules.UNITS[d.type].sea then
        if c then table.insert(notes, _("in a city +50%"))
        elseif d.fort then table.insert(notes, _("fortified +50%")) end
        if c and c.has.walls then table.insert(notes, _("walls +100%")) end
    end
    if d.vet then table.insert(notes, _("veteran +50%")) end
    return notes
end

function Game:askAttack(u, i)
    local s = self.s
    local chance, d = Core.odds(s, u, i)
    if not d then return end
    local pct = math.floor(chance * 100 + 0.5)
    local notes = defenceNotes(s, d)
    local text = T(_("Attack %1%2 with your %3?\n\nYour chance of winning: %4%"),
        Core.whose(s, d.owner, self:viewer()), Rules.UNITS[d.type].name, Rules.UNITS[u.type].name, pct)
    if #notes > 0 then text = text .. "\n" .. T(_("They're helped by: %1."), table.concat(notes, ", ")) end
    if pct < 40 then text = text .. "\n" .. _("That's a long shot.") end
    UIManager:show(ConfirmBox:new{
        text = text,
        ok_text = _("Attack"),
        ok_callback = function()
            local res = Core.attack(s, u, i)
            if not res then return end
            local mine = Rules.UNITS[res.attacker].name
            local theirs = Rules.UNITS[res.defender].name
            local msg
            if res.won then
                msg = T(_("Your %1 beat %2%3."), mine, Core.whose(s, res.defender_owner, self:viewer()), theirs)
                if res.vet then msg = msg .. " " .. T(_("Your %1 are veterans now."), mine) end
                local c = Core.cityAt(s, i)
                if c and c.owner ~= self:viewer() and not Core.enemyUnitsAt(s, i, self:viewer()) then
                    msg = msg .. "\n" .. T(_("%1 has nobody left in it: move a unit in to take it."), c.name)
                end
            else
                msg = T(_("Your %1 lost to %2%3."), mine, Core.whose(s, res.defender_owner, self:viewer()), theirs)
                if res.vet then msg = msg .. " " .. T(_("Their %1 are veterans now."), theirs) end
            end
            UIManager:show(InfoMessage:new{ text = msg, timeout = 4 })
            self:gameOverCheck()
            self:afterAction()
        end,
    })
end

--- The end-of-game screen (0.10.0): the result, charts, and Keep playing when the turns ran out.
function Game:showEnd(after)
    local s = self.s
    if not s.over then return end
    local me = self:viewer()
    local can_keep = not self.no_keep and s.over.reason == "turns" and not (s.players[me] and s.players[me].out)
    local Over_ok, Over = pcall(require, "bkingover")
    local shown = Over_ok and Over.show{
        game = self, after = function() self:refresh("full") if after then after() end end,
        keep = can_keep and function() self:keepPlaying() if after then after() end end or nil,
    }
    if not shown then
        UIManager:show(InfoMessage:new{ text = Core.overText(s, me) or _("The game is over."), dismiss_callback = after })
    end
end

--- Carry on past the last turn. ⋯ → Finish the game ends it when they choose.
function Game:keepPlaying()
    local s = self.s
    if not Core.keepPlaying(s) then return end
    self:select(Core.nextUnit(s, self:viewer()))
    self:save()
    self:refresh("full")
    UIManager:show(InfoMessage:new{
        text = _("Carry on: there's no turn limit now. When you've had enough, choose ⋯ → Finish the game."), timeout = 5 })
end

--- The game has just ended from a move here (a capture): say so once.
function Game:gameOverCheck()
    local s = self.s
    local me = self:viewer()
    if s.over and not (s.over.told and s.over.told[me]) then
        s.over.told = s.over.told or {}
        s.over.told[me] = true
        self:save()
        UIManager:nextTick(function() self:showEnd() end)
    end
end

---------------------------------------------------------------------------
-- The turn
---------------------------------------------------------------------------

local function button(text, width, callback, frame, opts)
    opts = opts or {}
    return Button:new{
        text = text,
        text_font_size = opts.size or 19,
        text_font_bold = opts.bold or false,
        width = width,
        height = Screen:scaleBySize(opts.tall and 44 or 38),
        bordersize = opts.bold and Size.border.thick or Size.border.button,
        radius = Size.radius.button,
        enabled = opts.enabled ~= false,
        callback = callback,
        show_parent = frame,
    }
end


--- Things to settle at the start of someone's go, one dialog after another: what happened
--- since their last go, the next research, cities with nothing to build.
function Game:startOfTurn()
    local s = self.s
    local me = self:viewer()
    local go = Turn.startOfGo(s, me)        -- the rules' part (bkingturn.lua, shared with the Web Reader)
    local events, show_end = go.events, go.show_end
    self:select(Core.nextUnit(s, me))
    local steps = {}
    if events and #events > 0 then
        table.insert(steps, function(go)
            UIManager:show(InfoMessage:new{
                text = Core.turnLabel(s) .. "\n\n• " .. table.concat(events, "\n• "),
                dismiss_callback = go,
            })
        end)
    end
    if show_end then
        table.insert(steps, function(go) self:showEnd(go) end)
    end
    if go.research then
        table.insert(steps, function(nxt) City.chooseResearch(s, me, nxt) end)
    end
    for _k, c in ipairs(go.cities) do
        table.insert(steps, function(nxt) City.showCity(s, c, nxt) end)
    end
    local k = 0
    local function nextStep()
        k = k + 1
        if steps[k] then
            UIManager:nextTick(function() steps[k](nextStep) end)
        else
            self:save()
            self:refresh()
        end
    end
    nextStep()
end

--- This person's go is over: the sides after them take theirs (the computer's at once),
--- and after the last side every city grows and builds, until it's a person's go again.
function Game:endTurn()
    local s = self.s
    if s.over then return end
    local has_ai, Ai = pcall(require, "bkingai")
    if not has_ai then logger.warn("Band Kingdoms: no computer player", Ai) end
    Turn.passGo(s, has_ai and Ai or nil, function(...) logger.warn(...) end)
    self.sel_id, self.tile_id = nil, nil
    local _all, left = Core.people(s)
    if left > 1 and not s.over then
        -- Pass the Kobo: hide the map until the next person says they're there.
        self.handover = true
        self:save()
        self:refresh("full")
        return
    end
    self:save()
    self:refresh("full")
    self:startOfTurn()
end

--- The next person is holding the Kobo: show their map and their report.
function Game:beginGo()
    self.handover = false
    if self.welcome then
        local text = self.welcome
        self.welcome = nil
        UIManager:nextTick(function() UIManager:show(InfoMessage:new{ text = text }) end)
    end
    self.centre_on = nil
    local u = Core.nextUnit(self.s, self:viewer())
    local c
    for _k, x in ipairs(self.s.cities) do
        if x.owner == self:viewer() then c = x break end
    end
    self.centre_on = (u and u.i) or (c and c.i)
    self:refresh("full")
    self:startOfTurn()
end

local SHAPE_MARK = { "●", "■", "◆" }

--- The screen between two people's goes: no map, just whose go it is.
function Game:handoverScreen(w, h, frame)
    local CenterContainer = require("ui/widget/container/centercontainer")
    local s = self.s
    local me = self:viewer()
    local name = s.players[me].name
    local inner = math.min(w - 4 * Size.padding.large, Screen:scaleBySize(420))
    local group = VerticalGroup:new{
        align = "center",
        TextBoxWidget:new{
            text = Core.turnLabel(s),
            width = inner, face = Font:getFace("cfont", 20), alignment = "center",
            fgcolor = Blitbuffer.COLOR_DARK_GRAY,
        },
        VerticalSpan:new{ width = Size.padding.large },
        TextBoxWidget:new{
            text = T(_("%1 go"), Core.Cap(Core.possessive(s, me))) .. "  " .. (SHAPE_MARK[me] or ""),
            width = inner, face = Font:getFace("cfont", 30), bold = true, alignment = "center",
        },
        VerticalSpan:new{ width = Size.padding.large },
        TextBoxWidget:new{
            text = T(_("Pass the Kobo to %1. Everyone else: no peeking at the map!"), name),
            width = inner, face = Font:getFace("cfont", 20), alignment = "center",
        },
        VerticalSpan:new{ width = Size.padding.large * 2 },
        button(T(_("I'm %1: start my go"), name), inner, function() self:beginGo() end, frame,
            { bold = true, tall = true, size = 22 }),
    }
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, group }
end

---------------------------------------------------------------------------
-- The panel
---------------------------------------------------------------------------


--- Buttons two to a row.
local function rows_of(list, width, frame)
    local gap = Size.padding.default
    local each = math.floor((width - gap) / 2)
    local group = VerticalGroup:new{ align = "left" }
    for k = 1, #list, 2 do
        if k > 1 then table.insert(group, VerticalSpan:new{ width = gap }) end
        local a, b = list[k], list[k + 1]
        if b then
            table.insert(group, HorizontalGroup:new{
                button(a.text, each, a.callback, frame, a),
                HorizontalSpan:new{ width = gap },
                button(b.text, each, b.callback, frame, b),
            })
        else
            table.insert(group, button(a.text, width, a.callback, frame, a))
        end
    end
    return group
end

function Game:unitText(u)
    local s = self.s
    local ut = Rules.UNITS[u.type]
    local lines = { ut.name .. (u.vet and (" " .. _("(veteran)")) or "") }
    local status
    if u.work then
        status = T(_("Building a %1: %2 to go"), Rules.WORK[u.work.kind].name:lower(), City.turns(u.work.left))
    elseif u.explore then
        status = _("Exploring (Move… to take over)")
    elseif u.auto then
        status = _("Working on its own (Move… to take over)")
    elseif u.goal then
        status = _("On its way (Stop going, or Move…)")
    elseif u.fort then
        status = Rules.UNITS[u.type].sea and _("On sentry (Move… to sail)") or _("Fortified (Move… to move it)")
    elseif u.on then
        local boat = Core.unitById(s, u.on)
        status = Core.tile(s, u.i) == "w" and _("On a boat: tap land next to it to go ashore")
            or _("On a boat in harbour")
        if not boat then status = nil end
    else
        local full = Core.fullMoves(u)
        status = T(_("Moves left: %1 of %2"), (u.mp % 2 == 0) and tostring(u.mp / 2) or (math.floor(u.mp / 2) .. "½"), full / 2)
    end
    if status then table.insert(lines, status) end
    if ut.sea then
        local pass = Core.passengers(s, u)
        if #pass > 0 then
            local names = {}
            for _k, p in ipairs(pass) do table.insert(names, Rules.UNITS[p.type].name) end
            table.insert(lines, T(_("Carrying: %1"), table.concat(names, ", ")))
        else
            table.insert(lines, _("Carries 2 land units"))
        end
    else
        table.insert(lines, T(_("Attack %1 · Defence %2"), ut.attack, ut.defence))
    end
    return table.concat(lines, "\n")
end

function Game:unitButtons(u, frame)
    local s = self.s
    local list = {}
    local function act(fn)
        return function()
            local ok, why = fn()
            if ok == nil and why then
                UIManager:show(InfoMessage:new{ text = why, timeout = 3 })
                return
            end
            self:afterAction()
        end
    end
    local ut = Rules.UNITS[u.type]
    if ut.settler then
        local ok, why = Core.canFound(s, u)
        if ok or why then
            table.insert(list, { text = _("Found city"), bold = true, callback = act(function()
                local c, err = Core.found(s, u)
                if c then
                    self.sel_id = nil
                    UIManager:nextTick(function() City.showCity(s, c, function() self:save() self:refresh() end) end)
                    if not s.players[self:viewer()].research then
                        UIManager:nextTick(function() City.chooseResearch(s, self:viewer(), function() self:save() self:refresh() end) end)
                    end
                    return true
                end
                return nil, err
            end) })
        end
        for _k, kind in ipairs({ "road", "farm", "mine" }) do
            local can, w = Core.canWork(s, u, kind)
            if can or w then
                local label = T(_("%1 (%2)"), Rules.WORK[kind].name, Core.workTurns(s, u, kind))
                table.insert(list, { text = label, callback = act(function() return Core.startWork(s, u, kind) end) })
            end
        end
    end
    if Core.canAutoWork(s, u) then
        if u.auto then
            table.insert(list, { text = _("Stop auto work"), callback = act(function() Core.stopAuto(s, u) return true end) })
        else
            table.insert(list, { text = _("Auto work"), callback = act(function() return Core.autoWork(s, u) end) })
        end
    end
    if u.mp > 0 and not u.goal then
        if self.move_id == u.id then
            table.insert(list, { text = _("Cancel move"), callback = function() self.move_id = nil self:refresh() end })
        else
            table.insert(list, { text = _("Move…"), bold = true, callback = function()
                self.move_id = u.id
                self:refresh()
                UIManager:show(InfoMessage:new{
                    text = _("Tap this message away, then tap the hex to move to.\n(Tap to dismiss)"), timeout = 3 })
            end })
        end
    end
    if Core.harbourBoat(s, u) and u.mp > 0 then
        table.insert(list, { text = _("Board boat"), callback = act(function() return Core.board(s, u) end) })
    end
    if not ut.settler and not u.on then
        -- Land units fortify; boats go on sentry (the same "stop asking me" flag, no defence bonus at sea).
        local on, off = _("Fortify"), _("Fortified")
        if ut.sea then on, off = _("Sentry"), _("On sentry") end
        table.insert(list, { text = u.fort and off or on, enabled = not u.fort and u.mp > 0,
            callback = act(function() Core.fortify(s, u) return true end) })
    end
    if u.goal then
        table.insert(list, { text = _("Stop going"), callback = act(function() Core.stopGoto(s, u) return true end) })
    elseif Core.canGoto(s, u) then
        table.insert(list, { text = _("Go to…"), callback = function()
            self.goto_id = u.id
            UIManager:show(InfoMessage:new{ text = _("Tap this message away, then tap the hex to send it to.\n(Tap to dismiss)"), timeout = 3 })
        end })
    end
    if u.explore then
        table.insert(list, { text = _("Stop exploring"), callback = act(function() Core.stopExploring(s, u) return true end) })
    elseif Core.canExplore(s, u) then
        table.insert(list, { text = _("Explore"), enabled = u.mp > 0, callback = act(function() return Core.explore(s, u) end) })
    end
    if Core.canAct(u) then
        table.insert(list, { text = _("Skip turn"), callback = act(function() Core.skip(s, u) return true end) })
    end
    return list
end

--- compact: leave out the extra lines (terrain, hints) when the full panel doesn't fit,
--- so Next unit and End turn always stay on screen.
function Game:panel(width, height, frame, compact)
    local s = self.s
    local gap = Size.padding.large
    local small = Size.padding.default
    local group = VerticalGroup:new{ align = "left" }
    local function text(t, size, bold, gray)
        table.insert(group, TextBoxWidget:new{
            text = t, width = width, face = Font:getFace("cfont", size or 19), bold = bold,
            fgcolor = gray and Blitbuffer.COLOR_DARK_GRAY or nil,
        })
    end
    local function space(h) table.insert(group, VerticalSpan:new{ width = h or gap }) end
    local function rule()
        space(small)
        table.insert(group, LineWidget:new{ dimen = Geom:new{ w = width, h = Size.line.medium }, background = Blitbuffer.COLOR_GRAY })
        space(small)
    end
    local p = s.players[self:viewer()]
    local header = Core.turnLabel(s)
    if Core.people(s) > 1 then
        header = header .. " · " .. T(_("%1 go"), Core.Cap(Core.possessive(s, self:viewer()))) .. " " .. (SHAPE_MARK[self:viewer()] or "")
    end
    text(header, 22, true)
    if #s.cities > 0 then
        local per = Core.science(s, self:viewer())
        if p.research then
            local need = Core.techCost(p)
            local turns = per > 0 and math.max(1, math.ceil((need - p.science) / per)) or nil
            text(T(_("Researching %1: %2 of %3%4"), Rules.TECHS[p.research].name, p.science, need,
                turns and (" · " .. City.turns(turns)) or ""), 18)
        end
        space(small)
        table.insert(group, button(p.research and _("Research…") or _("Choose research ▸"), width, function()
            City.chooseResearch(s, self:viewer(), function() self:save() self:refresh() end)
        end, frame, { bold = not p.research }))
    else
        text(_("Found your first city: choose the Settlers and tap Found city."), 18, false, true)
    end
    rule()
    local u = self:selected()
    if s.over then
        text(Core.overText(s, self:viewer()) or T(_("Game over. Your score: %1."), Core.score(s, self:viewer())), 20, true)
        space(small)
        text(_("⋯ → Final results shows how it went; ⋯ → New game to play again."), 18, false, true)
    elseif u then
        text(self:unitText(u), 19)
        if not compact then
            space(small)
            text(self:tileText(u.i), 16, false, true)
        end
        local targets = 0
        for _i, info in pairs(Core.reachable(s, u)) do
            if info.kind == "attack" or info.kind == "capture" then targets = targets + 1 end
        end
        if targets > 0 then
            space(small)
            text(_("Enemy next to it: press Move…, then tap a dark-framed hex to attack (you'll see your chance first)."), 17, true)
        end
        local list = self:unitButtons(u, frame)
        if #list > 0 then
            space(small)
            table.insert(group, rows_of(list, width, frame))
        end
        local here_city = Core.cityAt(s, u.i)
        if here_city and here_city.owner ~= self:viewer() then here_city = nil end
        if here_city then
            space(small)
            table.insert(group, button(T(_("City: %1…"), here_city.name), width, function()
                City.showCity(s, here_city, function() self:save() self:refresh() end)
            end, frame))
        end
        local others = Core.unitsAt(s, u.i, self:viewer())
        if (#others > 1 or here_city) and not compact then
            space(small)
            local hint
            if here_city then
                hint = #others > 1 and T(_("%1 units here: tap the hex again for the next one, then the city."), #others)
                    or _("Tap the hex again for the city.")
            else
                hint = T(_("%1 units here: tap the hex again for the next one."), #others)
            end
            text(hint, 16, false, true)
        end
    elseif self.tile_id then
        local i = self.tile_id
        local city = Core.cityAt(s, i)
        local rival = self:rivalText(i)
        if rival then
            text(rival, 18)
            if not compact then
                space(small)
                text(self:tileText(i), 16, false, true)
            end
        elseif city then
            text(City.cityText(s, city), 17)
            space(small)
            table.insert(group, button(_("City…"), width, function()
                City.showCity(s, city, function() self:save() self:refresh() end)
            end, frame))
            local here = Core.unitsAt(s, i, self:viewer())
            if #here > 0 then
                space(small)
                local list = {}
                for _k, x in ipairs(here) do
                    table.insert(list, { text = Rules.UNITS[x.type].name, callback = function()
                        self.sel_id = x.id
                        self.tile_id = nil
                        self:refresh()
                    end })
                end
                table.insert(group, rows_of(list, width, frame))
            end
        else
            text(self:tileText(i), 18)
        end
    else
        text(_("Nothing left to move: end the turn, or tap a unit or a city."), 18, false, true)
    end
    -- Next unit / End turn at the bottom.
    local nxt = Core.nextUnit(s, self:viewer(), u and u.id)
    local function next_unit()
        self:select(Core.nextUnit(s, self:viewer(), u and u.id))
        self:refresh()
    end
    local bottom
    if width >= Screen:scaleBySize(300) then
        -- a wide panel (portrait): side by side
        local each = math.floor((width - small) / 2)
        bottom = HorizontalGroup:new{
            button(_("Next unit"), each, next_unit, frame, { enabled = nxt ~= nil and not s.over, tall = true }),
            HorizontalSpan:new{ width = small },
            button(_("End turn") .. "  ▸", each, function() self:endTurn() end, frame,
                { bold = nxt == nil, tall = true, enabled = not s.over, size = 21 }),
        }
    else
        bottom = VerticalGroup:new{
            button(_("Next unit"), width, next_unit, frame, { enabled = nxt ~= nil and not s.over, tall = true }),
            VerticalSpan:new{ width = small },
            button(_("End turn") .. "  ▸", width, function() self:endTurn() end, frame,
                { bold = nxt == nil, tall = true, enabled = not s.over, size = 21 }),
        }
    end
    local left = height - group:getSize().h - bottom:getSize().h
    if left < 0 and not compact then return self:panel(width, height, frame, true) end
    if left > 0 then space(left) end
    table.insert(group, bottom)
    group:resetLayout()
    return group
end

---------------------------------------------------------------------------
-- The frame's side
---------------------------------------------------------------------------

function Game:build(w, h, frame)
    self.frame = frame
    if self.handover and not self.s.over then
        self.view = nil
        return self:handoverScreen(w, h, frame)
    end
    local m = Size.padding.large
    local landscape = w > h * 1.15
    local map_w, map_h, panel_w, panel_h
    if landscape then
        panel_w = math.min(Screen:scaleBySize(190), math.floor(w * 0.34))
        map_w, map_h = w - panel_w - 3 * m, h - 2 * m
        panel_h = map_h
    else
        panel_w = w - 2 * m
        panel_h = math.max(Screen:scaleBySize(240), math.floor(h * 0.40))
        map_w, map_h = w - 2 * m, h - panel_h - 3 * m
    end
    self.view = View:new{ width = map_w, height = map_h, game = self }
    if self.scroll_x == nil or self.fresh then
        self.fresh = nil
        local first = Core.nextUnit(self.s, self:viewer()) or self.s.units[1]
        self.centre_on = self.centre_on or (first and first.i)
    end
    if self.centre_on then
        local cx, cy = self.view:centre(self.centre_on)
        self.scroll_x, self.scroll_y = cx - map_w / 2, cy - map_h / 2
        self.centre_on = nil
    end
    self.view:scroll()
    if not self.started then
        -- On opening: choose the next unit to move and make sure it's on screen.
        self.started = true
        if not self.sel_id and not self.tile_id and not self.s.over then
            self.sel_id = (Core.nextUnit(self.s, self:viewer()) or {}).id
        end
        local u = self:selected()
        if u then self.view:bringIntoView(u.i) end
    end
    local panel = self:panel(panel_w, panel_h, frame)
    if landscape then
        return VerticalGroup:new{
            VerticalSpan:new{ width = m },
            HorizontalGroup:new{ align = "top", HorizontalSpan:new{ width = m }, self.view,
                HorizontalSpan:new{ width = m }, panel },
        }
    end
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, self.view },
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, panel },
    }
end

function Game:start(frame)
    self.frame = frame
    local s = self.s
    local people = Core.people(s)
    if #s.cities == 0 and s.turn == 1 and (s.current or 1) == 1 then
        local others = {}
        for owner = 1, #s.players do
            if owner ~= 1 then
                table.insert(others, T("%1 (%2)", s.players[owner].name, Core.SIDES[owner].shapes))
            end
        end
        local text = _("Welcome to Band Kingdoms.")
        if people == 1 then
            text = text .. " " .. T(_("You are %1 (%2)."), s.players[1].name, Core.SIDES[1].shapes)
        end
        if people > 1 then
            text = text .. "\n\n" .. T(_("%1 people are sharing this Kobo. Each takes their go in turn; between goes the map is hidden while the Kobo is passed on."), people)
        end
        text = text .. "\n\n" .. _("Your settlers are ready: tap Found city to start your first city, then explore with your warriors.")
        if #others > 0 then
            text = text .. " " .. T(_("Also in this world: %1."), table.concat(others, _(" and ")))
        end
        text = text .. "\n\n" .. _("⋯ → How to play explains the rest.")
        if people > 1 then
            -- shown when the first person starts their go
            self.welcome = text
        else
            UIManager:show(InfoMessage:new{ text = text })
        end
    elseif #self.s.players == 1 and not self.s.over and not self.settings:isTrue("told_solo") then
        self.settings:saveSetting("told_solo", true)
        self.settings:flush()
        UIManager:show(InfoMessage:new{
            text = _("Computer rivals have arrived! This game was started before them, so it has none: carry on, or choose ⋯ → New game to play against Tidworth and Winchester."),
        })
    end
end

function Game:showWholeMap()
    local FrameContainer = require("ui/widget/container/framecontainer")
    local CenterContainer = require("ui/widget/container/centercontainer")
    local InputContainer = require("ui/widget/container/inputcontainer")
    local GestureRange = require("ui/gesturerange")
    local sw, sh = Screen:getWidth(), Screen:getHeight()
    local pad = Size.padding.large * 2
    if self.view then
        local sx, sy = self.view:scroll()
        self.small_mark = { x = sx, y = sy, w = self.view.width, h = self.view.height, hex_w = self.view.hex_w }
    end
    local area_h = sh - 2 * pad - Screen:scaleBySize(40)
    local small = View:new{ width = sw - 2 * pad, height = area_h, game = self, small = true }
    local holder = InputContainer:new{ dimen = Geom:new{ x = 0, y = 0, w = sw, h = sh }, covers_fullscreen = true }
    holder.ges_events = { Away = { GestureRange:new{ ges = "tap", range = holder.dimen } } }
    function holder.onAway()
        UIManager:close(holder)
        self.whole_map = nil
        self:refresh("full")
        return true
    end
    holder[1] = FrameContainer:new{
        width = sw, height = sh, padding = pad, bordersize = 0, background = Blitbuffer.COLOR_WHITE,
        VerticalGroup:new{
            align = "center",
            TextBoxWidget:new{ text = _("Whole map: tap a place to go there"), width = sw - 2 * pad,
                face = Font:getFace("cfont", 22), bold = true, alignment = "center" },
            CenterContainer:new{ dimen = Geom:new{ w = sw - 2 * pad, h = area_h }, small },
        },
    }
    self.whole_map = holder
    UIManager:show(holder, "full")
end

function Game:showScores()
    local s = self.s
    local me = s.players[self:viewer()]
    local lines = {}
    local shapes = { "●", "■", "◆" }
    for owner, p in ipairs(s.players) do
        local cities = 0
        for _k, c in ipairs(s.cities) do
            if c.owner == owner then cities = cities + 1 end
        end
        local name = Core.Cap(p.name) .. " " .. (shapes[owner] or "")
        if not p.human then name = name .. " " .. _("(computer)") end
        if owner == self:viewer() and Core.people(s) == 1 then name = name .. " " .. _("(you)") end
        local line
        if p.out then
            line = T(_("%1: beaten"), name)
        elseif owner ~= self:viewer() and not (me.met and me.met[owner]) then
            line = T(_("%1: not met yet"), name)
        else
            local techs = Core.knownCount(p)
            line = T(_("%1: %2, %3, score %4"), name,
                cities == 1 and _("1 city") or T(_("%1 cities"), cities),
                techs == 1 and _("1 tech") or T(_("%1 techs"), techs), Core.score(s, owner))
        end
        table.insert(lines, line)
    end
    local diff = Core.DIFFICULTY[s.diff or "normal"] or Core.DIFFICULTY.normal
    UIManager:show(InfoMessage:new{
        text = Core.turnLabel(s) .. " · " .. diff.name .. "\n\n" .. table.concat(lines, "\n"),
    })
end

--- New game: who plays each side, the people's names, difficulty and length (each button
--- goes round its choices), then Start.
function Game:newGameDialog(frame)
    local opts = self:options()
    local dialog
    local lengths = { 40, 70, 100 }
    local KIND = { person = _("a person"), computer = _("the computer"), none = _("nobody") }
    local NEXT = { computer = "person", person = "none", none = "computer" }
    local function count(kind)
        local n = 0
        for k = 1, 3 do
            if opts.sides[k] == kind then n = n + 1 end
        end
        return n
    end
    local show
    local function again()
        UIManager:close(dialog)
        show()
    end
    local function askNames()
        local MultiInputDialog = require("ui/widget/multiinputdialog")
        local fields, slots = {}, {}
        for k = 1, 3 do
            if opts.sides[k] == "person" then
                table.insert(fields, { text = opts.names[k] or "", hint = Core.SIDES[k].name,
                    description = T(_("%1 (%2)"), Core.SIDES[k].name, Core.SIDES[k].shapes) })
                table.insert(slots, k)
            end
        end
        local input
        input = MultiInputDialog:new{
            title = _("Who's playing?"),
            fields = fields,
            buttons = { {
                { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) show() end },
                { text = _("OK"), is_enter_default = true, callback = function()
                    local got = input:getFields()
                    for n, k in ipairs(slots) do
                        opts.names[k] = (got[n] or ""):sub(1, 20)
                    end
                    UIManager:close(input)
                    show()
                end },
            } },
        }
        UIManager:show(input)
        input:onShowKeyboard()
    end
    show = function()
        local losing = not self.s.over and self.s.turn > 1
        local rows = {}
        table.insert(rows, { { text = T(_("%1 (%2): a person"), Core.SIDES[1].name, Core.SIDES[1].shapes), enabled = false, callback = function() end } })
        for k = 2, 3 do
            table.insert(rows, { { text = T(_("%1 (%2): %3"), Core.SIDES[k].name, Core.SIDES[k].shapes, KIND[opts.sides[k]]), callback = function()
                opts.sides[k] = NEXT[opts.sides[k]]
                again()
            end } })
        end
        if count("person") > 1 then
            local names = {}
            for k = 1, 3 do
                if opts.sides[k] == "person" then
                    table.insert(names, opts.names[k] ~= "" and opts.names[k] or Core.SIDES[k].name)
                end
            end
            table.insert(rows, { { text = T(_("Names: %1…"), table.concat(names, ", ")), callback = function()
                UIManager:close(dialog)
                askNames()
            end } })
        end
        table.insert(rows, { { text = T(_("Difficulty: %1"), Core.DIFFICULTY[opts.difficulty].name), enabled = count("computer") > 0, callback = function()
            for k, id in ipairs(Core.DIFFICULTY_ORDER) do
                if id == opts.difficulty then
                    opts.difficulty = Core.DIFFICULTY_ORDER[k % #Core.DIFFICULTY_ORDER + 1]
                    break
                end
            end
            again()
        end } })
        table.insert(rows, { { text = T(_("Length: %1 (%2 turns)"), (opts.turns <= 40 and _("Short")) or (opts.turns <= 70 and _("Normal")) or _("Long"), opts.turns), callback = function()
            local nxt = lengths[1]
            for k, n in ipairs(lengths) do
                if n == opts.turns then nxt = lengths[k % #lengths + 1] end
            end
            opts.turns = nxt
            again()
        end } })
        table.insert(rows, {
            { text = _("Cancel"), callback = function() UIManager:close(dialog) end },
            { text = _("Start"), font_bold = true, callback = function()
                UIManager:close(dialog)
                self.settings:saveSetting("new_game", { sides = opts.sides, names = opts.names,
                    difficulty = opts.difficulty, turns = opts.turns })
                self:newGame(opts)
                self.started = nil
                self:save()
                self:refresh("full")
                self:start(frame)
            end },
        })
        dialog = ButtonDialog:new{
            title = losing and _("New game (this one will be lost)") or _("New game"),
            buttons = rows,
        }
        UIManager:show(dialog)
    end
    show()
end

--- Your cities, one line each: tap one to look at it and change what it builds.
function Game:showCities()
    local s = self.s
    local me = self:viewer()
    local rows, dialog = {}, nil
    for _k, c in ipairs(s.cities) do
        if c.owner == me then
            local what = c.build and Core.buildInfo(c.build) or _("nothing")
            table.insert(rows, { { text = T(_("%1 · size %2 · %3"), c.name, c.size, what), callback = function()
                UIManager:close(dialog)
                self.centre_on = c.i
                self.sel_id = nil
                self.tile_id = c.i
                UIManager:nextTick(function()
                    City.showCity(s, c, function() self:save() self:refresh() end)
                    self:refresh()
                end)
            end } })
        end
    end
    if #rows == 0 then
        UIManager:show(InfoMessage:new{ text = _("You have no cities yet."), timeout = 3 })
        return
    end
    table.insert(rows, { { text = _("Close"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = _("Your cities"), buttons = rows }
    UIManager:show(dialog)
end

function Game:menuItems(frame)
    if self.handover and not self.s.over then
        -- between goes the map stays hidden
        return { { text = _("New game…"), callback = function() self:newGameDialog(frame) end } }
    end
    local extra = {}
    if self.s.over then
        extra = { { text = _("Final results"), callback = function() self:showEnd() end } }
    elseif self.s.free then
        extra = { { text = _("Finish the game…"), callback = function() self:finishDialog() end } }
    end
    local list = {
        { text = _("Whole map"), callback = function() self:showWholeMap() end },
        { text = _("Scores"), callback = function() self:showScores() end },
        { text = _("Cities…"), callback = function() self:showCities() end },
        { text = Core.wakes(self.s) and _("Wake units near rivals: On") or _("Wake units near rivals: Off"),
            callback = function()
                self.s.wake = not Core.wakes(self.s)
                self:save()
                UIManager:show(InfoMessage:new{
                    text = self.s.wake and _("Sentries and explorers will wake when a rival comes near.")
                        or _("Sentries and explorers will carry on whatever is near."),
                    timeout = 3 })
            end },
        { text = _("New game…"), callback = function() self:newGameDialog(frame) end },
    }
    for i = #extra, 1, -1 do table.insert(list, 1, extra[i]) end
    return list
end

--- After Keep playing: end the game now, on points.
function Game:finishDialog()
    UIManager:show(ConfirmBox:new{
        text = _("Finish the game now? The scores as they stand decide who has won."),
        ok_text = _("Finish"),
        ok_callback = function()
            Core.finish(self.s)
            self.s.over.told = self.s.over.told or {}
            self.s.over.told[self:viewer()] = true
            self:save()
            self:refresh("full")
            self:showEnd()
        end,
    })
end

--- Online play (Band Tools & Games' lobby): see bkingonline.lua (loaded when needed, as it builds on this file).
function Game.onlineState(settings, prev)
    return require("bkingonline").onlineState(settings, prev)
end

function Game.newOnline(settings, host, g)
    return require("bkingonline").newOnline(settings, host, g)
end

return Game
