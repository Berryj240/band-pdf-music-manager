--[[--
Band Raw PDF Merger: choosing a folder on the reader with KOReader's folder browser, where a
long-press on a folder offers "Choose this folder" and "New folder in here…"
(KOReader's own New folder is hidden behind a long-press on the home icon, and not
in every version). Each JB plugin has its own copy under its own module name.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local PathChooser = require("ui/widget/pathchooser")
local UIManager = require("ui/uimanager")
local ffiutil = require("ffi/util")
local lfs = require("libs/libkoreader-lfs")
local util = require("util")
local T = ffiutil.template
local _ = require("gettext")

local M = {}

local function is_dir(p) return p and lfs.attributes(p, "mode") == "directory" end

--- A usable name for a new folder (trimmed), or nil + why not.
function M.check_name(name)
    name = tostring(name or ""):gsub("^%s+", ""):gsub("%s+$", "")
    if name == "" then return nil, _("Type a name for the new folder.") end
    if name == "." or name == ".." or name:find('[/\\:%*%?"<>|]') or name:sub(-1) == "." then
        return nil, _('A folder name can\'t contain / \\ : * ? " < > | or end with a dot.')
    end
    return name
end

--- The nearest folder that exists, going up from path.
function M.existing(path)
    path = path and tostring(path):gsub("/+$", "") or nil
    while path and path ~= "" and not is_dir(path) do
        path = path:match("^(.*)/[^/]*$")
    end
    if path == "" then path = "/" end
    return path
end

local Chooser = PathChooser:extend{
    select_file = false,
    show_files = false,
}

function Chooser:onMenuHold(item)
    local path = item.path or ""
    if path:sub(-2) == "/." then path = path:sub(1, -3) end
    path = ffiutil.realpath(path) or path
    if not is_dir(path) then return true end
    local dialog
    dialog = ButtonDialog:new{
        title = path,
        buttons = {
            {{ text = _("Choose this folder"), callback = function()
                UIManager:close(dialog)
                self:finish(path)
            end }},
            {{ text = _("New folder in here…"), callback = function()
                UIManager:close(dialog)
                self:newFolder(path)
            end }},
            {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }},
        },
    }
    UIManager:show(dialog)
    return true
end

function Chooser:finish(path)
    UIManager:close(self)
    if self.on_chosen then self.on_chosen(path) end
end

function Chooser:newFolder(parent)
    local input
    input = InputDialog:new{
        title = _("New folder"),
        description = T(_("Inside %1"), parent),
        input = "",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(input) end },
            { text = _("Create and choose"), is_enter_default = true, callback = function()
                local name, why = M.check_name(input:getInputText())
                if not name then
                    UIManager:show(InfoMessage:new{ text = why, timeout = 3 })
                    return
                end
                local path = (parent == "/" and "" or parent) .. "/" .. name
                if not is_dir(path) and not util.makePath(path) then
                    UIManager:show(InfoMessage:new{ text = T(_("Couldn't make the folder:\n%1"), path) })
                    return
                end
                UIManager:close(input)
                self:finish(path)
            end },
        }},
    }
    UIManager:show(input)
    input:onShowKeyboard()
end

--- Browse from start (or the nearest folder above it that exists); on_chosen(path).
function M.choose(start, on_chosen, title)
    local path = M.existing(start)
    if not path or path == "/" then
        local ok, fmu = pcall(require, "apps/filemanager/filemanagerutil")
        local home = ok and fmu.getHomeFolder and fmu.getHomeFolder() or nil
        if is_dir(home) then path = home end
    end
    UIManager:show(Chooser:new{
        title = title or _("Long-press a folder to choose it or make a new folder in it"),
        path = path or "/",
        on_chosen = on_chosen,
    })
end

return M
