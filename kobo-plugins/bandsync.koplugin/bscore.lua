--[[--
Band Sync Tool: what a sync should do, worked out from the website's answer and what's on
the Kobo. Plain Lua, no KOReader parts, so it can be tested on a PC.

On the Kobo (root = "Band Music" by default):
  <root>/.library/<ensemble id>/<part folder>/<file>.pdf   each piece downloaded once (hidden)
  <root>/.library/library.lua                              the index (below)
  <root>/<Ensemble name>/<Setlist>/<Setlist> - <folder> - <Part>.pdf   the built setlists

The index:
  { v = 1, ensembles = { [id] = {
        name = "Brass Quintet",
        files = { ["01/Slaidburn.pdf"] = { size =, hash = } },
        built = { ["<setlist>\n<folder>"] = { path =, sig =, inputs = { "01/Slaidburn.pdf", ... } } },
  } } }

Rules (decided with John):
  - Only pieces used in setlists are downloaded, unless "Cache parts locally" is on (then every
    piece of the chosen parts). Once downloaded, a piece is kept.
  - A piece is downloaded again when the website lists a different hash for it, and only the
    setlists using it are rebuilt.
  - When an ensemble can't be reached (offline), nothing of it is deleted or rebuilt.
  - Removed from the website, or the player no longer allowed (or no longer choosing) a part:
    those files and built setlists are deleted.
]]

local M = {}

M.LIBRARY = ".library"

function M.trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- A file-name-safe version of a name.
function M.safe_name(s)
    s = M.trim(tostring(s or ""):gsub('[\\/:*?"<>|%z\1-\31]', "_"))
    s = s:gsub("^%.+", ""):gsub("%.+$", "")
    if s == "" then s = "_" end
    return s
end

function M.part_file(title, folder, part)
    return M.safe_name(title .. " - " .. folder .. " - " .. part) .. ".pdf"
end

--- Where a built setlist part goes: <music folder>/<Ensemble>/<Setlist>/<file> ("a folder for each
-- setlist", the default), or <music folder>/<Ensemble>/<file> when flat (all of an ensemble's
-- setlists side by side; the file names start with the setlist's title, so they still sort together).
function M.setlist_dir(root, ens_name, title, flat)
    local dir = root .. "/" .. M.safe_name(ens_name)
    if flat then return dir end
    return dir .. "/" .. M.safe_name(title)
end

function M.library_path(root, ens_id, folder, file)
    return table.concat({ root, M.LIBRARY, M.safe_name(ens_id), M.safe_name(folder), file }, "/")
end

function M.index_path(root)
    return root .. "/" .. M.LIBRARY .. "/library.lua"
end

---------------------------------------------------------------------------
-- Saving tables as Lua (the index); no KOReader needed.
---------------------------------------------------------------------------

local function ser(v, indent, out)
    local t = type(v)
    if t == "table" then
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b)
            if type(a) == type(b) then return a < b end
            return type(a) == "number"
        end)
        out[#out + 1] = "{\n"
        for _, k in ipairs(keys) do
            out[#out + 1] = indent .. "  ["
            out[#out + 1] = type(k) == "number" and tostring(k) or string.format("%q", k)
            out[#out + 1] = "] = "
            ser(v[k], indent .. "  ", out)
            out[#out + 1] = ",\n"
        end
        out[#out + 1] = indent .. "}"
    elseif t == "string" then
        out[#out + 1] = string.format("%q", v)
    elseif t == "number" or t == "boolean" then
        out[#out + 1] = tostring(v)
    else
        out[#out + 1] = "nil"
    end
end

function M.serialize(t)
    local out = { "return " }
    ser(t, "", out)
    out[#out + 1] = "\n"
    return table.concat(out)
end

function M.load_index(path)
    local f = io.open(path, "rb")
    if not f then return { v = 1, ensembles = {} } end
    local text = f:read("*a")
    f:close()
    local chunk = loadstring and loadstring(text) or load(text)
    if chunk then
        if setfenv then setfenv(chunk, {}) end
        local ok, t = pcall(chunk)
        if ok and type(t) == "table" and type(t.ensembles) == "table" then return t end
    end
    return { v = 1, ensembles = {} }
end

function M.save_index(path, index)
    local tmp = path .. ".tmp"
    local f, err = io.open(tmp, "wb")
    if not f then return nil, err end
    f:write(M.serialize(index))
    f:close()
    os.remove(path)
    return os.rename(tmp, path)
end

---------------------------------------------------------------------------
-- Planning a sync
---------------------------------------------------------------------------

local function set_of(list)
    local s = {}
    for _, v in ipairs(list or {}) do s[v] = true end
    return s
end

--- The parts this Kobo syncs for an ensemble: what the player chose, among what they may have.
-- Returns a set of folders, or nil when they still have to choose (more than one allowed part).
--- The parts this Kobo keeps of an ensemble, for the player now (1.1.0: always asked, never pushed).
-- choices = this name's answers on this Kobo: {[ens id] = {[folder] = true (kept) | false (offered,
-- not kept), __all = true (every allowed part was answered, e.g. on the Set up a Kobo page)}}.
-- -> kept {folder = true}, new {folder, ...} (allowed parts not answered yet: ask before syncing).
function M.chosen_parts(ens, choices)
    local mine = choices and choices[ens.id]
    local kept, new = {}, {}
    for _, p in ipairs(ens.parts or {}) do
        local v = nil   -- (not `x and mine[f] or nil`: that turns a false answer into nil)
        if type(mine) == "table" then v = mine[p.folder] end
        if v == true then kept[p.folder] = true
        elseif v == nil and not (type(mine) == "table" and mine.__all) then new[#new + 1] = p.folder end
    end
    return kept, new
end

local function part_names(ens)
    local names = {}
    for _, p in ipairs(ens.parts or {}) do names[p.folder] = p.name end
    return names
end

local function listing(ens, folder)
    local files = {}
    for _, f in ipairs((ens.library or {})[folder] or {}) do files[f.file] = f end
    return files
end

--- The folders a chosen part needs: its own and those it includes ("Also include in builds").
local function needed_folders(ens, chosen)
    local out = {}
    for _, p in ipairs(ens.parts or {}) do
        if chosen[p.folder] then
            out[p.folder] = true
            for _, f in ipairs(p.include or {}) do out[f] = true end
        end
    end
    return out
end
M.needed_folders = needed_folders

--- A website setlist's title-page logo {name, size, hash}, or nil (only with a title page).
function M.logo_of(setlist)
    local l = setlist.include_title and setlist.logo
    if type(l) == "table" and type(l.name) == "string" and l.name ~= "" and type(l.hash) == "string" and l.hash ~= "" then
        return { name = l.name, size = tonumber(l.size), hash = l.hash }
    end
    return nil
end

--- Where a logo is kept on the Kobo (by its hash, so a changed logo is a new file).
function M.logo_path(root, logo)
    return root .. "/.library/_logos/" .. logo.hash:gsub("[^%w]", ""):sub(1, 40) .. ".png"
end

--- What one setlist part is built from, and its signature (it's rebuilt when this changes).
-- A piece may come from an included folder (x.folder), e.g. All Percussion using Snare's music.
M.BUILD_FORMAT = 5

local function build_inputs(ens, setlist, folder, part)
    -- BUILD_FORMAT first: raising it rebuilds every setlist once (0.3.0: piece lists name
    -- each piece's own music folder; 0.7.0: a piece's several files share one index row;
    -- 1.5.1: one-page index with nothing to tap; 1.6.25: a piece played twice in a row gets two rows).
    local items, inputs, sig = {}, {}, { "format:" .. M.BUILD_FORMAT,
        setlist.updated or "", tostring(setlist.include_title), tostring(setlist.include_index), part }
    if setlist.include_title and type(setlist.playlist) == "string" and setlist.playlist ~= "" then
        sig[#sig + 1] = "playlist:" .. setlist.playlist           -- the title page's QR code
    end
    local logo = M.logo_of(setlist)
    if logo then sig[#sig + 1] = "logo:" .. logo.hash end         -- the title page's logo
    local spec = setlist.parts[folder]
    for _, x in ipairs(spec.files or {}) do
        if type(x.divider) == "string" then
            -- A section divider: a page with its name, no music.
            items[#items + 1] = { title = x.divider, divider = true }
            sig[#sig + 1] = "divider:" .. x.divider
            goto continue
        end
        local src = (type(x.folder) == "string" and x.folder ~= "") and x.folder or folder
        local listed = x.file and listing(ens, src)[x.file]
        if listed then
            local rel = src .. "/" .. x.file
            items[#items + 1] = { title = x.piece, file = x.file, folder = src, rel = rel,
                                  size = listed.size, hash = listed.hash }
            inputs[#inputs + 1] = rel
            sig[#sig + 1] = rel .. "=" .. tostring(listed.hash)
        else
            items[#items + 1] = { title = x.piece }
            sig[#sig + 1] = "missing:" .. tostring(x.piece)
        end
        local len = setlist.lengths and setlist.lengths[x.piece]
        if len then sig[#sig + 1] = "len:" .. len end
        ::continue::
    end
    return items, inputs, table.concat(sig, "\n")
end

--[[--
Work out a sync.
resp = the website's sync answer; index = load_index(); opts = {
    root =, choices = this name's { [ens id] = { [folder] = true | false, __all? } } (chosen_parts), cache_parts = bool,
    flat = bool (1.6.0: setlists' parts side by side in the ensemble's folder, no folder per setlist),
    exists = function(path) -> bool,
}
Returns a plan:
  need_choice = { {id, name, parts, new = {folder, ...}} }   parts offered for the first time: ask first
  downloads   = { {ens=, folder=, file=, size=, hash=, dest=, rel=} }
  builds      = { {ens=, ens_name=, key=, title=, folder=, part=, path=, items=, inputs=, sig=,
                   include_title=, include_index=, lengths=} }
  remove_files = { {ens=, rel=, path=} }          library files to delete
  remove_built = { {ens=, key=, path=} }          built setlists to delete
  moves       = { {ens=, key=, from=, to=, dir=} }  built setlists only to move (layout or ensemble name changed)
  remove_ensembles = { {id=, name=} }             gone from the website: delete everything
  offline = { name, ... }                         couldn't be reached: kept as it was
]]
function M.plan(resp, index, opts)
    local root = opts.root
    local exists = opts.exists or function() return false end
    local p = { need_choice = {}, downloads = {}, builds = {}, remove_files = {}, remove_built = {},
                remove_ensembles = {}, offline = {}, keep = {}, moves = {} }
    local seen = {}
    -- opts.only = {ens = id, title = setlist title}: plan just that one setlist (a setlist this Kobo
    -- has just saved to the website): nothing is removed and no other setlist or file is looked at.
    local only = opts.only
    for _, ens in ipairs(resp.ensembles or {}) do
        seen[ens.id] = true
        local local_ens = index.ensembles[ens.id] or { files = {}, built = {} }
        if only and ens.id ~= only.ens then
            -- not the one asked for: left alone
        elseif not ens.online then
            table.insert(p.offline, ens.name)
        else
            local chosen, new = M.chosen_parts(ens, opts.choices)
            if #new > 0 then
                table.insert(p.need_choice, { id = ens.id, name = ens.name, parts = ens.parts or {}, new = new })
            else
                local names = part_names(ens)
                local want = {}         -- rel -> listing entry (files to have)
                local wanted_built = {} -- key -> true
                for _, sl in ipairs(ens.setlists or {}) do
                    for folder in pairs((not only or sl.title == only.title) and chosen or {}) do
                        if sl.parts and sl.parts[folder] then
                            local items, inputs, sig = build_inputs(ens, sl, folder, names[folder] or folder)
                            for _, it in ipairs(items) do
                                if it.rel then want[it.rel] = { folder = it.folder, file = it.file, size = it.size, hash = it.hash } end
                            end
                            local key = sl.title .. "\n" .. folder
                            wanted_built[key] = true
                            local dir = M.setlist_dir(root, ens.name, sl.title, opts.flat)
                            local path = dir .. "/" .. M.part_file(sl.title, folder, names[folder] or folder)
                            local old = local_ens.built[key]
                            if old and old.path ~= path and old.sig == sig and exists(old.path) and not exists(path) then
                                -- only its place changed (flat <-> a folder per setlist, a renamed ensemble):
                                -- moved, not built again
                                table.insert(p.moves, { ens = ens.id, key = key, from = old.path, to = path, dir = dir })
                                goto next_part
                            end
                            if old and old.path ~= path then
                                table.insert(p.remove_built, { ens = ens.id, key = key, path = old.path, replaced = true })
                            end
                            if not (old and old.sig == sig and old.path == path and exists(path)) then
                                table.insert(p.builds, {
                                    ens = ens.id, ens_name = ens.name, key = key, title = sl.title, folder = folder,
                                    part = names[folder] or folder, path = path, dir = dir, items = items,
                                    inputs = inputs, sig = sig, include_title = sl.include_title,
                                    include_index = sl.include_index, lengths = sl.lengths or {},
                                    playlist = type(sl.playlist) == "string" and sl.playlist or nil,
                                    logo = M.logo_of(sl) })
                            end
                        end
                        ::next_part::
                    end
                end
                local keep = needed_folders(ens, chosen)
                if opts.cache_parts and not only then
                    for folder in pairs(keep) do
                        for _, f in ipairs((ens.library or {})[folder] or {}) do
                            want[folder .. "/" .. f.file] = { folder = folder, file = f.file, size = f.size, hash = f.hash }
                        end
                    end
                end
                -- Downloads: wanted and not already here with the same content.
                local rels = {}
                for rel in pairs(want) do rels[#rels + 1] = rel end
                table.sort(rels)
                for _, rel in ipairs(rels) do
                    local w = want[rel]
                    local have = local_ens.files[rel]
                    local dest = M.library_path(root, ens.id, w.folder, w.file)
                    if not (have and have.hash == w.hash and exists(dest)) then
                        table.insert(p.downloads, { ens = ens.id, folder = w.folder, file = w.file, size = w.size,
                                                    hash = w.hash, dest = dest, rel = rel })
                    end
                end
                -- Library files to remove: only music gone from the website (a part folder it listed
                -- no longer has the file). Music of parts this name doesn't keep, or isn't allowed (a
                -- name swapped on this Kobo), stays in the hidden library unused (1.1.0): swapping
                -- back needs no downloads, and Empty cache clears it out.
                for rel in pairs(only and {} or local_ens.files) do
                    local folder, file = rel:match("^([^/]+)/(.+)$")
                    local list = (ens.library or {})[folder or ""]
                    local listed = type(list) ~= "table"         -- not listed for this name: kept
                    for _, f in ipairs(type(list) == "table" and list or {}) do
                        if f.file == file then listed = true break end
                    end
                    if not listed then
                        table.insert(p.remove_files, { ens = ens.id, rel = rel,
                            path = M.library_path(root, ens.id, folder or "", file or rel) })
                    end
                end
                -- Built setlists no longer wanted (setlist deleted, part dropped).
                for key, b in pairs(only and {} or local_ens.built) do
                    if not wanted_built[key] then
                        table.insert(p.remove_built, { ens = ens.id, key = key, path = b.path })
                    end
                end
            end
        end
    end
    for id, e in pairs(only and {} or index.ensembles) do
        if not seen[id] then table.insert(p.remove_ensembles, { id = id, name = e.name }) end
    end
    return p
end

--- Library files that no built setlist uses (for "Empty cache").
function M.unused_files(index, root)
    local out = {}
    for id, e in pairs(index.ensembles) do
        local used = {}
        for _, b in pairs(e.built or {}) do
            for _, rel in ipairs(b.inputs or {}) do used[rel] = true end
        end
        for rel in pairs(e.files or {}) do
            if not used[rel] then
                local folder, file = rel:match("^([^/]+)/(.+)$")
                table.insert(out, { ens = id, rel = rel, path = M.library_path(root, id, folder or "", file or rel) })
            end
        end
    end
    return out
end

function M.plural(n, one, many)
    return n .. " " .. (n == 1 and one or (many or one .. "s"))
end

--- How to split n downloads into requests for links: up to LINK_ONE (70) in one request, else
-- LINK_EACH (50) at a time until no more than LINK_ONE are left, which go in the last one.
-- -> { {first, last}, ... }   (120 -> 1-50, 51-120; 53 -> 1-53; 200 -> 1-50, 51-100, 101-150, 151-200)
M.LINK_ONE, M.LINK_EACH = 70, 50
function M.link_chunks(n)
    local out, first = {}, 1
    while n - first + 1 > M.LINK_ONE do
        table.insert(out, { first, first + M.LINK_EACH - 1 })
        first = first + M.LINK_EACH
    end
    if first <= n then table.insert(out, { first, n }) end
    return out
end

return M
