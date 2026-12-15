--[[--
Band Updater: keeps the band plugins on this Kobo up to date from the band website.
(From JBs Updater 1.4.0, for Band Music Manager. Version notes below in brackets are JBs'.)

Band Sync Tool's "Sync music now" calls checkAndInstall() (after annotations,
before music); Tools → More tools → Band Updater → "Check for plugin updates now" does the same.

- The website serves the plugins and a manifest: each plugin's version and every file's
  size and SHA-1 (kobo-plugins/ in the repo, plus plugins not released yet from
  kobo-plugins-beta/; bmm/plugins.py kobo_manifest).
- Only plugins already on this Kobo are updated, and only to a newer version, so a
  beta copied on by USB is never replaced by an older release.
- "Add or remove band plugins" (1.1.0) lists the band's plugins from the website: a
  player can add one this Kobo hasn't got, or remove one (moved aside as .removed).
  Band Sync Tool and this updater are always installed.
- Essential plugins (1.3.0, `band_essential = true` in a plugin's _meta.lua, `essential` in
  the manifest) are added to this Kobo at a check if it hasn't got them, and can't be
  removed by the player. The remove list still wins.
- "Beta test versions" (1.1.0) switches this Kobo to the beta channel: the website then
  also offers kobo-plugins-beta/ (whichever is newer, beta or release). Switching back
  puts the released version of every plugin back, older or not; until that has worked
  (back_to_released in the state file) each check tries again.
- Each update is downloaded into <plugin>.koplugin.new and every file checked. Only
  then is the current folder renamed to <plugin>.koplugin.old (the rollback copy) and
  the new one moved into place. A failed download changes nothing. Files whose size and
  SHA-1 match the copy already installed are copied across, not downloaded (1.4.0).
- After the restart, if an updated plugin didn't load, its .old copy is put back
  (the broken one is kept as .koplugin.bad) and that version isn't tried again.
- The manifest's remove list moves plugins aside as <plugin>.koplugin.removed.
  Band Sync Tool and this updater can never be removed that way.
- Settings and annotations live in koreader/settings and are never touched.
  This plugin's own state, the channel (update_channel) included: koreader/settings/bandupdater.lua.

Folders ending .new/.old/.bad/.removed don't end in .koplugin, so KOReader ignores them.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local InfoMessage = require("ui/widget/infomessage")
local BUCore = require("bucore")
local BUNet = require("bunet")
local BURestore = require("burestore")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local NetworkMgr = require("ui/network/manager")
local PluginLoader = require("pluginloader")
local Device = require("device")
local Screen = Device.screen
local Trapper = require("ui/trapper")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local sha2 = require("ffi/sha2")
local util = require("util")
local T = ffiutil.template
local _ = require("gettext")

local Updater = WidgetContainer:extend{
    name = "bandupdater",
    is_doc_only = false,
}

-- Checked once per KOReader run (the plugin module stays loaded; instances don't).
local load_check_done = false

local function log(...) logger.warn("Band Updater:", ...) end

local function is_dir(p) return lfs.attributes(p, "mode") == "directory" end

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local data = f:read("*a")
    f:close()
    return data
end

local function purge(path)
    if is_dir(path) then
        local ok, err = ffiutil.purgeDir(path)
        if not ok and err then log("couldn't remove", path, err) end
    end
end

--- Put our entry in Tools → More tools, just after "Plugin management".
--- (Before 1.0.1 it sat in the main Tools menu.) Not found → end of More tools.
local function placeInMoreTools()
    local function insert(module_name)
        local ok, order = pcall(require, module_name)
        local more = ok and type(order) == "table" and order.more_tools
        if not more then return end
        for _i, key in ipairs(more) do
            if key == "band_updater" then return end
        end
        for i, key in ipairs(more) do
            if key == "plugin_management" then
                table.insert(more, i + 1, "band_updater")
                return
            end
        end
        table.insert(more, "band_updater")
    end
    insert("ui/elements/filemanager_menu_order")
    insert("ui/elements/reader_menu_order")
end

function Updater:init()
    placeInMoreTools()
    self.state = LuaSettings:open(DataStorage:getSettingsDir() .. "/bandupdater.lua")
    self.ui.menu:registerToMainMenu(self)
    if not load_check_done then
        load_check_done = true
        -- After every plugin has been started, see whether the last update worked.
        UIManager:nextTick(function()
            pcall(self.showAfterRestart, self)
            self:checkLastUpdate()
        end)
    end
end

---------------------------------------------------------------------------
-- Where plugins live
---------------------------------------------------------------------------

--- The folders plugins are loaded from: this plugin's own first.
function Updater:pluginDirs()
    local dirs, seen = {}, {}
    local function add(d)
        if not d or not is_dir(d) then return end
        local real = ffiutil.realpath(d) or d
        if seen[real] then return end
        seen[real] = true
        table.insert(dirs, (d:gsub("/+$", "")))
    end
    if self.path then add(self.path:match("^(.*)/[^/]+$")) end
    add(DataStorage:getDataDir() .. "/plugins")
    add("plugins")
    return dirs
end

--- { [folder] = {version, fullname, dir, path} } for every plugin folder found.
function Updater:findInstalled()
    local installed = {}
    for _i, dir in ipairs(self:pluginDirs()) do
        for entry in lfs.dir(dir) do
            local path = dir .. "/" .. entry
            if entry:sub(-9) == ".koplugin" and not installed[entry] and is_dir(path) then
                local meta = BUCore.read_meta(read_file(path .. "/_meta.lua"))
                installed[entry] = { version = meta.version, fullname = meta.fullname, dir = dir, path = path }
            end
        end
    end
    return installed
end

--- Where a newly added plugin goes: the folder this updater is in.
function Updater:installDir()
    return self:pluginDirs()[1] or (DataStorage:getDataDir() .. "/plugins")
end

--- "beta" or "stable".
function Updater:channel()
    return self.state:readSetting("update_channel") == "beta" and "beta" or "stable"
end

--- Where a folder (or its .old copy) is, for a rollback.
function Updater:findFolder(folder)
    for _i, dir in ipairs(self:pluginDirs()) do
        if is_dir(dir .. "/" .. folder) or is_dir(dir .. "/" .. folder .. ".old") then
            return dir .. "/" .. folder
        end
    end
end

---------------------------------------------------------------------------
-- Installing
---------------------------------------------------------------------------

--[[--
Download, check and swap in one plugin. Returns true or nil + reason (nothing changed).
u = {folder, entry (from the manifest), installed (nil for a plugin this Kobo hasn't got)}.
channel = the manifest's channel (the files come from the same place).
]]
function Updater:installOne(cfg, u, notify, channel)
    local entry = u.entry
    local fresh = not u.installed
    local target = fresh and (self:installDir() .. "/" .. u.folder) or u.installed.path
    if fresh and is_dir(target) then return nil, _("it's already on this Kobo") end
    local new_dir, old_dir = target .. ".new", target .. ".old"
    purge(new_dir)
    if not util.makePath(new_dir) then return nil, _("couldn't make a folder for it") end
    local name = BUCore.display_name(u.folder, entry.fullname or (u.installed and u.installed.fullname))
    local doing = fresh and _("Adding %1… (file %2 of %3)") or _("Updating %1… (file %2 of %3)")
    local reused = 0
    for i, f in ipairs(entry.files) do
        notify(T(doing, name, i, #entry.files))
        local dest = new_dir .. "/" .. f.path
        local parent = dest:match("^(.*)/[^/]+$")
        if parent ~= new_dir and not util.makePath(parent) then
            purge(new_dir)
            return nil, _("couldn't make a folder for it")
        end
        -- 1.4.0: a file already on this Kobo with the same size and SHA-1 is copied
        -- from the current folder instead of downloaded (e.g. the Games' chess engine).
        local same = not fresh and read_file(target .. "/" .. f.path)
        if same and (#same ~= f.size or sha2.sha1(same) ~= f.sha1:lower()) then same = nil end
        if same then
            local fh = io.open(dest, "wb")
            local wrote = fh and fh:write(same)
            if fh then fh:close() end
            if wrote then reused = reused + 1 else same = nil end
        end
        if not same then
            local ok, err = BUNet.download(cfg, u.folder, f.path, dest, channel)
            if not ok then
                purge(new_dir)
                return nil, err
            end
        end
        local data = read_file(dest)
        if not data or #data ~= f.size or sha2.sha1(data) ~= f.sha1:lower() then
            log("file didn't check out:", u.folder, f.path, data and #data, f.size)
            purge(new_dir)
            return nil, _("a file didn't download completely")
        end
    end
    if reused > 0 then log(u.folder, "kept", reused, "unchanged of", #entry.files, "files") end
    -- Everything is here and checked: swap, keeping the current version as .old.
    purge(old_dir)
    if fresh then
        -- Nothing to keep: no .old, so a version that won't start is simply taken off again.
        purge(target .. ".removed")
        local ok, err = os.rename(new_dir, target)
        if not ok then
            log("couldn't move in", new_dir, err)
            purge(new_dir)
            return nil, _("couldn't move it into place")
        end
        return true
    end
    local ok, err = os.rename(target, old_dir)
    if not ok then
        log("couldn't move aside", target, err)
        purge(new_dir)
        return nil, _("couldn't move the old version aside")
    end
    ok, err = os.rename(new_dir, target)
    if not ok then
        log("couldn't move in", new_dir, err)
        os.rename(old_dir, target)
        purge(new_dir)
        return nil, _("couldn't move the new version into place")
    end
    return true
end

--- Move a plugin aside (remove list). Returns true or nil + reason.
function Updater:removeOne(installed)
    local target = installed.path
    local aside = target .. ".removed"
    purge(aside)
    local ok, err = os.rename(target, aside)
    if not ok then
        log("couldn't remove", target, err)
        return nil
    end
    return true
end

--- The website's manifest for a channel, checked. Returns it or nil + reason.
function Updater:fetchManifest(cfg, channel)
    -- (1.3.0) tell the website which band plugins are here, for its Kobos page (never stops a check)
    local ok, installed = pcall(function() return self:findInstalled() end)
    local manifest, err = BUNet.manifest(cfg, channel, ok and installed or nil)
    if manifest then
        local good
        good, err = BUCore.check_manifest(manifest)
        if not good then manifest = nil end
    end
    return manifest, err
end

--[[--
Check the website and install what's newer. Safe to call from a Trapper coroutine.
notify(text) shows progress. Never throws. Returns { line = text for the summary,
restart = true if KOReader should be restarted to use what changed }.
]]
function Updater:checkAndInstall(notify)
    notify = notify or function() end
    local ok, result = xpcall(function() return self:_checkAndInstall(notify) end, debug.traceback)
    if ok then return result end
    log("unexpected error:", result)
    return { line = _("Plugin updates: something went wrong (details in crash.log)."), restart = false }
end

function Updater:_checkAndInstall(notify)
    local cfg, err = BUNet.config()
    if not cfg then
        return { line = T(_("Plugin updates not checked: %1"), err), restart = false }
    end
    notify(_("Checking for plugin updates…"))
    local channel = self:channel()
    local back = channel == "stable" and self.state:readSetting("back_to_released") and true or false
    local manifest
    BUNet.wait_text = _("Checking for plugin updates…")    -- shown over the moving line (1.1.0)
    manifest, err = self:fetchManifest(cfg, channel)
    BUNet.wait_text = nil
    if not manifest then
        return { line = T(_("Plugin updates not checked: %1."), err), restart = false }
    end

    local installed = self:findInstalled()
    local plan = BUCore.plan(manifest, installed, self.state:readSetting("bad") or {},
        { back_to_released = back })
    self.state:saveSetting("last_check", os.time())
    local lines, changed, all_done = {}, false, true
    local function add_unreleased()
        for _i, folder in ipairs(plan.unreleased) do
            table.insert(lines, T(_("%1 %2 has no released version yet, so it stays as it is."),
                BUCore.display_name(folder, installed[folder].fullname), installed[folder].version or ""))
        end
    end
    local function add_waiting()
        for _i, w in ipairs(plan.waiting or {}) do
            local needs = {}
            for _j, r in ipairs(w.unmet) do table.insert(needs, T(_("%1 %2"), r.name, r.version)) end
            table.insert(lines, T(_("%1 will be added once this Kobo has %2."),
                BUCore.display_name(w.folder, w.entry.fullname), table.concat(needs, ", ")))
        end
    end
    if #plan.updates == 0 and #plan.removals == 0 then
        add_unreleased()
        add_waiting()
        if back then self.state:delSetting("back_to_released") end
        self.state:flush()
        if #lines > 0 then
            return { line = table.concat(lines, "\n"), restart = false, up_to_date = true }
        end
        return { line = channel == "beta" and _("Plugins: all up to date (beta test versions).")
            or _("Plugins: all up to date."), restart = false, up_to_date = true }
    end

    local pending = self.state:readSetting("pending_check") or {}
    for _i, u in ipairs(plan.updates) do
        u.installed = installed[u.folder]
        local name = BUCore.display_name(u.folder,
            (u.installed and u.installed.fullname) or (u.entry and u.entry.fullname))
        local done, why = self:installOne(cfg, u, notify, manifest.channel or channel)
        if done and u.fresh then
            changed = true
            pending[u.folder] = { version = u.to, name = name, fresh = true }
            table.insert(lines, T(_("Added %1 %2 (the band wants it on every Kobo)."), name, u.to))
        elseif u.fresh then
            all_done = false
            table.insert(lines, T(_("%1 not added: %2. It'll try again next time."), name, why))
        elseif done then
            changed = true
            pending[u.folder] = { version = u.to, from = u.from, name = name }
            if u.older then
                table.insert(lines, T(_("Back to the released %1: %2 → %3"), name, u.from or "?", u.to))
            else
                table.insert(lines, T(_("Updated %1: %2 → %3"), name, u.from or "?", u.to))
            end
        else
            all_done = false
            table.insert(lines, T(_("%1 not updated: %2. It'll try again next time."), name, why))
        end
    end
    add_unreleased()
    add_waiting()
    if back and all_done then self.state:delSetting("back_to_released") end
    for _i, folder in ipairs(plan.removals) do
        local name = BUCore.display_name(folder, installed[folder].fullname)
        if self:removeOne(installed[folder]) then
            changed = true
            table.insert(lines, T(_("Removed %1 (no longer used)."), name))
        end
    end
    self.state:saveSetting("pending_check", next(pending) and pending or nil)
    self.state:saveSetting("last_result", table.concat(lines, "\n"))
    self.state:flush()
    return { line = table.concat(lines, "\n"), restart = changed }
end

---------------------------------------------------------------------------
-- After a restart: did the updated plugins load?
---------------------------------------------------------------------------

function Updater:checkLastUpdate()
    local pending = self.state:readSetting("pending_check")
    if type(pending) ~= "table" or next(pending) == nil then return end
    self.state:delSetting("pending_check")
    local loaded = PluginLoader.loaded_plugins
    if type(loaded) ~= "table" then
        self.state:flush()
        return
    end
    local disabled = G_reader_settings:readSetting("plugins_disabled") or {}
    local bad = self.state:readSetting("bad") or {}
    local put_back, taken_off = {}, {}
    for folder, info in pairs(pending) do
        local name = folder:gsub("%.koplugin$", "")
        if not disabled[name] and not loaded[name] and BUCore.safe_folder(folder) then
            log("updated plugin didn't load:", folder, info.version)
            bad[folder] = info.version
            local target = self:findFolder(folder)
            if target and is_dir(target .. ".old") then
                purge(target .. ".bad")
                if is_dir(target) then os.rename(target, target .. ".bad") end
                if os.rename(target .. ".old", target) then
                    table.insert(put_back, T(_("%1 %2"), info.name or name, info.from or ""))
                end
            elseif target and info.fresh and is_dir(target) then
                -- Newly added, nothing to go back to: take it off again.
                purge(target .. ".bad")
                if os.rename(target, target .. ".bad") then
                    table.insert(taken_off, info.name or name)
                end
            end
        end
    end
    self.state:saveSetting("bad", bad)
    self.state:flush()
    if #put_back > 0 or #taken_off > 0 then
        local parts = {}
        if #put_back > 0 then
            table.insert(parts, T(_("An update didn't start properly on this Kobo, so the previous version has been put back:\n%1"),
                table.concat(put_back, "\n")))
        end
        if #taken_off > 0 then
            table.insert(parts, T(_("A newly added plugin didn't start properly on this Kobo, so it has been taken off again:\n%1"),
                table.concat(taken_off, "\n")))
        end
        if not Device:canRestart() then
            UIManager:show(InfoMessage:new{
                text = table.concat(parts, "\n\n") .. "\n\n" .. _("Close KOReader and open it again to finish."),
            })
            return
        end
        UIManager:show(ConfirmBox:new{
            text = table.concat(parts, "\n\n") .. "\n\n" .. _("Restart KOReader to finish."),
            ok_text = _("Restart now"),
            cancel_text = _("Later"),
            ok_callback = function() UIManager:restartKOReader() end,
        })
    end
end

---------------------------------------------------------------------------
-- Menu
---------------------------------------------------------------------------

--[[--
Show a result. If something changed (1.2.0): where KOReader can restart itself it does
so straight away, without asking, and the result is shown once it's back
(show_after_restart). Where it can't (Android, e.g. Tolinos) it says to close and reopen.
]]
function Updater:showResult(text, restart)
    if restart and Device:canRestart() then
        self.state:saveSetting("show_after_restart", text)
        self.state:flush()
        UIManager:show(InfoMessage:new{ text = _("Restarting KOReader…") })
        UIManager:scheduleIn(1, function() UIManager:restartKOReader() end)
    elseif restart then
        UIManager:show(InfoMessage:new{
            text = text .. "\n\n" .. _("Close KOReader and open it again to finish."),
        })
    else
        UIManager:show(InfoMessage:new{ text = text })
    end
end

--- Restore band taps, gestures, sleep and view settings (1.2.0, John, 13 Nov 2026): for a player who turned the
-- band's settings down when the Kobo was set up and wants them after all. The settings come from the website
-- (the same ones Set up a Kobo writes), the differences are listed for a yes/no, then KOReader restarts.
function Updater:restoreBandSettings()
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            Trapper:info(_("Getting the band's settings…"))
            local cfg, err = BUNet.config()
            local data
            BUNet.wait_text = _("Getting the band's settings…")
            if cfg then data, err = BUNet.get_json(cfg, "/api/kobo/band-settings") end
            BUNet.wait_text = nil
            Trapper:clear()
            UIManager:setDirty("all", "ui")   -- clears the "Getting…" box from behind what comes next
            if not data then
                UIManager:show(InfoMessage:new{ text = T(_("Couldn't get the band's settings: %1"), err or "?") })
                return
            end
            local changes = BURestore.changes(data, self.ui)
            if #changes == 0 then
                UIManager:show(InfoMessage:new{ text = _("This device already has the band's taps, gestures, sleep and view settings. Nothing to change.") })
                return
            end
            local lines = {}
            for _i, c in ipairs(changes) do table.insert(lines, "• " .. c.say) end
            UIManager:show(ConfirmBox:new{
                text = T(_("Put back the band's settings? These will change:\n\n%1\n\nKOReader then restarts. Pieces you've already opened keep the view they had (a setlist made again by a sync gets the new one)."),
                    table.concat(lines, "\n")),
                ok_text = _("Put them back"),
                cancel_text = _("Cancel"),
                ok_callback = function()
                    local ok, why = BURestore.apply(changes)
                    if not ok then
                        UIManager:show(InfoMessage:new{ text = T(_("Couldn't put all of the band's settings back: %1"), why or "?") })
                        return
                    end
                    self:showResult(_("The band's taps, gestures, sleep and view settings are back."), true)
                end,
            })
        end)
    end)
end

--- The result of the last check, add or remove, if KOReader restarted itself to finish it.
function Updater:showAfterRestart()
    local text = self.state:readSetting("show_after_restart")
    if not text then return end
    self.state:delSetting("show_after_restart")
    self.state:flush()
    UIManager:show(InfoMessage:new{ text = text })
end

function Updater:checkNow()
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local r = self:checkAndInstall(function(t) Trapper:info(t) end)
            Trapper:clear()
            self:showResult(r.line, r.restart)
        end)
    end)
end

function Updater:installedText()
    local lines = {}
    local installed = self:findInstalled()
    local folders = {}
    for folder in pairs(installed) do
        if BUCore.is_jb(folder) then table.insert(folders, folder) end
    end
    table.sort(folders)
    for _i, folder in ipairs(folders) do
        local p = installed[folder]
        table.insert(lines, T("%1: %2", BUCore.display_name(folder, p.fullname), p.version or "?"))
    end
    local last = self.state:readSetting("last_check")
    table.insert(lines, "")
    if self:channel() == "beta" then
        table.insert(lines, _("Beta test versions: on"))
    end
    if last then
        table.insert(lines, T(_("Last checked: %1"), os.date("%d %b %Y %H:%M", last)))
    end
    return table.concat(lines, "\n")
end

---------------------------------------------------------------------------
-- Add or remove band plugins
---------------------------------------------------------------------------

local function version_text(v, channel)
    if not v then return "" end
    if channel == "beta" then return T(_("%1 (beta)"), v) end
    return v
end

--- The right-hand text of a row on the list.
local function row_status(row)
    if row.state == "core" then return _("Always installed")
    elseif row.state == "essential" then
        if row.update_waiting then return T(_("%1 (update waiting)"), row.have or "?") end
        return _("Always installed")
    elseif row.state == "available" then return _("Not added")
    elseif row.state == "update" then return T(_("%1 (update waiting)"), row.have or "?")
    elseif row.state == "local" then return T(_("%1 (this Kobo only)"), row.have or "?")
    end
    if row.channel == "beta" and row.have == row.version then return version_text(row.have, "beta") end
    return row.have or "?"
end

--- Fetch the list from the website (needs Wi-Fi), then show it.
--- opts.games (1.4.0): only the games for Band Chat & Games (Band Chat & Games' More games).
function Updater:showManage(opts)
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            Trapper:info(_("Getting the list of band plugins…"))
            local channel = self:channel()
            local cfg, err = BUNet.config()
            local manifest
            BUNet.wait_text = _("Getting the list of band plugins…")
            if cfg then manifest, err = self:fetchManifest(cfg, channel) end
            BUNet.wait_text = nil
            Trapper:clear()
            if not manifest then
                UIManager:show(InfoMessage:new{
                    text = T(_("Couldn't get the list of band plugins: %1"), err or "?"),
                })
                return
            end
            self:openManageMenu(cfg, manifest, opts)
        end)
    end)
end

function Updater:openManageMenu(cfg, manifest, opts)
    local games = opts and opts.games
    local rows = BUCore.catalog(manifest, self:findInstalled())
    local items = {}
    for _i, row in ipairs(rows) do
        if not games or (row.entry and BUCore.is_game(row.entry)) then
        table.insert(items, { text = row.name, mandatory = row_status(row), row = row })
        end
    end
    if #items == 0 then
        table.insert(items, { text = games and _("No games found on the band website.")
            or _("No band plugins found on the band website."), select_enabled = false })
    end
    local menu
    menu = Menu:new{
        title = games and _("Add or remove games") or _("Add or remove band plugins"),
        subtitle = manifest.channel == "beta" and _("Beta test versions are on") or nil,
        item_table = items,
        is_borderless = true,
        is_popout = false,
        covers_fullscreen = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
        -- Menu's close_callback fires after every tap, so taps are handled here instead.
        onMenuSelect = function(_menu, item)
            if item.row then self:showRow(cfg, manifest, item.row, menu) end
            return true
        end,
    }
    UIManager:show(menu, "full")   -- a flashing refresh: nothing of the music left showing on e-ink
end

--- The box for one plugin: what it is, what's on this Kobo, and Add / Remove.
function Updater:showRow(cfg, manifest, row, menu)
    local text = { row.name }
    if row.have then table.insert(text, T(_("On this Kobo: %1"), row.have)) end
    if row.version then
        table.insert(text, T(_("On the band website: %1"), version_text(row.version, row.channel)))
    end
    if row.description then
        table.insert(text, "")
        table.insert(text, row.description)
    end
    if row.state == "core" then
        table.insert(text, "")
        table.insert(text, _("The other band plugins need this one, so it can't be removed."))
    elseif row.state == "essential" then
        table.insert(text, "")
        table.insert(text, _("The band wants this on every Kobo, so it can't be removed."))
    elseif row.state == "available" and BUCore.is_essential(row.entry) then
        table.insert(text, "")
        table.insert(text, _("The band wants this on every Kobo: it's added at the next check, or add it now."))
    elseif row.state == "local" then
        table.insert(text, "")
        table.insert(text, _("The band website doesn't have this plugin, so it was probably copied onto this Kobo by hand."))
    end
    local dialog
    local action
    if row.state == "available" then
        action = { text = _("Add"), callback = function()
            UIManager:close(dialog)
            self:addPlugin(cfg, manifest, row, menu)
        end }
    elseif row.state == "installed" or row.state == "update" or row.state == "local" then
        action = { text = _("Remove"), callback = function()
            UIManager:close(dialog)
            self:confirmRemove(manifest, row, menu)
        end }
    end
    local buttons = { { text = action and _("Cancel") or _("Close"), callback = function() UIManager:close(dialog) end } }
    if action then table.insert(buttons, action) end
    dialog = ButtonDialog:new{
        title = table.concat(text, "\n"),
        title_align = "left",
        buttons = { buttons },
    }
    UIManager:show(dialog)
end

function Updater:addPlugin(cfg, manifest, row, menu)
    local installed = self:findInstalled()
    if installed[row.folder] then
        UIManager:show(InfoMessage:new{ text = T(_("%1 is already on this Kobo."), row.name) })
        return
    end
    local bad = self.state:readSetting("bad") or {}
    if bad[row.folder] == row.version then
        UIManager:show(InfoMessage:new{
            text = T(_("%1 %2 didn't start on this Kobo last time, so it won't be added again. A newer version will be."),
                row.name, row.version),
        })
        return
    end
    local unmet = BUCore.unmet(row.entry, installed, manifest)
    if #unmet > 0 then
        local lines = {}
        for _i, u in ipairs(unmet) do
            if u.have then
                table.insert(lines, T(_("%1 %2 or newer (this Kobo has %3)"), u.name, u.version, u.have))
            else
                table.insert(lines, T(_("%1 %2 or newer"), u.name, u.version))
            end
        end
        UIManager:show(InfoMessage:new{
            text = T(_("%1 needs:\n%2\n\nAdd or update that first (Check for plugin updates now updates plugins)."),
                row.name, table.concat(lines, "\n")),
        })
        return
    end
    NetworkMgr:runWhenOnline(function()
        Trapper:wrap(function()
            local ok, done, why = xpcall(function()
                return self:installOne(cfg, { folder = row.folder, entry = row.entry }, function(t) Trapper:info(t) end,
                    manifest.channel or self:channel())
            end, debug.traceback)
            Trapper:clear()
            if not ok then
                log("unexpected error adding", row.folder, done)
                done, why = nil, _("something went wrong (details in crash.log)")
            end
            if not done then
                UIManager:show(InfoMessage:new{ text = T(_("%1 wasn't added: %2."), row.name, why or "?") })
                return
            end
            local pending = self.state:readSetting("pending_check") or {}
            pending[row.folder] = { version = row.version, name = row.name, fresh = true }
            self.state:saveSetting("pending_check", pending)
            self.state:saveSetting("last_result", T(_("Added %1 %2"), row.name, row.version))
            self.state:flush()
            if menu then UIManager:close(menu) end
            self:showResult(T(_("Added %1 %2."), row.name, version_text(row.version, row.channel)), true)
        end)
    end)
end

function Updater:confirmRemove(manifest, row, menu)
    if not BUCore.can_remove(row.folder, row.entry) then return end
    local installed = self:findInstalled()
    local p = installed[row.folder]
    if not p then
        UIManager:show(InfoMessage:new{ text = T(_("%1 isn't on this Kobo."), row.name) })
        return
    end
    local users = BUCore.needed_by(row.folder, installed, manifest)
    if #users > 0 then
        UIManager:show(InfoMessage:new{
            text = T(_("%1 can't be removed, because these plugins need it:\n%2"), row.name, table.concat(users, "\n")),
        })
        return
    end
    UIManager:show(ConfirmBox:new{
        text = T(_("Remove %1 from this Kobo?\n\nIts settings (and any annotations) stay on the Kobo, so adding it again later picks up where you left off."),
            row.name),
        ok_text = _("Remove"),
        ok_callback = function()
            if not self:removeOne(p) then
                UIManager:show(InfoMessage:new{ text = T(_("%1 couldn't be removed (details in crash.log)."), row.name) })
                return
            end
            local pending = self.state:readSetting("pending_check")
            if type(pending) == "table" and pending[row.folder] then
                pending[row.folder] = nil
                self.state:saveSetting("pending_check", next(pending) and pending or nil)
            end
            self.state:saveSetting("last_result", T(_("Removed %1"), row.name))
            self.state:flush()
            if menu then UIManager:close(menu) end
            self:showResult(T(_("Removed %1."), row.name), true)
        end,
    })
end

---------------------------------------------------------------------------
-- Beta test versions
---------------------------------------------------------------------------

function Updater:setBeta(on, touchmenu_instance)
    if on then
        self.state:saveSetting("update_channel", "beta")
    else
        self.state:delSetting("update_channel")
    end
    if on then
        self.state:delSetting("back_to_released")
    else
        self.state:saveSetting("back_to_released", true)
    end
    self.state:flush()
    if touchmenu_instance then touchmenu_instance:updateItems() end
    self:checkNow()
end

function Updater:toggleBeta(touchmenu_instance)
    if self:channel() == "beta" then
        UIManager:show(ConfirmBox:new{
            text = _("Go back to the released versions of the band plugins?\n\nAny beta test versions on this Kobo will be swapped for the released ones. This needs Wi-Fi; if it can't be done now, it happens at the next check."),
            ok_text = _("Go back"),
            ok_callback = function() self:setBeta(false, touchmenu_instance) end,
        })
    else
        UIManager:show(ConfirmBox:new{
            text = _("Beta test versions are new versions of the band plugins being tried out before the whole band gets them. They may have problems.\n\nOnly turn this on if you've been asked to help test.\n\nTurn on beta test versions?"),
            ok_text = _("Turn on"),
            ok_callback = function() self:setBeta(true, touchmenu_instance) end,
        })
    end
end

---------------------------------------------------------------------------
-- Menu
---------------------------------------------------------------------------

function Updater:addToMainMenu(menu_items)
    menu_items.band_updater = {
        text = _("Band Updater"),
        sorting_hint = "more_tools",
        sub_item_table = {
            {
                text = _("Check for plugin updates now"),
                callback = function() self:checkNow() end,
            },
            {
                text = _("Add or remove band plugins"),
                callback = function() self:showManage() end,
            },
            {
                text = _("Restore band taps, gestures, sleep and view settings…"),
                callback = function() self:restoreBandSettings() end,
                separator = true,
            },
            {
                text = _("Beta test versions"),
                checked_func = function() return self:channel() == "beta" end,
                keep_menu_open = true,
                callback = function(touchmenu_instance) self:toggleBeta(touchmenu_instance) end,
                separator = true,
            },
            {
                text = _("Installed band plugins"),
                keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{ text = self:installedText() })
                end,
            },
            {
                text = _("About"),
                keep_menu_open = true,
                callback = function()
                    UIManager:show(InfoMessage:new{
                        text = T(_("Band Updater %1\n\nKeeps the band plugins up to date. It checks every time you sync your music.\n\nAdd or remove band plugins: choose which of the band's plugins are on this Kobo.\n\nRestore band taps, gestures, sleep and view settings: puts back the settings for playing music that the band's setup page offers, if they were turned down or changed.\n\nBeta test versions: %2\n\n%3"),
                            self.version or "?", self:channel() == "beta" and _("on") or _("off"),
                            "Band Music Manager · created by John Berry"),
                    })
                end,
            },
        },
    }
end

return Updater
