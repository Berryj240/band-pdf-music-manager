--[[--
Band Sync Tool: the pages it draws itself (title page, index pages, "not in your music yet"
pages), as PDF drawing instructions in Helvetica (F1) and Helvetica-Bold (F2). Plain Lua, no
KOReader parts, so it can be tested on a PC. The title and index page code is Band Raw PDF
Merger's (brmcore), copied so the plugins never depend on each other.
]]

local M = {}

function M.trim(s)
    return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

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

    -- A title is text, or {text=, bold=true} for a section divider (bold, not numbered).
    local texts, bold, num = {}, {}, 0
    for i, t in ipairs(titles) do
        if type(t) == "table" then
            texts[i], bold[i] = t.text, true
        else
            num = num + 1
            texts[i] = num .. ".  " .. t
        end
    end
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
        for i, t in ipairs(texts) do widest = math.max(widest, M.text_width(t, size, bold[i])) end
        local max_cols = math.max(1, math.floor((available + gutter) / (widest + gutter)))
        local need = math.ceil(n / rows)
        if need <= max_cols then
            fs, lh, first, cols, per_page = size, l, f, need, n
            break
        end
    end
    if not fs then
        -- still too many at the smallest size: squeeze in enough columns for one page (titles
        -- shortened), so the index is always one page, as the website's (1.5.1)
        fs = min_font
        local rows
        lh, first, rows = layout(fs)
        cols = math.max(1, math.ceil(n / rows))
        per_page = n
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
            local text, b = texts[start + idx], bold[start + idx]
            local col, row = math.floor(idx / rows), idx % rows
            local x = margin + col * (colw + gutter)
            local y = first - row * lh
            while M.text_width(text, fs, b) > colw and #text > 3 do
                text = text:sub(1, -3) .. "\133" -- "…"
            end
            if b then c[#c + 1] = "/F2 " .. fmt(fs) .. " Tf" end
            c[#c + 1] = "1 0 0 1 " .. fmt(x) .. " " .. fmt(y) .. " Tm " .. pdf_text(text) .. " Tj"
            if b then c[#c + 1] = "/F1 " .. fmt(fs) .. " Tf" end
            table.insert(links, { rect = { x, y - fs * 0.3, x + math.max(colw * 0.9, M.text_width(text, fs, b)), y + fs },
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
function M.title_page(title, subtitle, w, h, qr)
    if qr and type(qr.grid) == "table" and #qr.grid > 0 then return M.title_page_qr(title, subtitle, w, h, qr) end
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


--[[--
A title page with a QR code under the title (a setlist's YouTube playlist): the title and
part in the top half, the code below, a caption under it. qr = {grid (from KOReader's
ffi/qrencode: grid[x][y], > 0 = dark), caption (WinAnsi bytes)}.
Returns content, rect {x0, y0, x1, y1} of the code (for a link).
]]
function M.title_page_qr(title, subtitle, w, h, qr)
    local margin = math.max(36, w * 0.08)
    local available = w - 2 * margin
    local size, lines = 36, nil
    while true do
        lines = wrap(title, size, true, available)
        local widest = 0
        for _, l in ipairs(lines) do widest = math.max(widest, M.text_width(l, size, true)) end
        if (#lines <= 2 and widest <= available) or size <= 14 then break end
        size = size - 2
    end
    local gap = size * 1.2
    local sub = subtitle and subtitle ~= "" and subtitle or nil
    local sub_size = math.max(12, math.floor(size * 0.45))
    local c = { "0 g BT" }
    c[#c + 1] = "/F2 " .. fmt(size) .. " Tf"
    local y = h - math.max(36, h * 0.09) - size
    for _, line in ipairs(lines) do
        while M.text_width(line, size, true) > available and #line > 3 do line = line:sub(1, -3) .. "\133" end
        c[#c + 1] = "1 0 0 1 " .. fmt((w - M.text_width(line, size, true)) / 2) .. " " .. fmt(y) .. " Tm " .. pdf_text(line) .. " Tj"
        y = y - gap
    end
    if sub then
        y = y + gap - size * 0.2 - sub_size * 1.8
        c[#c + 1] = "/F1 " .. fmt(sub_size) .. " Tf"
        c[#c + 1] = "1 0 0 1 " .. fmt((w - M.text_width(sub, sub_size)) / 2) .. " " .. fmt(y) .. " Tm " .. pdf_text(sub) .. " Tj"
    end
    c[#c + 1] = "ET"
    -- the code: as big as fits between the text and the caption
    local cap_size = 11
    local bottom = math.max(28, h * 0.06) + cap_size * 2
    local room = (y - sub_size) - bottom
    local n = #qr.grid
    local quiet = 2                                      -- light modules around the code
    local mod = math.max(1, math.min(room, w * 0.45, h * 0.55) / (n + 2 * quiet))
    local side = mod * (n + 2 * quiet)
    local x0 = (w - side) / 2
    local y0 = bottom + math.max(0, (room - side) / 2)
    c[#c + 1] = "0 g"
    for x, col in ipairs(qr.grid) do
        for yy, v in ipairs(col) do
            if v > 0 then
                c[#c + 1] = fmt(x0 + (quiet + x - 1) * mod) .. " " .. fmt(y0 + side - (quiet + yy) * mod) .. " "
                    .. fmt(mod) .. " " .. fmt(mod) .. " re"
            end
        end
    end
    c[#c + 1] = "f"
    if qr.caption and qr.caption ~= "" then
        c[#c + 1] = "BT /F1 " .. fmt(cap_size) .. " Tf 1 0 0 1 " .. fmt((w - M.text_width(qr.caption, cap_size)) / 2) .. " "
            .. fmt(y0 - cap_size * 1.6) .. " Tm " .. pdf_text(qr.caption) .. " Tj ET"
    end
    return table.concat(c, "\n") .. "\n", { x0, y0, x0 + side, y0 + side }
end

--[[--
A title page with pictures, like a cover a band makes by hand (the website draws the same:
bmm/build.py _title_page_art and art_layout; change both together): the setlist's title in bold
at the top, the pictures in a row across the middle (a logo and the YouTube playlist's QR code
side by side, or one centred), the part's name underneath.
art = { logo = {w, h} (drawn as /Logo, the page's XObject), grid = QR grid (ffi/qrencode),
        caption = WinAnsi bytes under the QR code }.
Returns content, rect {x0, y0, x1, y1} of the QR code (for a link) or nil.
]]
M.ART = { top = 0.09, title_max = 30, title_min = 14, pic_h = 0.46, pic_w = 0.8, gap = 0.06, sub = 0.055, caption = 10 }

function M.title_page_art(title, subtitle, w, h, art)
    local A = M.ART
    local margin = math.max(36, w * 0.08)
    local available = w - 2 * margin
    local size, lines = A.title_max, nil
    while true do
        lines = wrap(title, size, true, available)
        local widest = 0
        for _, l in ipairs(lines) do widest = math.max(widest, M.text_width(l, size, true)) end
        if (#lines <= 2 and widest <= available) or size <= A.title_min then break end
        size = size - 2
    end
    local sub = subtitle and subtitle ~= "" and subtitle or nil
    local pics = {}
    if art.logo then pics[#pics + 1] = "logo" end
    if art.grid and #art.grid > 0 then pics[#pics + 1] = "qr" end
    -- where things go (the same sums as art_layout on the website)
    local top = h * A.top
    local ys, y = {}, h - top - size
    for _i = 1, #lines do ys[#ys + 1] = y; y = y - size * 1.2 end
    local title_bottom = y + size * 1.2 - size * 0.3
    local sub_size = sub and math.max(12, h * A.sub) or 0
    local sub_y = sub and h * 0.12 or 0
    local cap = A.caption
    local room_top = title_bottom - h * 0.05
    local room_bottom = (sub and (sub_y + sub_size * 1.2) or h * 0.08) + cap * 2.2
    local gap = w * A.gap
    local per = (w * A.pic_w - (#pics - 1) * gap) / math.max(1, #pics)   -- each picture's share of the width
    local side = math.max(36, math.min(room_top - room_bottom, h * A.pic_h, per))
    local total = #pics * side + (#pics - 1) * gap
    local x = (w - total) / 2
    local y0 = room_bottom + math.max(0, (room_top - room_bottom - side) / 2)

    local c = { "0 g BT", "/F2 " .. fmt(size) .. " Tf" }
    for i, line in ipairs(lines) do
        while M.text_width(line, size, true) > available and #line > 3 do line = line:sub(1, -3) .. "\133" end
        c[#c + 1] = "1 0 0 1 " .. fmt((w - M.text_width(line, size, true)) / 2) .. " " .. fmt(ys[i]) .. " Tm " .. pdf_text(line) .. " Tj"
    end
    if sub then
        local s = sub
        while M.text_width(s, sub_size) > available and #s > 3 do s = s:sub(1, -3) .. "\133" end
        c[#c + 1] = "/F1 " .. fmt(sub_size) .. " Tf"
        c[#c + 1] = "1 0 0 1 " .. fmt((w - M.text_width(s, sub_size)) / 2) .. " " .. fmt(sub_y) .. " Tm " .. pdf_text(s) .. " Tj"
    end
    c[#c + 1] = "ET"
    local rect
    for i, kind in ipairs(pics) do
        local px = x + (i - 1) * (side + gap)
        if kind == "logo" then
            local s = math.min(side / art.logo.w, side / art.logo.h)
            local dw, dh = art.logo.w * s, art.logo.h * s
            c[#c + 1] = "q " .. fmt(dw) .. " 0 0 " .. fmt(dh) .. " " .. fmt(px + (side - dw) / 2) .. " "
                .. fmt(y0 + (side - dh) / 2) .. " cm /Logo Do Q"
        else
            local n = #art.grid
            local quiet = 2
            local mod = side / (n + 2 * quiet)
            c[#c + 1] = "0 g"
            for gx, col in ipairs(art.grid) do
                for gy, v in ipairs(col) do
                    if v > 0 then
                        c[#c + 1] = fmt(px + (quiet + gx - 1) * mod) .. " " .. fmt(y0 + side - (quiet + gy) * mod) .. " "
                            .. fmt(mod) .. " " .. fmt(mod) .. " re"
                    end
                end
            end
            c[#c + 1] = "f"
            if art.caption and art.caption ~= "" then
                c[#c + 1] = "BT /F1 " .. fmt(cap) .. " Tf 1 0 0 1 " .. fmt(px + (side - M.text_width(art.caption, cap)) / 2) .. " "
                    .. fmt(y0 - cap * 1.6) .. " Tm " .. pdf_text(art.caption) .. " Tj ET"
            end
            rect = { px, y0, px + side, y0 + side }
        end
    end
    return table.concat(c, "\n") .. "\n", rect
end

--[[--
A page standing in for a piece this part doesn't have: the piece's name, large, and a line
under it ("Not in the Solo Cornet music yet"). title, line: WinAnsi bytes.
]]
function M.missing_page(title, line, w, h)
    return M.title_page(title, line, w, h)
end

return M
