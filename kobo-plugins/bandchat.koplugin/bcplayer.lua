--[[--
Band Tools & Games: who's playing / writing. The name is Band Sync Tool's "Who are you?"
(its `player` setting), so the music, marks, chat and games all agree on one name.
]]

local InfoMessage = require("ui/widget/infomessage")
local UIManager = require("ui/uimanager")
local Net = require("bcnet")
local _ = require("gettext")

local M = {}

--- The name chosen on this Kobo, or nil.
function M.me()
    local s = Net.sync_settings()
    local name = s and s:readSetting("player")
    if type(name) == "string" and name ~= "" then return name end
end

local function band_sync()
    local ok_r, ReaderUI = pcall(require, "apps/reader/readerui")
    local ok_f, FileManager = pcall(require, "apps/filemanager/filemanager")
    local ui = (ok_r and ReaderUI.instance) or (ok_f and FileManager.instance)
    return ui and ui.bandsync
end

--- Band Sync Tool's "Who are you?" list; done(name) once a name is chosen.
function M.choose(done)
    local bs = band_sync()
    if not bs or type(bs.choosePlayer) ~= "function" then
        UIManager:show(InfoMessage:new{ text = _("Choose your name in Tools → Band Sync Tool → Who are you.") })
        return
    end
    bs:choosePlayer(function()
        local name = M.me()
        if name and done then done(name) end
    end)
end

return M
