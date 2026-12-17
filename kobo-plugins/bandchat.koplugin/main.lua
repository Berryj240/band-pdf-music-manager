--[[--
Band Tools & Games: the home of the band's tools (Metronome, Speech Timer) and games (ported from JBs
Games). Was Band Tools & Games until 1.2.0 (17 Dec 2026), when the band chat was removed (nobody used it).
The folder, plugin name, menu key and settings file keep their old names (bandchat), so updates, the
games' links to it and saved scores carry on.

Tools → Band Tools & Games:
    <each tool, then each game>   tools first (band_game.tool = true), then games, each by `order`;
                                  e.g. Noughts and crosses → Against the computer /
                                  Two players on this device / Against a band member (online)
    Add more tools & games…       Band Updater → Add or remove (its tools-and-games list)
    Your name                     Band Sync Tool's "Who are you?"
    About

This plugin is essential (on every band Kobo). Each game is its own optional plugin, so a Kobo
only carries the games its player wants, and a game can be added without touching this one.
Everything games share lives here: the screen every game sits in (bcframe.lua, with its big
"Back to music"), talking to the band website without freezing (bcnet.lua), the online lobby
(bconline.lua) and the player's name (bcplayer.lua).

A game plugin
-------------
Its main.lua is a WidgetContainer with a `band_game` table, which is all this plugin looks for
(KOReader builds menus after every plugin has loaded, so they can find each other in self.ui):

    band_game = {
        id = "ttt",               -- the game's short name on the band website (letters, digits, _)
        name = _("Noughts and crosses"),
        blurb = _("Three in a row..."),
        order = 40,               -- place in the menu (smaller first; tools come before games)
        tool = true,              -- optional (1.2.0): a tool (Metronome, Speech Timer), listed first
        module = "btttgame",      -- the game module (required when a game opens: KOReader only
                                  -- puts plugin folders on the module path after loading them all)
        computer = true,          -- "Against the computer" (the game's new(settings) with no mode)
        two = true,               -- "Two players on this device" (new(settings, {mode = "two"}))
        online = true,            -- "Against a band member (online)"
        first = _("White"), second = _("Black"),  -- optional: online, the challenger picks a side
        draws = true,             -- optional: online, Offer draw
        words = true,             -- optional: online is "band words" (Hangman) instead of challenges
    }

The game module returns a table with:
    new(settings, opts)               → a game for bcframe.lua (build, save, menuItems, rules, ...)
    onlineState(settings, prev)       → a new online game's starting state (two-player games)
    newOnline(settings, online, g)    → the screen for an online game g (online = bconline.lua's
                                        object: online:me(), opponent(g), canMove(g), sendMove(g,
                                        state, result), gameButtons(g), infoText(g), endText(g), …)
    newBandWord(settings, online, w)  → band words: the screen for one word
    randomWord()                      → band words: word, hint for "Random band word"
`settings` is the game plugin's own koreader/settings/<plugin name>.lua.
]]

local DataStorage = require("datastorage")
local Frame = require("bcframe")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local Player = require("bcplayer")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local T = require("ffi/util").template
local _ = require("gettext")

local MENU_KEY = "band_chat"
local AGAINST_COMPUTER = _("Against the computer")
local TWO_PLAYERS = _("Two players on this device")
local AGAINST_BAND = _("Against a band member (online)")

local BandChat = WidgetContainer:extend{
    name = "bandchat",
    is_doc_only = false,
}

--- Our Tools line, in alphabetical order with the other band plugins' (after Cloud storage / Statistics).
local function placeInToolsMenu()
    -- (12 Nov 2026) Every band plugin with a Tools line puts itself next to the others and then sorts all
    -- of them that are installed into one block in alphabetical order (whichever loads first, the result
    -- is the same). The same function is in each plugin; Band Updater stays under More tools.
    local BAND_TOOLS = { "band_chat", "band_offline_setlist", "band_online_setlist", "band_annotator",
                         "band_raw_pdf_merger", "band_sync" }
    local rank = {}
    for i, k in ipairs(BAND_TOOLS) do rank[k] = i end
    local function place(module_name, anchors)
        local ok, order = pcall(require, module_name)
        local tools = ok and type(order) == "table" and order.tools
        if type(tools) ~= "table" then return end
        local have = false
        for _i, k in ipairs(tools) do if k == MENU_KEY then have = true end end
        if not have then
            local at
            for i, k in ipairs(tools) do if rank[k] then at = i + 1 end end   -- beside the other band lines
            if not at then
                for _a, anchor in ipairs(anchors) do
                    for i, k in ipairs(tools) do if k == anchor then at = i + 1 end end
                    if at then break end
                end
            end
            table.insert(tools, at or (#tools + 1), MENU_KEY)
        end
        -- gather the band lines (where the first one is) and put them back in order
        local mine, first, i = {}, nil, 1
        while i <= #tools do
            if rank[tools[i]] then
                first = first or i
                table.insert(mine, table.remove(tools, i))
            else
                i = i + 1
            end
        end
        table.sort(mine, function(a, b) return rank[a] < rank[b] end)
        for j, k in ipairs(mine) do table.insert(tools, first + j - 1, k) end
    end
    place("ui/elements/filemanager_menu_order", { "cloud_storage" })
    place("ui/elements/reader_menu_order", { "statistics" })
end

function BandChat:init()
    placeInToolsMenu()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandchat.lua")
    self.game_settings = {}
    self.ui.menu:registerToMainMenu(self)
end

--- The tool and game plugins installed: { {info = band_game, plugin = the plugin}, ... } in menu order
--- (tools first, then games; each by order, then name).
function BandChat:games()
    local list, seen = {}, {}
    for _k, p in pairs(self.ui or {}) do
        -- (a plugin can sit in self.ui more than once: by its name and in the list of modules)
        if type(p) == "table" and type(p.band_game) == "table" and type(p.name) == "string"
                and not seen[p.name] then
            seen[p.name] = true
            local info = p.band_game
            if type(info.id) == "string" and type(info.module) == "string" then
                table.insert(list, { info = info, plugin = p })
            end
        end
    end
    table.sort(list, function(a, b)
        local ta, tb = a.info.tool and 0 or 1, b.info.tool and 0 or 1
        if ta ~= tb then return ta < tb end
        local oa, ob = tonumber(a.info.order) or 100, tonumber(b.info.order) or 100
        if oa ~= ob then return oa < ob end
        return tostring(a.info.name) < tostring(b.info.name)
    end)
    return list
end

--- A game plugin's own settings file (koreader/settings/<plugin name>.lua).
-- (1.0.3) KOReader names every plugin "filemanager<name>" in the file browser and "reader<name>"
-- over a piece of music, so a game used to keep two separate saved games and sets of scores
-- (settings/filemanagerband….lua and settings/readerband….lua). Both now use settings/band….lua;
-- the newest of the old files becomes it, the others are kept aside as ….before-1.0.3.
function BandChat:settingsFor(plugin_name)
    local name = tostring(plugin_name):gsub("^filemanager(band)", "%1"):gsub("^reader(band)", "%1")
    if not self.game_settings[name] then
        local dir = DataStorage:getSettingsDir()
        local main = dir .. "/" .. name .. ".lua"
        pcall(function()
            local newest, newest_t = nil, lfs.attributes(main, "modification") or -1
            local olds = {}
            for _i, prefix in ipairs({ "filemanager", "reader" }) do
                local f = dir .. "/" .. prefix .. name .. ".lua"
                local t = lfs.attributes(f, "modification")
                if t then
                    table.insert(olds, f)
                    if t > newest_t then newest, newest_t = f, t end
                end
            end
            if newest and lfs.attributes(main, "mode") then os.rename(main, main .. ".before-1.0.3") end
            for _i, f in ipairs(olds) do
                if f == newest then os.rename(f, main) else os.rename(f, f .. ".before-1.0.3") end
            end
        end)
        self.game_settings[name] = LuaSettings:open(main)
    end
    return self.game_settings[name]
end

--- Every installed game that plays online, for the lobby: { [id] = info + mod + settings }.
function BandChat:onlineGames()
    local out = {}
    for _i, g in ipairs(self:games()) do
        if g.info.online then
            local ok, mod = pcall(require, g.info.module)
            if ok and type(mod) == "table" then
                out[g.info.id] = {
                    id = g.info.id, name = g.info.name, mod = mod, settings = self:settingsFor(g.plugin.name),
                    first = g.info.first, second = g.info.second, draws = g.info.draws, words = g.info.words,
                }
            else
                logger.warn("Band Tools & Games: couldn't load", g.info.module, mod)
            end
        end
    end
    return out
end

--- Reopen the last piece of music read (used when a game was started from the file browser).
function BandChat:reopenMusic()
    local last = G_reader_settings:readSetting("lastfile")
    if type(last) == "string" and lfs.attributes(last, "mode") == "file" then
        local ReaderUI = require("apps/reader/readerui")
        ReaderUI:showReader(last)
    end
end

--- Open a tool or game. mode: nil (against the computer, or the tool/game itself), "two"
-- (two players on this device) or "online" (against a band member: that game's lobby).
function BandChat:launch(entry, mode)
    local info = entry.info
    local ok, game = pcall(function()
        if mode == "online" then
            return require("bconline").new(self.settings, { games = self:onlineGames(), type = info.id })
        end
        return require(info.module).new(self:settingsFor(entry.plugin.name),
            { dir = entry.plugin.path, mode = mode })
    end)
    if not ok then
        logger.warn("Band Tools & Games: couldn't start", info.id, game)
        UIManager:show(InfoMessage:new{ text = T(_("%1 couldn't start (details in crash.log)."), info.name) })
        return
    end
    -- Started from a piece of music? Then it's still open underneath and closing the game is enough.
    local from_music = self.ui and self.ui.document ~= nil
    local frame = Frame:new{
        ui = self.ui,
        title = info.name,
        game = game,
        on_back = (not from_music) and function() self:reopenMusic() end or nil,
        on_other_games = function() self:showGameList() end,
    }
    -- ⋯ → the game's other ways to play
    do
        local switches = {}
        local function offer(label, other, allowed)
            if allowed and other ~= mode then
                table.insert(switches, { label = label, on_switch = function() self:launch(entry, other) end })
            end
        end
        offer(_("Play the computer instead"), nil, info.computer)
        offer(_("Two players on this device instead"), "two", info.two)
        offer(_("Play a band member instead"), "online", info.online)
        if #switches > 0 then frame.switches = switches end
    end
    UIManager:show(frame)
    frame:start()
end

--- The ways a game can be played: { {label, mode}, ... }.
local function modes(info)
    local out = {}
    if info.computer then table.insert(out, { AGAINST_COMPUTER, nil }) end
    if info.two then table.insert(out, { TWO_PLAYERS, "two" }) end
    if info.online then table.insert(out, { info.words and _("Band words (online)") or AGAINST_BAND, "online" }) end
    return out
end

--- The home screen (1.1.0): a tile per installed tool, then per game, "More tools & games" last.
function BandChat:showGameList()
    if self.home_open and not self.home_open.closing then return end   -- already showing
    local tiles = {}
    for _i, g in ipairs(self:games()) do
        local ms = modes(g.info)
        if #ms == 1 then
            table.insert(tiles, { title = g.info.name, sub = g.info.blurb,
                callback = function(home) home:close(function() self:launch(g, ms[1][2]) end) end })
        elseif #ms > 1 then
            table.insert(tiles, { title = g.info.name, sub = g.info.blurb,
                callback = function() self:showModes(g, ms) end })
        end
    end
    table.insert(tiles, { title = "+  " .. _("More tools & games"), sub = _("Add or remove tools and games"),
        callback = function(home) home:close(function() self:showMoreGames() end) end })
    local from_music = self.ui and self.ui.document ~= nil
    local ok, home = pcall(function()
        return require("bcgameshome").new{
            ui = self.ui, tiles = tiles,
            on_back = (not from_music) and function() self:reopenMusic() end or nil,
        }
    end)
    if ok then
        self.home_open = home
        UIManager:show(home, "full")
    else
        logger.warn("Band Tools & Games: couldn't draw the games home:", home)
        self:showGameDialog()
    end
end

--- The old plain list, kept for a KOReader that can't draw the games home.
function BandChat:showGameDialog()
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local rows = {}
    local function row(text, cb)
        table.insert(rows, { { text = text, callback = function() UIManager:close(dialog); cb() end } })
    end
    for _i, g in ipairs(self:games()) do
        local ms = modes(g.info)
        if #ms == 1 then
            row(g.info.name, function() self:launch(g, ms[1][2]) end)
        elseif #ms > 1 then
            row(g.info.name .. " …", function() self:showModes(g, ms) end)
        end
    end
    row("+  " .. _("More tools & games"), function() self:showMoreGames() end)
    table.insert(rows, { { text = _("Close"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = _("Band Tools & Games"), title_align = "center", buttons = rows, width_factor = 0.5 }
    UIManager:show(dialog)
end

--- A game's ways to play (from the games list).
function BandChat:showModes(g, ms)
    local ButtonDialog = require("ui/widget/buttondialog")
    local dialog
    local rows = {}
    for _i, m in ipairs(ms) do
        table.insert(rows, { { text = m[1], callback = function()
            UIManager:close(dialog)
            if self.home_open and not self.home_open.closing then self.home_open:close(function() self:launch(g, m[2]) end) else self:launch(g, m[2]) end
        end } })
    end
    table.insert(rows, { { text = "◀  " .. _("Back to Tools & Games"), callback = function() UIManager:close(dialog); self:showGameList() end } })
    dialog = ButtonDialog:new{ title = g.info.name, title_align = "center", buttons = rows, width_factor = 0.5 }
    UIManager:show(dialog)
end

--- "Add more tools & games…" (1.0.4: straight to Band Updater's Add or remove, where they're added: each
-- tool and game is its own plugin). Without Band Updater, a note saying where they come from.
function BandChat:showMoreGames()
    local updater = self.ui and self.ui.bandupdater
    if updater and type(updater.showManage) == "function" then
        -- (1.1.0) only the tools and games; an older Band Updater ignores the option and shows everything
        updater:showManage({ games = true })
        return
    end
    UIManager:show(InfoMessage:new{
        text = _("Each tool and game is its own plugin. Add them in Band Updater → Add or remove band plugins."),
    })
end

function BandChat:addToMainMenu(menu_items)
    menu_items[MENU_KEY] = {
        text = _("Band Tools & Games"),
        sorting_hint = "tools",
        -- built each time it opens, so a game added by Band Updater shows after the restart
        sub_item_table_func = function() return self:menuItems() end,
    }
end

function BandChat:menuItems()
    local items = {}
    local games = self:games()
    for _i, g in ipairs(games) do
        local ms = modes(g.info)
        if #ms == 1 then
            table.insert(items, { text = g.info.name, callback = function() self:launch(g, ms[1][2]) end })
        elseif #ms > 1 then
            local sub = {}
            for _j, m in ipairs(ms) do
                table.insert(sub, { text = m[1], callback = function() self:launch(g, m[2]) end })
            end
            table.insert(items, { text = g.info.name, sub_item_table = sub })
        end
    end
    if #games == 0 then
        table.insert(items, { text = _("No tools or games yet: add some with Add more tools & games…"), enabled = false })
    end
    items[#items].separator = true
    table.insert(items, { text = _("Add more tools & games…"), callback = function() self:showMoreGames() end })
    table.insert(items, {
        text_func = function() return T(_("Your name: %1"), Player.me() or _("not chosen")) end,
        keep_menu_open = true,
        callback = function(touchmenu) Player.choose(function() if touchmenu then touchmenu:updateItems() end end) end,
    })
    table.insert(items, {
        text = _("About"),
        keep_menu_open = true,
        callback = function()
            local lines = {}
            for _i, g in ipairs(games) do
                table.insert(lines, g.info.name .. ": " .. (g.info.blurb or ""))
            end
            UIManager:show(InfoMessage:new{
                text = T(_("Band Tools & Games %1\n\nThe band's tools (a metronome, a speech timer) and small games for quiet moments. Tap \"Back to music\" at any time: your game is saved and the music is back straight away.\n\n%2\n\nBand Music Manager · created by John Berry"),
                    self.version or "?", table.concat(lines, "\n")),
            })
        end,
    })
    return items
end

return BandChat
