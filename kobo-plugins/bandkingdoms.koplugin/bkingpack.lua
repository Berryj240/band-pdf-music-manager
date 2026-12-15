--[[--
Band Kingdoms: the world as it travels to the band website for an online game, pure Lua (0.12.0; moved out of
bkingonline.lua so the Web Reader can run it unchanged, with bkingcore/bkingrules/bkingmap/bkingai/bkingturn).

pack(s)   → a copy with no functions and each side's seen tiles as a string of 0 and 1 (much smaller than a table)
unpack(c) → the world again, after a trip through JSON: number keys that came back as text are put back, the seen
            strings become tables, and Core.upgrade fills in anything an older version didn't have. nil if it isn't
            a world at all.
]]

local Core = require("bkingcore")
local Rules = require("bkingrules")

local M = {}

local TILES = Rules.MAP_W * Rules.MAP_H

--- A copy with no functions (JSON nulls come back as functions in KOReader).
function M.copy(v)
    if type(v) == "table" then
        local c = {}
        for k, x in pairs(v) do
            if type(x) ~= "function" then c[k] = M.copy(x) end
        end
        return c
    end
    return v
end

function M.pack(s)
    local c = M.copy(s)
    for _k, p in ipairs(c.players) do
        local t = {}
        for i = 1, TILES do t[i] = (p.seen and p.seen[i]) and "1" or "0" end
        p.seen = table.concat(t)
    end
    return c
end

--- JSON turns number keys into text: put them back (a table with keys like "12" came from numbers).
local function numkeys(v)
    if type(v) ~= "table" then return end
    local rename = {}
    for k, x in pairs(v) do
        if type(k) == "string" and k:match("^%d+$") then rename[#rename + 1] = k end
        numkeys(x)
    end
    for _i, k in ipairs(rename) do
        v[tonumber(k)] = v[k]
        v[k] = nil
    end
end
M.numkeys = numkeys

function M.unpack(c)
    if type(c) ~= "table" or type(c.players) ~= "table" or type(c.units) ~= "table" then return nil end
    local s = M.copy(c)
    numkeys(s)
    for _k, p in ipairs(s.players) do
        local seen = {}
        if type(p.seen) == "string" then
            for i = 1, #p.seen do
                if p.seen:sub(i, i) == "1" then seen[i] = true end
            end
        end
        p.seen = seen
    end
    return Core.upgrade(s)
end

return M
