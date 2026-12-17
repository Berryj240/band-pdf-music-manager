--[[--
Band Updater (from JBs Updater 1.4.0): pure logic (no KOReader modules), so it can be tested with plain Lua.
Version comparing, reading _meta.lua text, deciding what to update, path safety,
the "Add or remove band plugins" list and what a plugin needs.
]]

local M = {}

-- Never removed (by a remove list or by a player), whatever happens: removing these would stop updates.
M.PROTECTED = { ["bandupdater.koplugin"] = true, ["bandsync.koplugin"] = true }
M.SELF = "bandupdater.koplugin"

--- Wanted on every Kobo (1.3.0): `band_essential = true` in the plugin's _meta.lua, passed on by
--- the website as `essential` in the manifest. Added when missing; players can't remove it.
function M.is_essential(entry)
    return type(entry) == "table" and entry.essential == true
end

--- Can't be removed by a player: the two core plugins, and essential ones.
function M.can_remove(folder, entry)
    return not M.PROTECTED[folder] and not M.is_essential(entry)
end

--- "1.10.2" → {1, 10, 2}; nil if it isn't numbers and dots.
function M.parse_version(v)
    if type(v) ~= "string" or not v:match("^%d+[%.%d]*$") then return nil end
    local out = {}
    for n in v:gmatch("%d+") do table.insert(out, tonumber(n)) end
    return out
end

--- -1 if a < b, 0 if equal, 1 if a > b. Unreadable versions count as oldest.
function M.compare(a, b)
    local pa, pb = M.parse_version(a), M.parse_version(b)
    if not pa and not pb then return 0 end
    if not pa then return -1 end
    if not pb then return 1 end
    for i = 1, math.max(#pa, #pb) do
        local x, y = pa[i] or 0, pb[i] or 0
        if x ~= y then return x < y and -1 or 1 end
    end
    return 0
end

--- version and fullname from the text of a _meta.lua (without running it).
function M.read_meta(text)
    if type(text) ~= "string" then return {} end
    return {
        version = text:match("version%s*=%s*[\"']([^\"']+)[\"']"),
        fullname = text:match("fullname%s*=%s*_%(%s*[\"']([^\"']+)[\"']%s*%)")
            or text:match("fullname%s*=%s*[\"']([^\"']+)[\"']"),
    }
end

--- A plugin folder name we accept (no paths, must end .koplugin).
function M.safe_folder(name)
    return type(name) == "string" and name:match("^[%w_%-]+%.koplugin$") ~= nil
end

--- A relative file path inside a plugin we accept: no "..", no leading /, plain names.
function M.safe_rel(path)
    if type(path) ~= "string" or path == "" or #path > 200 then return false end
    if path:sub(1, 1) == "/" or path:find("\\", 1, true) then return false end
    for part in (path .. "/"):gmatch("([^/]*)/") do
        if part == "" or part == "." or part == ".." or not part:match("^[%w%._%- ]+$") then
            return false
        end
    end
    return true
end

--- Check a manifest's shape. Returns true or nil + reason.
function M.check_manifest(m)
    if type(m) ~= "table" or m.format ~= 1 or type(m.plugins) ~= "table" then
        return nil, "the update list from the website wasn't understood"
    end
    for _, p in ipairs(m.plugins) do
        if not M.safe_folder(p.folder) or not M.parse_version(p.version) or type(p.files) ~= "table" then
            return nil, "the update list has a bad entry"
        end
        local has_main = false
        for _, f in ipairs(p.files) do
            if not M.safe_rel(f.path) or type(f.size) ~= "number" or type(f.sha1) ~= "string"
                or not f.sha1:match("^%x+$") or #f.sha1 ~= 40 then
                return nil, "the update list has a bad file entry (" .. tostring(p.folder) .. ")"
            end
            if f.path == "main.lua" then has_main = true end
        end
        if not has_main then return nil, "the update list has a plugin without main.lua" end
        if p.requires ~= nil then
            if type(p.requires) ~= "table" then return nil, "the update list has a bad entry" end
            for _, r in ipairs(p.requires) do
                if type(r) ~= "table" or not M.safe_folder(r.folder) or not M.parse_version(r.version) then
                    return nil, "the update list has a bad entry (" .. tostring(p.folder) .. ")"
                end
            end
        end
    end
    return true
end

--- The manifest's entry for a folder, or nil.
function M.entry(manifest, folder)
    for _, p in ipairs((manifest or {}).plugins or {}) do
        if p.folder == folder then return p end
    end
end

--[[--
What to do. installed: { [folder] = {version = "x.y.z"} } for plugins on this Kobo.
bad: { [folder] = version } versions that failed to load here before (skipped).
Only plugins already on the Kobo are updated (nobody gets a plugin they didn't ask for).
Normally only to a newer version (a beta copied on by USB is never replaced by an older
release). With opts.back_to_released (just switched off beta test versions), any version
different from the website's is replaced, older or not.
Essential plugins (1.3.0) this Kobo hasn't got are added too (fresh = true), unless they're
on the remove list, that version didn't start here before, or something they need is
missing (then they wait; they're added once it's there).
Returns { updates = {{folder, from, to, entry, older, fresh}}, removals = {folder...},
unreleased = {folder...}, waiting = {{folder, unmet}} } with this updater itself last, so a
problem elsewhere can't stop it being fixed. unreleased (only with back_to_released) = band
plugins on this Kobo that have no released version, so they stay as they are.
]]
function M.plan(manifest, installed, bad, opts)
    bad = bad or {}
    opts = opts or {}
    local updates, removals, unreleased = {}, {}, {}
    local self_update
    local listed = {}
    for _, p in ipairs(manifest.plugins or {}) do
        listed[p.folder] = true
        local have = installed[p.folder]
        local cmp = have and M.compare(p.version, have.version)
        local wanted = cmp and (cmp > 0 or (opts.back_to_released and cmp ~= 0))
        if wanted and bad[p.folder] ~= p.version then
            local u = { folder = p.folder, from = have.version, to = p.version, entry = p, older = cmp < 0 }
            if p.folder == M.SELF then self_update = u else table.insert(updates, u) end
        end
    end
    table.sort(updates, function(a, b) return a.folder < b.folder end)
    local removing, on_remove_list = {}, {}
    for _, folder in ipairs(manifest.remove or {}) do
        on_remove_list[folder] = true
        if M.safe_folder(folder) and not M.PROTECTED[folder] and installed[folder] then
            table.insert(removals, folder)
            removing[folder] = true
        end
    end
    -- Essential plugins this Kobo hasn't got. What they need is checked against what this
    -- Kobo will have after this run (updates and the other additions included).
    local after = {}
    for folder, have in pairs(installed) do
        if not removing[folder] then after[folder] = { version = have.version } end
    end
    for _, u in ipairs(updates) do after[u.folder] = { version = u.to } end
    if self_update then after[self_update.folder] = { version = self_update.to } end
    local candidates = {}
    for _, p in ipairs(manifest.plugins or {}) do
        if M.is_essential(p) and not installed[p.folder] and not on_remove_list[p.folder]
            and bad[p.folder] ~= p.version and p.folder ~= M.SELF then
            table.insert(candidates, p)
        end
    end
    table.sort(candidates, function(a, b) return a.folder < b.folder end)
    local waiting = {}
    local progress = true
    while progress and #candidates > 0 do
        progress = false
        local still = {}
        for _, p in ipairs(candidates) do
            if #M.unmet(p, after, manifest) == 0 then
                table.insert(updates, { folder = p.folder, to = p.version, entry = p, fresh = true })
                after[p.folder] = { version = p.version }
                progress = true
            else
                table.insert(still, p)
            end
        end
        candidates = still
    end
    for _, p in ipairs(candidates) do
        table.insert(waiting, { folder = p.folder, entry = p, unmet = M.unmet(p, after, manifest) })
    end
    if self_update then table.insert(updates, self_update) end
    if opts.back_to_released then
        for folder in pairs(installed) do
            if M.is_jb(folder) and not listed[folder] and not removing[folder] then
                table.insert(unreleased, folder)
            end
        end
        table.sort(unreleased)
    end
    return { updates = updates, removals = removals, unreleased = unreleased, waiting = waiting }
end

--- One of ours (the band's plugins all start "band").
function M.is_jb(folder)
    return type(folder) == "string" and folder:sub(1, 4) == "band" and M.safe_folder(folder)
end

--- Friendly name for messages.
function M.display_name(folder, fullname)
    if fullname and fullname ~= "" then return fullname end
    return (tostring(folder):gsub("%.koplugin$", ""))
end

--[[--
What a plugin needs that this Kobo hasn't got (or has too old a version of).
Returns { {folder, version, name, have} ... } (empty = nothing missing).
]]
function M.unmet(entry, installed, manifest)
    local out = {}
    for _, r in ipairs((entry and entry.requires) or {}) do
        local have = installed[r.folder]
        if not have or M.compare(have.version, r.version) < 0 then
            local e = M.entry(manifest, r.folder)
            table.insert(out, {
                folder = r.folder, version = r.version, have = have and have.version,
                name = M.display_name(r.folder, (e and e.fullname) or (have and have.fullname)),
            })
        end
    end
    return out
end

--- Names of plugins on this Kobo that need `folder` (so it shouldn't be removed).
function M.needed_by(folder, installed, manifest)
    local out = {}
    for _, p in ipairs((manifest or {}).plugins or {}) do
        if installed[p.folder] and p.folder ~= folder then
            for _, r in ipairs(p.requires or {}) do
                if r.folder == folder then
                    table.insert(out, M.display_name(p.folder, p.fullname or installed[p.folder].fullname))
                    break
                end
            end
        end
    end
    table.sort(out)
    return out
end

--[[--
The rows of the "Add or remove band plugins" screen, sorted by name:
{ folder, name, description, version (website), have (on this Kobo), channel (website's),
  state = "core" | "essential" | "installed" | "update" | "available" | "local", entry }
- core: Band Sync Tool and Band Updater (always there, can't be removed)
- essential (1.3.0): on this Kobo and wanted on every Kobo, so it can't be removed (one
  that isn't here yet is "available": it's added at the next check, or by hand now)
- installed / update: on this Kobo (update = the website has a newer one)
- available: on the website, not on this Kobo, not hidden, not on the remove list
- local: a band plugin on this Kobo the website doesn't have (a USB copy)
]]
--- Is this manifest entry a game for Band Tools & Games? (1.4.0) The plugin says so itself
--- (`band_kind = "game"`); one that doesn't say, but needs Band Tools & Games, counts too.
function M.is_game(entry)
    if type(entry) ~= "table" then return false end
    if entry.kind == "game" then return true end
    if entry.kind and entry.kind ~= "" then return false end
    if entry.folder == "bandchat.koplugin" then return false end
    for _, r in ipairs(entry.requires or {}) do
        if type(r) == "table" and r.folder == "bandchat.koplugin" then return true end
    end
    return false
end

function M.catalog(manifest, installed)
    local rows, seen = {}, {}
    local removing = {}
    for _, f in ipairs((manifest or {}).remove or {}) do removing[f] = true end
    for _, p in ipairs((manifest or {}).plugins or {}) do
        local have = installed[p.folder]
        local row = {
            folder = p.folder, version = p.version, channel = p.channel, entry = p,
            name = M.display_name(p.folder, p.fullname or (have and have.fullname)),
            description = p.description, have = have and have.version,
        }
        if M.PROTECTED[p.folder] then
            row.state = "core"
        elseif have and M.is_essential(p) and not removing[p.folder] then
            row.state = "essential"
            row.update_waiting = M.compare(p.version, have.version) > 0
        elseif have then
            row.state = M.compare(p.version, have.version) > 0 and "update" or "installed"
        elseif (not p.hidden or M.is_essential(p)) and not removing[p.folder] then
            row.state = "available"
        end
        if row.state then
            table.insert(rows, row)
            seen[p.folder] = true
        end
    end
    for folder, have in pairs(installed) do
        if M.is_jb(folder) and not seen[folder] then
            table.insert(rows, {
                folder = folder, name = M.display_name(folder, have.fullname), have = have.version,
                state = M.PROTECTED[folder] and "core" or "local",
            })
        end
    end
    table.sort(rows, function(a, b)
        if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
        return a.folder < b.folder
    end)
    return rows
end

return M
