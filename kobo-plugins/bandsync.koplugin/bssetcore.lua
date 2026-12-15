--[[--
The setlist rules shared by Band Online Setlist Builder and Band Offline Setlist Builder (their
screens are bssetlist.lua). Pure Lua: no KOReader needed, so it's tested under LuaJIT.

A setlist is a list of entries, the same as the website's plans: a piece title, or
"@divider:<name>" for a section divider. Piece names follow the website: everything before
" - NN - " in "Piece - NN - Part.pdf", matched ignoring capitals and extra spaces.
]]

local M = {}

M.DIVIDER = "@divider:"

function M.trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

--- How the website compares piece names: small letters, single spaces.
function M.key(s)
    return (M.trim(s):lower():gsub("%s+", " "))
end

function M.today_prefix(now)
    return os.date("%Y%m%d - ", now)
end

function M.is_divider(e)
    return type(e) == "string" and e:sub(1, #M.DIVIDER) == M.DIVIDER
end

function M.divider_name(e)
    return M.is_divider(e) and M.trim(e:sub(#M.DIVIDER + 1)) or ""
end

function M.make_divider(name)
    name = M.trim(name):gsub("%s+", " "):sub(1, 80)
    if name == "" then return nil end
    return M.DIVIDER .. name
end

--- "Piece - NN - Part.pdf" -> piece, "NN", part; nil for any other name (not a piece).
function M.split_music_name(file)
    local stem = M.trim(tostring(file or "")):gsub("%.[Pp][Dd][Ff]$", "")
    local piece, nn, part = stem:match("^(.-)%s+%-%s+(%d%d?%d?)%s+%-%s+(%S.*)$")
    if not piece or M.trim(piece) == "" then return nil end
    piece = M.trim(piece):gsub("%s+", " ")
    if #nn < 2 then nn = "0" .. nn end
    return piece, nn, M.trim(part)
end

--- Every piece in a library listing ({folder: [{file, size, hash}]}), A-Z: [title].
function M.pieces_of(library)
    local seen, out = {}, {}
    local folders = {}
    for f in pairs(library or {}) do folders[#folders + 1] = f end
    table.sort(folders)
    for _, f in ipairs(folders) do
        for _, x in ipairs(library[f] or {}) do
            local piece = M.split_music_name(x.file)
            if piece and not seen[M.key(piece)] then
                seen[M.key(piece)] = true
                out[#out + 1] = piece
            end
        end
    end
    table.sort(out, function(a, b) return a:lower() < b:lower() end)
    return out
end

--- The files a part's setlist uses for a piece, as the website does: every file each source
-- folder holds for it (the part's "Also include" folders first, then its own; by name within a
-- folder), the same file (same hash) once. part = {folder, include = {...}}.
-- -> [{folder, file, size, hash}]
function M.part_files(library, part, title)
    local want, out, seen = M.key(title), {}, {}
    local sources = {}
    for _, f in ipairs(part.include or {}) do sources[#sources + 1] = f end
    sources[#sources + 1] = part.folder
    for _, f in ipairs(sources) do
        local list = {}
        for _, x in ipairs((library or {})[f] or {}) do
            local piece = M.split_music_name(x.file)
            if piece and M.key(piece) == want then list[#list + 1] = x end
        end
        table.sort(list, function(a, b) return a.file:lower() < b.file:lower() end)
        for _, x in ipairs(list) do
            local same = x.hash or (f .. "/" .. x.file)
            if not seen[same] then
                seen[same] = true
                out[#out + 1] = { folder = f, file = x.file, size = x.size, hash = x.hash }
            end
        end
    end
    return out
end

--- What the "Add pieces" list shows: [{title} | {divider}].
-- pieces = [titles]; chosen = filters picked (their items in file order, dividers too, each
-- piece once); none picked = every piece A-Z. query matches anywhere in a title (or divider).
function M.listing(pieces, chosen, query)
    local q = M.key(query or "")
    local function hit(text) return q == "" or M.key(text):find(q, 1, true) ~= nil end
    local out = {}
    if chosen and #chosen > 0 then
        local by_key = {}
        for _, t in ipairs(pieces) do by_key[M.key(t)] = t end
        local seen = {}
        for _, f in ipairs(chosen) do
            for _, it in ipairs(f.items or {}) do
                if type(it.divider) == "string" then
                    if hit(it.divider) and not seen["d:" .. it.divider] then
                        seen["d:" .. it.divider] = true
                        out[#out + 1] = { divider = it.divider }
                    end
                elseif type(it.piece) == "string" then
                    local t = by_key[M.key(it.piece)]
                    if t and hit(t) and not seen[M.key(t)] then
                        seen[M.key(t)] = true
                        out[#out + 1] = { title = t }
                    end
                end
            end
        end
        return out
    end
    for _, t in ipairs(pieces) do
        if hit(t) then out[#out + 1] = { title = t } end
    end
    return out
end

--- First letters (A-Z, then # for anything else) present in a listing, and where each starts.
local function letter_of(t)
    local c = tostring(t or ""):sub(1, 1):upper()
    if c:match("%a") then return c end
    return "#"
end

function M.letters(list)
    local seen, out = {}, {}
    for _, it in ipairs(list) do
        if it.title then
            local l = letter_of(it.title)
            if not seen[l] then seen[l] = true; out[#out + 1] = l end
        end
    end
    return out
end

function M.first_with_letter(list, letter)
    for i, it in ipairs(list) do
        if it.title and letter_of(it.title) == letter then return i end
    end
end

--- Positions (1-based) where a piece is in the setlist.
function M.positions_of(entries, title)
    local k, out = M.key(title), {}
    for i, e in ipairs(entries) do
        if not M.is_divider(e) and M.key(e) == k then out[#out + 1] = i end
    end
    return out
end

function M.count_pieces(entries)
    local n = 0
    for _, e in ipairs(entries) do if not M.is_divider(e) then n = n + 1 end end
    return n
end

--- Move entry i to position j (clamped); returns the new position.
function M.move(entries, i, j)
    local n = #entries
    if n == 0 then return 1 end
    j = math.max(1, math.min(n, math.floor(tonumber(j) or i)))
    local e = table.remove(entries, i)
    table.insert(entries, j, e)
    return j
end

function M.remove(entries, i)
    table.remove(entries, i)
end

--- "3:12" / "1:02:03" -> seconds; nil if not a length.
function M.seconds(len)
    if type(len) ~= "string" then return nil end
    local h, m, s = len:match("^(%d+):(%d%d):(%d%d)$")
    if h then return tonumber(h) * 3600 + tonumber(m) * 60 + tonumber(s) end
    m, s = len:match("^(%d+):(%d%d)$")
    if m then return tonumber(m) * 60 + tonumber(s) end
end

function M.fmt_seconds(sec)
    sec = math.floor(sec + 0.5)
    local h, m, s = math.floor(sec / 3600), math.floor(sec % 3600 / 60), sec % 60
    if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
    return string.format("%d:%02d", m, s)
end

--- Total running time of the pieces with a known length, or nil when none has one.
function M.total_length(entries, lengths)
    local total, any = 0, false
    local by_key = {}
    for t, len in pairs(lengths or {}) do by_key[M.key(t)] = len end
    for _, e in ipairs(entries) do
        if not M.is_divider(e) then
            local s = M.seconds(by_key[M.key(e)])
            if s then total = total + s; any = true end
        end
    end
    return any and M.fmt_seconds(total) or nil
end

--- A saved setlist's entries, spelt as the music spells them now; pieces no longer in the music
-- are kept (they make a "missing" page) and counted. -> entries, missing
function M.from_saved(saved, pieces)
    local by_key = {}
    for _, t in ipairs(pieces or {}) do by_key[M.key(t)] = t end
    local out, missing, titles = {}, 0, {}
    for _, e in ipairs(saved or {}) do
        if M.is_divider(e) then
            local d = M.make_divider(M.divider_name(e))
            if d then out[#out + 1] = d end
        elseif type(e) == "string" and M.trim(e) ~= "" then
            local t = by_key[M.key(e)]
            if not t then missing = missing + 1; titles[#titles + 1] = M.trim(e) end
            out[#out + 1] = t or M.trim(e)
        end
    end
    return out, missing, titles
end

--- A title for a setlist: nil + why when it can't be used.
function M.check_title(title)
    title = M.trim(title):gsub("%s+", " ")
    if title == "" then return nil, "Give the setlist a title." end
    if #title > 120 then return nil, "That title is too long." end
    return title
end

--- title if none of taken (a list of titles) has it, else "title V2", "V3"... (a "… V2" goes on
-- to V3). The same rule as the website's.
function M.free_title(title, taken)
    local set = {}
    for _, t in ipairs(taken or {}) do set[M.key(t)] = true end
    if not set[M.key(title)] then return title end
    local base, n = title:match("^(.-)%s+[Vv](%d+)$")
    if base then n = tonumber(n) + 1 else base, n = title, 2 end
    while set[M.key(base .. " V" .. n)] do n = n + 1 end
    return base .. " V" .. n
end

return M
