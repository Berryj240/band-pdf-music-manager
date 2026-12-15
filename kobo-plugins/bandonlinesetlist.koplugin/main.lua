--[[--
Band Online Setlist Builder: make a setlist on the Kobo and save it to the band website, as its
setlist builder does. Every Kobo then builds its parts at its next sync (Band Sync Tool).

The screens are Band Sync Tool's (bssetlist.lua), shared with Band Offline Setlist Builder; this
plugin only says where the music list comes from (the band website) and what saving does.
A Kobo never replaces or deletes a setlist on the website: a title that's already used is refused
by the website, which offers a free "… V2" title instead.

Needs Band Sync Tool 0.8.0 (signed in): the website address, this Kobo's key and the player's
name are its. Settings (the draft setlist): koreader/settings/bandonlinesetlist.lua.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local LuaSettings = require("luasettings")
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local T = require("ffi/util").template
local _ = require("gettext")

local CREDIT = "Band Music Manager · created by John Berry"
local MENU_KEY = "band_online_setlist"
local NAME = _("Band Online Setlist Builder")

local Online = WidgetContainer:extend{
    name = "bandonlinesetlist",
    is_doc_only = false,
}

local function info(text, timeout)
    UIManager:show(InfoMessage:new{ text = text, timeout = timeout })
end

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

function Online:init()
    placeInToolsMenu()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandonlinesetlist.lua")
    self.ui.menu:registerToMainMenu(self)
end

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c) return string.format("%%%02X", c:byte()) end))
end

--- Band Sync Tool and its modules, or nil + why.
function Online:sync()
    local bs = self.ui and self.ui.bandsync
    local ok_e, Editor = pcall(require, "bssetlist")
    local ok_a, Api = pcall(require, "bsapi")
    if not (bs and bs.website and ok_e and ok_a) then
        return nil, _("This needs Band Sync Tool 0.8.0 or later. Sync your music once so Band Updater brings it.")
    end
    return bs, Editor, Api
end

--- One call to the website with a "still working" line that moves while it waits (Band Sync Tool
-- 1.2.2+); with an older Band Sync Tool, the message is shown once as before.
local function call(Api, text, site, path, opts)
    if Api.request_shown then return Api.request_shown(site, path, opts, text) end
    Trapper:info(text)
    return Api.request(site, path, opts)
end

--- The website's answer to a call: data, or nil + a message for the player.
local function answer(Api, code, data, err)
    if code == 200 and data and data.status == "success" then return data end
    if code == 401 then
        return nil, _("This Kobo has been signed out of the band website. Choose Tools → Band Sync Tool → Sync music now to sign in again.")
    end
    return nil, Api.describe(code, data, err)
end

function Online:source(bs, Api)
    local site, key = bs:website()
    local src = { online = true, make_text = _("MAKE THE SETLIST FOR ALL BAND KOBOS"), about = self:aboutText() }

    function src:ensembles(done)
        bs:runOnline(function()
            -- only the ensembles this player has parts in (1.0.2), as Band Offline Setlist Builder
            local who = bs:getPlayer()
            local path = "/api/kobo/builder" .. (who and who ~= "" and ("?player=" .. urlencode(who)) or "")
            local d, err = answer(Api, call(Api, _("Asking the band website for its ensembles…\n\nThis can take up to a minute if nobody has used it for a while."),
                site, path, { key = key }))
            Trapper:clear()
            if d and type(d.ensembles) == "table" and #d.ensembles == 0 then
                return done(nil, T(_("No parts have been set up for %1 in any of the band's ensembles yet, so there are no setlists to make here.\n\nIf that's not right, ask whoever looks after the band's music."), who or _("This Kobo's player")))
            end
            done(d and d.ensembles, err)
        end)
    end

    function src:load(ens, done)
        bs:runOnline(function()
            local d, err = answer(Api, call(Api, T(_("Getting %1's music…"), ens.name),
                site, "/api/kobo/builder?ensemble=" .. urlencode(ens.id), { key = key }))
            Trapper:clear()
            if not d then return done(nil, err) end
            local setlists = {}
            for _i, s in ipairs(d.setlists or {}) do
                s.label = s.status == "archived" and _("archived") or nil
                table.insert(setlists, s)
            end
            done({ pieces = d.pieces or {}, lengths = d.lengths or {}, filters = d.filters or {},
                   setlists = setlists, website_titles = setlists,
                   logos = type(d.logos) == "table" and d.logos or {} })
        end)
    end

    -- A logo's picture for the chooser: on this Kobo already, or fetched now (Band Sync Tool 1.5.0).
    function src:logoPath(logo)
        if bs.logoFile then return bs:logoFile(logo) end
    end

    -- A loaded setlist keeps its name only if it's free: the website's can't be replaced from here.
    function src:loadedTitle(title, data)
        local Core = require("bssetcore")
        local taken = {}
        for _i, s in ipairs(data.website_titles or {}) do taken[#taken + 1] = s.title end
        return Core.free_title(title, taken)
    end

    function src:make(editor, state)
        local Core = require("bssetcore")
        local n = Core.count_pieces(state.entries)
        UIManager:show(ConfirmBox:new{
            text = T(_("Make “%1” for every band Kobo?\n\n%2 for %3. Title page: %4%6, index page: %5.\n\nIt's saved to the band website and put on this Kobo now; every other Kobo with these parts builds it at its next sync."),
                     state.title, n == 1 and _("1 piece") or T(_("%1 pieces"), n), state.ensemble.name,
                     state.include_title and _("yes") or _("no"), state.include_index and _("yes") or _("no"),
                     state.logo and T(_(" (logo: %1)"), state.logo) or ""),
            ok_text = _("Make it"),
            ok_callback = function() src:save(editor, state) end,
        })
    end

    function src:save(editor, state)
        local player = bs:getPlayer()
        if not player then return bs:choosePlayer(function() src:save(editor, state) end) end
        bs:runOnline(function()
            local code, data, err = call(Api, _("Saving the setlist to the band website…"), site, "/api/kobo/setlist",
                { key = key, body = { player = player, ensemble = state.ensemble.id, title = state.title,
                  pieces = state.entries, include_title = state.include_title, include_index = state.include_index,
                  logo = state.logo } })
            Trapper:clear()
            if code == 409 and data and data.code == "exists" then
                local suggest = type(data.suggest) == "string" and data.suggest or nil
                local dialog
                local buttons = {}
                if suggest then
                    table.insert(buttons, {{ text = T(_("Save it as “%1”"), suggest), callback = function()
                        UIManager:close(dialog)
                        editor.title = suggest
                        editor:saveDraft()
                        editor:refreshMain()
                        state.title = suggest
                        src:save(editor, state)
                    end }})
                end
                table.insert(buttons, {{ text = _("Change the title myself"), callback = function()
                    UIManager:close(dialog)
                    editor:editTitle()
                end }})
                table.insert(buttons, {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }})
                dialog = ButtonDialog:new{ title = data.message or _("That title is already used."), buttons = buttons }
                UIManager:show(dialog)
                return
            end
            local d, msg = answer(Api, code, data, err)
            if not d then return info(T(_("The setlist wasn't saved.\n\n%1"), msg)) end
            editor:saved()
            local title = type(d.title) == "string" and d.title or state.title
            if d.has_parts == false then
                -- e.g. a quintet setlist made by someone with no quintet parts: it's on the website
                -- for the ensemble's players; there's nothing of it for this Kobo.
                return info(T(_("Saved “%1” to the band website.\n\nYou have no parts in %2, so there's nothing of it to put on this Kobo. Its players get it at their next sync."),
                    title, state.ensemble.name))
            end
            -- Put this player's parts of it on this Kobo straight away (1.1.0: no question).
            local quick = type(d.sync) == "table" and type(d.sync.ensembles) == "table" and bs.buildSetlist
            editor:closeAll()
            UIManager:nextTick(function()
                if quick then bs:buildSetlist(d.sync, state.ensemble.id, title) else bs:syncNow() end
            end)
        end)
    end

    return src
end

function Online:open()
    local bs, Editor, Api = self:sync()
    if not bs then return info(Editor) end
    if not bs:website() then
        return info(_("This Kobo isn't signed in to the band website yet.\n\nChoose Tools → Band Sync Tool → Sync music now first."))
    end
    local settings = self.settings
    Editor.open{
        name = NAME,
        settings = {
            get = function(k, d) local v = settings:readSetting(k); if v == nil then return d end; return v end,
            set = function(k, v) settings:saveSetting(k, v); settings:flush() end,
        },
        source = self:source(bs, Api),
    }
end

function Online:aboutText()
    return T(_("%1 %2\n\nMake a setlist for the band here: it's saved to the band website (the same as its setlist builder) and your parts are put on this Kobo straight away. Every other Kobo builds its parts at its next sync.\n\nSetlists already on the website can't be replaced or deleted from a Kobo: give a new one its own title (the builder offers “… V2”).\n\nNo Wi-Fi? Band Offline Setlist Builder makes a setlist on this Kobo only.\n\n%3"),
                       NAME, self.version or "", CREDIT)
end

function Online:addToMainMenu(menu_items)
    menu_items[MENU_KEY] = {
        text = NAME,
        sorting_hint = "tools",
        sub_item_table = {
            { text = _("Make a setlist"), callback = function() self:open() end },
            { text = _("About"), keep_menu_open = true, callback = function()
                info(self:aboutText())
            end },
        },
    }
end

return Online
