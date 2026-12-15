--[[--
Band Raw PDF Merger: plain Lua logic with no KOReader dependencies (the list of
PDFs in the source folder, its subfolder filters, setlist editing, the index and
title pages). Kept separate so it can be tested on a PC with LuaJIT.

Nothing here is shared with the other JB plugins: this plugin works on its own,
with no Wi-Fi, on any folder of PDFs.
]]

local M = {}

function M.trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local function strip(path)
    return (tostring(path or ""):gsub("/+$", ""))
end
M.strip = strip

--- True when path is folder or inside it.
function M.inside(path, folder)
    if not path or not folder or folder == "" then return false end
    folder = strip(folder)
    return path == folder or path:sub(1, #folder + 1) == folder .. "/"
end

--- A file-name-safe version of a title.
function M.safe_name(s)
    s = tostring(s or ""):gsub('[\\/:*?"<>|%z\1-\31]', "_")
    s = M.trim(s):gsub("^%.+", ""):gsub("%.+$", "")
    if s == "" then s = "_" end
    return s
end

--- The file name of a merged setlist.
function M.output_name(title)
    return M.safe_name(title) .. ".pdf"
end

M.OUTPUT_NAME = "Merged Setlists"

--- The usual output folder: "Merged Setlists" inside the source folder (never listed as music).
function M.default_output(source)
    return strip(source) .. "/" .. M.OUTPUT_NAME
end

function M.piece_count(n)
    return n == 1 and "1 piece" or (n .. " pieces")
end

---------------------------------------------------------------------------
-- The library: every PDF under the source folder
---------------------------------------------------------------------------

-- Accented capitals and small letters (UTF-8) -> plain letters, for sorting, search and A-Z.
local FOLD = {}
do
    local groups = {
        A = "ÀÁÂÃÄÅàáâãäå", C = "Çç", E = "ÈÉÊËèéêë", I = "ÌÍÎÏìíîï", N = "Ññ",
        O = "ÒÓÔÕÖØòóôõöø", U = "ÙÚÛÜùúûü", Y = "Ýýÿ",
    }
    for letter, chars in pairs(groups) do
        for ch in chars:gmatch("[\192-\247][\128-\191]*") do FOLD[ch] = letter:lower() end
    end
end

function M.fold(s)
    return (tostring(s or ""):gsub("[\192-\247][\128-\191]*", function(ch) return FOLD[ch] end))
end

--- Sort key: lower case, accents folded, leading punctuation dropped, and numbers
-- padded so "Piece 2" comes before "Piece 10".
local function sort_key(s)
    local t = M.fold(s):lower():gsub("^[^%w]+", "")
    t = t:gsub("%d+", function(d) return string.rep("0", math.max(0, 8 - #d)) .. d end)
    return t
end
M.sort_key = sort_key

--- A piece's title from its file name: the name without ".pdf".
function M.title_of(name)
    return (tostring(name or ""):gsub("%.[Pp][Dd][Ff]$", ""))
end

--[[--
Build the library from the files found (see main.lua findPdfs).
files: { {path=, name=, size=, mtime=}, ... } with absolute paths under source.
Returns
  library = { {key= path relative to source, title=, display=, folder= relative folder or "",
               path=, size=, mtime=}, ... } sorted A-Z (then by folder);
  folders = { {path= relative folder, label=, count= PDFs in it and below}, ... } A-Z,
            every folder that has PDFs in it or below it.
]]
function M.build_library(files, source)
    source = strip(source)
    local lib, counts = {}, {}
    for _, f in ipairs(files) do
        if M.inside(f.path, source) and f.path ~= source then
            local rel = f.path:sub(#source + 2)
            local folder = rel:match("^(.*)/[^/]*$") or ""
            local title = M.title_of(rel:match("([^/]+)$"))
            table.insert(lib, { key = rel, title = title, display = title, folder = folder,
                                path = f.path, size = f.size, mtime = f.mtime })
            -- Count it in its folder and every folder above it.
            local p = folder
            while p ~= "" do
                counts[p] = (counts[p] or 0) + 1
                p = p:match("^(.*)/[^/]*$") or ""
            end
        end
    end
    table.sort(lib, function(a, b)
        local ka, kb = sort_key(a.title), sort_key(b.title)
        if ka ~= kb then return ka < kb end
        return sort_key(a.folder) < sort_key(b.folder)
    end)
    local folders = {}
    for p, n in pairs(counts) do
        table.insert(folders, { path = p, label = p:gsub("/", " / "), count = n })
    end
    table.sort(folders, function(a, b) return sort_key(a.path) < sort_key(b.path) end)
    return lib, folders
end

function M.index_by_key(lib)
    local by = {}
    for _, e in ipairs(lib) do by[e.key] = e end
    return by
end

--- True when two or more pieces share a title (then the list shows their folders).
function M.duplicate_titles(lib)
    local seen, dup = {}, {}
    for _, e in ipairs(lib) do
        local k = sort_key(e.title)
        if seen[k] then dup[k] = true end
        seen[k] = true
    end
    return function(e) return dup[sort_key(e.title)] == true end
end

--- Pieces matching the search words (all of them, in the title or folder, ignoring
-- case and accents) and inside the chosen folder (nil = everything).
function M.filter(lib, query, folder)
    local words = {}
    for w in M.fold(query or ""):lower():gmatch("%S+") do table.insert(words, w) end
    local out = {}
    for _, e in ipairs(lib) do
        local ok = folder == nil or folder == "" or e.folder == folder or M.inside(e.folder, folder)
        if ok and #words > 0 then
            local hay = M.fold(e.title .. " " .. e.folder):lower()
            for _, w in ipairs(words) do
                if not hay:find(w, 1, true) then ok = false; break end
            end
        end
        if ok then table.insert(out, e) end
    end
    return out
end

--- Jump key for a title: its first letter A-Z, or "#".
function M.letter_of(display)
    local c = M.fold(display):gsub("^[^%w]+", ""):sub(1, 1):upper()
    if c:match("%u") then return c end
    return "#"
end

function M.letters_present(list)
    local seen, out = {}, {}
    for _, e in ipairs(list) do seen[M.letter_of(e.display)] = true end
    if seen["#"] then table.insert(out, "#") end
    for b = string.byte("A"), string.byte("Z") do
        local c = string.char(b)
        if seen[c] then table.insert(out, c) end
    end
    return out
end

function M.first_index_for_letter(list, letter)
    for i, e in ipairs(list) do
        if M.letter_of(e.display) == letter then return i end
    end
end

---------------------------------------------------------------------------
-- Setlist editing (lists of {key= relative path, title=})
---------------------------------------------------------------------------

function M.positions_of(setlist, key)
    local out = {}
    for i, s in ipairs(setlist) do
        if s.key == key then table.insert(out, i) end
    end
    return out
end

function M.move(setlist, from, to)
    local n = #setlist
    if from < 1 or from > n then return from end
    to = math.max(1, math.min(n, math.floor(tonumber(to) or from)))
    local item = table.remove(setlist, from)
    table.insert(setlist, to, item)
    return to
end

function M.remove(setlist, i)
    if i >= 1 and i <= #setlist then table.remove(setlist, i) end
end

--- How many setlist entries aren't in the source folder any more.
function M.count_missing(setlist, bykey)
    local n = 0
    for _, s in ipairs(setlist) do
        if not bykey[s.key] then n = n + 1 end
    end
    return n
end

--- A clean copy of a saved list ({key=, title=} entries only).
function M.copy_list(list)
    local out = {}
    for _, s in ipairs(type(list) == "table" and list or {}) do
        if type(s) == "table" and type(s.key) == "string" then
            table.insert(out, { key = s.key, title = type(s.title) == "string" and s.title or M.title_of(s.key) })
        end
    end
    return out
end

--- Saved setlists A-Z, but names starting with a date (e.g. 20261028 - …) first, newest first.
function M.sort_saved(list)
    local out = {}
    for _, s in ipairs(type(list) == "table" and list or {}) do
        if type(s) == "table" and type(s.title) == "string" then table.insert(out, s) end
    end
    local function dated(s) return s.title:match("^%d%d%d%d%-?%d%d%-?%d%d") ~= nil end
    table.sort(out, function(a, b)
        local da, db = dated(a), dated(b)
        if da ~= db then return da end
        if da then return a.title:lower() > b.title:lower() end
        return sort_key(a.title) < sort_key(b.title)
    end)
    return out
end

--- Put a setlist into the saved list (replacing one with the same title, any case).
function M.remember(saved, entry)
    local out = {}
    for _, s in ipairs(type(saved) == "table" and saved or {}) do
        if type(s) == "table" and type(s.title) == "string" and s.title:lower() ~= entry.title:lower() then
            table.insert(out, s)
        end
    end
    table.insert(out, entry)
    return out
end

function M.forget(saved, title)
    local out = {}
    for _, s in ipairs(type(saved) == "table" and saved or {}) do
        if type(s) == "table" and s.title ~= title then table.insert(out, s) end
    end
    return out
end

---------------------------------------------------------------------------
-- WinAnsi text and Helvetica widths (for the index and title pages)
---------------------------------------------------------------------------

local CP1252 = {
    [0x20AC] = 0x80, [0x201A] = 0x82, [0x0192] = 0x83, [0x201E] = 0x84, [0x2026] = 0x85,
    [0x2020] = 0x86, [0x2021] = 0x87, [0x02C6] = 0x88, [0x2030] = 0x89, [0x0160] = 0x8A,
    [0x2039] = 0x8B, [0x0152] = 0x8C, [0x017D] = 0x8E, [0x2018] = 0x91, [0x2019] = 0x92,
    [0x201C] = 0x93, [0x201D] = 0x94, [0x2022] = 0x95, [0x2013] = 0x96, [0x2014] = 0x97,
    [0x02DC] = 0x98, [0x2122] = 0x99, [0x0161] = 0x9A, [0x203A] = 0x9B, [0x0153] = 0x9C,
    [0x017E] = 0x9E, [0x0178] = 0x9F,
}

--- UTF-8 text as WinAnsi bytes (characters Helvetica can't show become "?";
-- emoji variation selectors are dropped).
function M.winansi(codepoints)
    local out = {}
    for _, cp in ipairs(codepoints) do
        if cp == 0xFE0F or cp == 0x200D then
            -- nothing
        elseif cp >= 32 and cp < 127 then out[#out + 1] = string.char(cp)
        elseif cp >= 0xA0 and cp <= 0xFF then out[#out + 1] = string.char(cp)
        elseif CP1252[cp] then out[#out + 1] = string.char(CP1252[cp])
        elseif cp == 9 then out[#out + 1] = " "
        else out[#out + 1] = "?" end
    end
    return table.concat(out)
end

-- Widths (1/1000 em) of WinAnsi characters 32-255.
local HELV = { 278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584, 761, 556, 556, 222, 556, 333, 1000, 556, 556, 333, 1000, 667, 333, 1000, 556, 611, 556, 556, 222, 222, 333, 333, 350, 556, 1000, 333, 1000, 500, 333, 944, 556, 500, 667, 278, 333, 556, 556, 556, 556, 260, 556, 333, 737, 370, 556, 584, 333, 737, 333, 400, 584, 333, 333, 333, 556, 537, 278, 333, 333, 365, 556, 834, 834, 834, 611, 667, 667, 667, 667, 667, 667, 1000, 722, 667, 667, 667, 667, 278, 278, 278, 278, 722, 722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611, 556, 556, 556, 556, 556, 556, 889, 500, 556, 556, 556, 556, 278, 278, 278, 278, 556, 556, 556, 556, 556, 556, 556, 584, 611, 556, 556, 556, 556, 500, 556, 500 }
local HELV_BOLD = { 278, 333, 474, 556, 556, 889, 722, 238, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 333, 333, 584, 584, 584, 611, 975, 722, 722, 722, 722, 667, 611, 778, 722, 278, 556, 722, 611, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 333, 278, 333, 584, 556, 333, 556, 611, 556, 611, 556, 333, 611, 611, 278, 278, 556, 278, 889, 611, 611, 611, 611, 389, 556, 333, 611, 556, 778, 556, 556, 500, 389, 280, 389, 584, 761, 556, 611, 278, 556, 500, 1000, 556, 556, 333, 1000, 667, 333, 1000, 611, 611, 611, 611, 278, 278, 500, 500, 350, 556, 1000, 333, 1000, 556, 333, 944, 611, 500, 667, 278, 333, 556, 556, 556, 556, 280, 556, 333, 737, 370, 556, 584, 333, 737, 333, 400, 584, 333, 333, 333, 611, 556, 278, 333, 333, 365, 556, 834, 834, 834, 611, 722, 722, 722, 722, 722, 722, 1000, 722, 667, 667, 667, 667, 278, 278, 278, 278, 722, 722, 778, 778, 778, 778, 778, 584, 778, 722, 722, 722, 722, 667, 667, 611, 556, 556, 556, 556, 556, 556, 889, 556, 556, 556, 556, 556, 278, 278, 278, 278, 611, 611, 611, 611, 611, 611, 611, 584, 611, 611, 611, 611, 611, 556, 611, 556 }

--- Width in points of WinAnsi bytes in Helvetica (bold = Helvetica-Bold) at a size.
function M.text_width(bytes, size, bold)
    local t, w = bold and HELV_BOLD or HELV, 0
    for i = 1, #bytes do
        local b = bytes:byte(i)
        w = w + (t[b - 31] or 556)
    end
    return w * size / 1000
end

local function wrap(text, size, bold, max_w)
    local lines, cur = {}, ""
    for word in text:gmatch("%S+") do
        local trial = cur == "" and word or (cur .. " " .. word)
        if cur == "" or M.text_width(trial, size, bold) <= max_w then
            cur = trial
        else
            table.insert(lines, cur)
            cur = word
        end
    end
    if cur ~= "" then table.insert(lines, cur) end
    if #lines == 0 then lines = { text } end
    return lines
end

local function fmt(v) return (string.format("%.2f", v):gsub("0+$", ""):gsub("%.$", "")) end

local function pdf_text(bytes)
    return "(" .. bytes:gsub("[\\()]", "\\%0") .. ")"
end

--[[--
The index page(s) (heading = the setlist name, a
rule, then "1.  Title" in as large a font as fits on one page, in columns).
heading, titles: WinAnsi bytes. w, h: page size in points.
Returns { {content=PDF drawing instructions, links={ {rect={x1,y1,x2,y2}, entry=i}, ... }}, ... }
(each line jumps to its piece).
]]
function M.contents_pages(heading, titles, w, h)
    if #titles == 0 then return {} end
    local margin, gutter = 40, 20
    local max_font, min_font = 14, 3
    local available = w - 2 * margin
    local hsize = 18
    while hsize > 12 and M.text_width(heading, hsize, true) > available do hsize = hsize - 1 end
    local hlines = wrap(heading, hsize, true, available)
    local hgap = hsize * 1.25
    local hbase = h - margin - hsize
    local rule_y = hbase - (#hlines - 1) * hgap - 12
    local top = rule_y - 12

    local texts = {}
    for i, t in ipairs(titles) do texts[i] = i .. ".  " .. t end
    local n = #texts

    local function layout(fs)
        local lh = fs >= 6 and fs * 1.5 or fs + math.max(1.5, fs * 0.5)
        local first = top - fs
        local rows = math.max(1, math.floor((first - margin) / lh) + 1)
        return lh, first, rows
    end
    local fs, lh, first, cols, per_page
    for k = 0, math.floor((max_font - min_font) / 0.5) do
        local size = max_font - 0.5 * k
        local l, f, rows = layout(size)
        local widest = 0
        for _, t in ipairs(texts) do widest = math.max(widest, M.text_width(t, size)) end
        local max_cols = math.max(1, math.floor((available + gutter) / (widest + gutter)))
        local need = math.ceil(n / rows)
        if need <= max_cols then
            fs, lh, first, cols, per_page = size, l, f, need, n
            break
        end
    end
    if not fs then
        fs = min_font
        local rows
        lh, first, rows = layout(fs)
        cols = math.max(1, math.floor((available + gutter) / (45 + gutter)))
        per_page = rows * cols
    end
    local colw = (available - gutter * (cols - 1)) / cols

    local pages = {}
    for start = 1, n, per_page do
        local last = math.min(n, start + per_page - 1)
        local count = last - start + 1
        local rows = math.ceil(count / cols)
        local c, links = {}, {}
        c[#c + 1] = "0 g BT /F2 " .. fmt(hsize) .. " Tf"
        for li, line in ipairs(hlines) do
            local x = (w - M.text_width(line, hsize, true)) / 2
            c[#c + 1] = "1 0 0 1 " .. fmt(x) .. " " .. fmt(hbase - (li - 1) * hgap) .. " Tm " .. pdf_text(line) .. " Tj"
        end
        c[#c + 1] = "ET"
        c[#c + 1] = "0.5 G 0.8 w " .. fmt(margin) .. " " .. fmt(rule_y) .. " m " .. fmt(w - margin) .. " " .. fmt(rule_y) .. " l S"
        c[#c + 1] = "BT /F1 " .. fmt(fs) .. " Tf"
        for idx = 0, count - 1 do
            local text = texts[start + idx]
            local col, row = math.floor(idx / rows), idx % rows
            local x = margin + col * (colw + gutter)
            local y = first - row * lh
            while M.text_width(text, fs) > colw and #text > 3 do
                text = text:sub(1, -3) .. "\133" -- "…"
            end
            c[#c + 1] = "1 0 0 1 " .. fmt(x) .. " " .. fmt(y) .. " Tm " .. pdf_text(text) .. " Tj"
            table.insert(links, { rect = { x, y - fs * 0.3, x + math.max(colw * 0.9, M.text_width(text, fs)), y + fs },
                                  entry = start + idx })
        end
        c[#c + 1] = "ET"
        c[#c + 1] = "0.6 G 0.5 w"
        for ci = 1, cols - 1 do
            if count <= ci * rows then break end
            local dx = margin + ci * colw + (ci - 1) * gutter + gutter / 2
            c[#c + 1] = fmt(dx) .. " " .. fmt(first + fs + 3) .. " m " .. fmt(dx) .. " " ..
                fmt(first - (rows - 1) * lh - 3) .. " l S"
        end
        table.insert(pages, { content = table.concat(c, "\n") .. "\n", links = links })
    end
    return pages
end


--[[--
The title page: the setlist's name, large and bold, in the middle of the page
(wrapped onto up to three lines, shrinking to fit), with a smaller line under it.
title, subtitle: WinAnsi bytes (subtitle may be ""). w, h: page size in points.
Fonts: F1 Helvetica, F2 Helvetica-Bold. Returns the page's drawing instructions.
]]
function M.title_page(title, subtitle, w, h)
    local margin = math.max(36, w * 0.08)
    local available = w - 2 * margin
    local size, lines = 44, nil
    while true do
        lines = wrap(title, size, true, available)
        local widest = 0
        for _, l in ipairs(lines) do widest = math.max(widest, M.text_width(l, size, true)) end
        if (#lines <= 3 and widest <= available) or size <= 16 then break end
        size = size - 2
    end
    local gap = size * 1.2
    local sub = subtitle and subtitle ~= "" and subtitle or nil
    local sub_size = math.max(12, math.floor(size * 0.4))
    local block = (#lines - 1) * gap + size + (sub and (sub_size * 2.5) or 0)
    local top = h / 2 + block / 2 + h * 0.04
    local c = { "0 g BT" }
    c[#c + 1] = "/F2 " .. fmt(size) .. " Tf"
    local y = top - size
    for _, line in ipairs(lines) do
        while M.text_width(line, size, true) > available and #line > 3 do line = line:sub(1, -3) .. "\133" end
        local x = (w - M.text_width(line, size, true)) / 2
        c[#c + 1] = "1 0 0 1 " .. fmt(x) .. " " .. fmt(y) .. " Tm " .. pdf_text(line) .. " Tj"
        y = y - gap
    end
    if sub then
        y = y + gap - size * 0.2 - sub_size * 2.2
        c[#c + 1] = "/F1 " .. fmt(sub_size) .. " Tf"
        local x = (w - M.text_width(sub, sub_size)) / 2
        c[#c + 1] = "1 0 0 1 " .. fmt(x) .. " " .. fmt(y) .. " Tm " .. pdf_text(sub) .. " Tj"
    end
    c[#c + 1] = "ET"
    return table.concat(c, "\n") .. "\n"
end

return M
