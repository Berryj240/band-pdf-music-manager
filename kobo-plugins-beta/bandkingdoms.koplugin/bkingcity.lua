--[[--
Band Kingdoms: the city screen (what to build) and the research choice, as button dialogs.
]]

local ButtonDialog = require("ui/widget/buttondialog")
local Core = require("bkingcore")
local Rules = require("bkingrules")
local UIManager = require("ui/uimanager")
local T = require("ffi/util").template
local _ = require("gettext")

local M = {}

--- "1 turn" / "3 turns"
function M.turns(n)
    return n == 1 and _("1 turn") or T(_("%1 turns"), n)
end

--- What the city is doing, in a few lines.
function M.cityText(s, c)
    local y = Core.cityYields(s, c)
    local lines = {}
    table.insert(lines, T(_("%1 · size %2 of %3"), c.name, c.size, Core.sizeCap(c)))
    local surplus = y.food - y.eat
    local grow = Rules.growFood(c.size)
    local food_line = T(_("Food: %1 a turn, eats %2 → %3 (store %4 of %5)"), y.food, y.eat,
        (surplus >= 0 and "+" or "") .. surplus, c.food, grow)
    table.insert(lines, food_line)
    if surplus > 0 and c.size < Core.sizeCap(c) then
        local n = math.max(1, math.ceil((grow - c.food) / surplus))
        table.insert(lines, n == 1 and _("Grows next turn") or T(_("Grows in %1 turns"), n))
    end
    table.insert(lines, T(_("Production: %1 a turn · Science: %2 a turn"), y.prod, y.sci))
    if c.build then
        local name = Core.buildInfo(c.build)
        local turns = Core.turnsToBuild(s, c, c.build, y)
        table.insert(lines, T(_("Building: %1 (%2 of %3, %4)"), name, c.prod, Core.buildCost(s, c, c.build),
            turns and M.turns(turns) or _("never at this rate")))
    else
        table.insert(lines, T(_("Building: nothing (%1 production stored)"), c.prod))
    end
    if c.queue and #c.queue > 0 then
        local names = {}
        for _k, item in ipairs(c.queue) do table.insert(names, (Core.buildInfo(item))) end
        table.insert(lines, T(_("Then: %1"), table.concat(names, ", ")))
    end
    local had = {}
    for _k, id in ipairs(Rules.BUILDING_ORDER) do
        if c.has[id] then table.insert(had, Rules.BUILDINGS[id].name) end
    end
    if #had > 0 then table.insert(lines, T(_("Has: %1"), table.concat(had, ", "))) end
    return table.concat(lines, "\n")
end

--- The city screen: its details and one button for each thing it could build.
--- done(): called after it closes.
function M.showCity(s, c, done)
    local dialog
    local rows = {}
    local y = Core.cityYields(s, c)
    local pair = {}
    for _k, item in ipairs(Core.buildOptions(s, c)) do
        local name, _cost, kind, id = Core.buildInfo(item)
        local turns = Core.turnsToBuild(s, c, item, y)
        local label = T("%1 · %2", name, turns and M.turns(turns) or "—")
        if item == c.build then label = "✓ " .. label end
        local hint = kind == "building" and Rules.BUILDINGS[id].says or nil
        table.insert(pair, {
            text = label,
            callback = function()
                Core.setBuild(s, c, item)
                UIManager:close(dialog)
                if done then done(true) end
            end,
            hold_callback = hint and function()
                UIManager:show(require("ui/widget/infomessage"):new{ text = name .. ": " .. hint })
            end or nil,
        })
        if #pair == 2 then
            table.insert(rows, pair)
            pair = {}
        end
    end
    if #pair > 0 then table.insert(rows, pair) end
    local qrow = { {
        text = _("Add to queue…"),
        callback = function()
            UIManager:close(dialog)
            M.chooseQueue(s, c, done)
        end,
    } }
    if c.queue and #c.queue > 0 then
        table.insert(qrow, { text = _("Clear queue"), callback = function()
            Core.clearQueue(s, c)
            UIManager:close(dialog)
            M.showCity(s, c, done)
        end })
    end
    table.insert(rows, qrow)
    table.insert(rows, { {
        text = _("Close"),
        callback = function()
            UIManager:close(dialog)
            if done then done(false) end
        end,
    } })
    dialog = ButtonDialog:new{
        title = M.cityText(s, c) .. "\n\n" .. _("Choose what to build (hold a building to see what it does):"),
        title_align = "left",
        buttons = rows,
        width_factor = 0.9,
    }
    UIManager:show(dialog)
end

--- Pick something to build after the current thing; tap as many as you like, Done goes back.
function M.chooseQueue(s, c, done)
    local dialog
    local rows, pair = {}, {}
    for _k, item in ipairs(Core.buildOptions(s, c)) do
        local name = Core.buildInfo(item)
        table.insert(pair, { text = name, callback = function()
            local ok, why = Core.queueBuild(s, c, item)
            UIManager:close(dialog)
            if not ok and why then UIManager:show(require("ui/widget/infomessage"):new{ text = why, timeout = 3 }) end
            M.chooseQueue(s, c, done)
        end })
        if #pair == 2 then table.insert(rows, pair) pair = {} end
    end
    if #pair > 0 then table.insert(rows, pair) end
    table.insert(rows, { { text = _("Done"), callback = function()
        UIManager:close(dialog)
        M.showCity(s, c, done)
    end } })
    local names = {}
    for _k, item in ipairs(c.queue or {}) do table.insert(names, (Core.buildInfo(item))) end
    dialog = ButtonDialog:new{
        title = T(_("%1: build after the current one.\nQueue: %2"), c.name,
            #names > 0 and table.concat(names, ", ") or _("empty")),
        title_align = "left", buttons = rows, width_factor = 0.9,
    }
    UIManager:show(dialog)
end

--- Choose the next tech. done(chosen): called after it closes.
function M.chooseResearch(s, owner, done)
    local p = s.players[owner]
    local options = Core.techOptions(s, owner)
    if #options == 0 then
        if done then done(false) end
        return
    end
    local per_turn = Core.science(s, owner)
    local cost = Core.techCost(p)
    local dialog
    local rows = {}
    for _k, id in ipairs(options) do
        local t = Rules.TECHS[id]
        local turns = per_turn > 0 and math.max(1, math.ceil((cost - p.science) / per_turn)) or nil
        local label = T("%1 · %2", t.name, t.gives)
        if turns then label = label .. " · " .. M.turns(turns) end
        if p.research == id then label = "✓ " .. label end
        table.insert(rows, { {
            text = label,
            align = "left",
            callback = function()
                Core.setResearch(s, owner, id)
                UIManager:close(dialog)
                if done then done(true) end
            end,
        } })
    end
    table.insert(rows, { {
        text = _("Later"),
        callback = function()
            UIManager:close(dialog)
            if done then done(false) end
        end,
    } })
    dialog = ButtonDialog:new{
        title = T(_("What should your scholars study next?\n%1 science a turn; the next discovery needs %2 (%3 saved)."),
            per_turn, cost, p.science),
        title_align = "left",
        buttons = rows,
        width_factor = 0.9,
    }
    UIManager:show(dialog)
end

return M
