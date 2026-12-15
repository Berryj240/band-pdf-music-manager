--[[--
Band Sync Tool: building one part of a setlist on the Kobo. Plain Lua + zlib (bspdf,
bspages), no KOReader widgets, so it can be tested on a PC.

Page order is the same as the website's part downloads (and the PC builder's):
title page (optional), index page(s) (optional), then the pieces in setlist order. A piece
this part doesn't have becomes one page saying so. Every page of each piece is copied byte
for byte. Bookmarks: "Title page", "Index", then one per piece.

The document info gets /BandPieces, JSON, so Band PDF Annotator can tell which piece a page is:
  { v = 1, made_by = "Band Sync Tool", ensemble = {id=, name=}, setlist = title,
    folder = part folder, part = part name,
    pieces = { {title, file, folder (where its music came from), size, hash, first, pages} | {title, missing = true, first, pages = 1}
               | {title, divider = true, first, pages = 1} } }
]]

local Pdf = require("bspdf")
local Pages = require("bspages")

local M = {}

-- Title, index and "missing" pages are landscape A5 unless a piece gives the size.
M.DEFAULT_W, M.DEFAULT_H = 595, 420

local function box_size(doc, page)
    local box = doc:resolve(page.dict.MediaBox or page.inherited.MediaBox)
    if Pdf.isArr(box) and #box >= 4 then
        local x1, y1 = tonumber(doc:resolve(box[1])), tonumber(doc:resolve(box[2]))
        local x2, y2 = tonumber(doc:resolve(box[3])), tonumber(doc:resolve(box[4]))
        if x1 and y1 and x2 and y2 then
            local w, h = math.abs(x2 - x1), math.abs(y2 - y1)
            local rot = tonumber(doc:resolve(page.dict.Rotate or page.inherited.Rotate)) or 0
            if rot % 180 == 90 then w, h = h, w end
            if w > 50 and h > 50 then return w, h end
        end
    end
end

local function winansi(text) return Pages.winansi(Pdf.codepoints(tostring(text or ""))) end
M.winansi = winansi

--- The page size the made pages use: the first piece's first page as seen.
--- Is item i the first of its piece? (A piece's files come one after another; dividers and
-- missing pieces stand alone. 1.6.25: a file seen again in the same run = the piece played twice
-- in a row, so it starts again with its own index row.)
local function file_key(it)
    if it.divider or not it.file then return nil end
    return tostring(it.folder or "") .. "/" .. tostring(it.file)
end
function M.first_of_piece(items, i)
    local it, prev = items[i], items[i - 1]
    if not prev or it.divider or prev.divider then return true end
    if string.lower(prev.title or "") ~= string.lower(it.title or "") then return true end
    local key = file_key(it)
    if not key or not file_key(prev) then return true end
    -- back to the start of this run: the same file already in it?
    local j = i - 1
    while j >= 1 do
        local k = file_key(items[j])
        if k == key then return true end
        if M.first_of_piece(items, j) then break end
        j = j - 1
    end
    return false
end

--- The part words of a "Piece - NN - Part.pdf" file name ("Snare Drum"), or nil.
function M.part_label(file)
    if type(file) ~= "string" then return nil end
    local label = file:match("^.-%s+%-%s+%d%d?%d?%s+%-%s+(.-)%.[Pp][Dd][Ff]$")
    if label and label ~= "" then return label end
end

local function page_size(items)
    for _, it in ipairs(items) do
        if it.path then
            local doc = Pdf.open(it.path)
            if doc then
                local pages = doc:pages()
                local w, h
                if pages[1] then w, h = box_size(doc, pages[1]) end
                doc:close()
                if w then return w, h end
            end
        end
    end
    return M.DEFAULT_W, M.DEFAULT_H
end

--[[--
Make one part's PDF.
opts = {
    path = output file,
    title = setlist title, part = part name,
    items = { {title=, path=(nil when this part doesn't have it), file=, folder=, size=, hash=}, ... },
    include_title = bool, include_index = bool,
    lengths = { [title] = "3:12" } (shown in the index),
    ensemble = {id=, name=}, folder = part folder,
    progress = function(i, n, title) -> false to stop,
    json_encode = function(table) -> text (none = no /BandPieces),
    missing_text = what a missing piece's page says (an item's own missing_text wins),
    made_by = "Band Offline Setlist Builder" (in /BandPieces; default Band Sync Tool),
    playlist = a YouTube playlist link: its QR code on the title page (website setlists only),
    logo = path of the title page's logo (a greyscale PNG from the website, bslogo), or nil,
}
Returns { pages=, pieces=, missing= } or nil, err.
]]
function M.make(opts)
    if #opts.items == 0 then return nil, "no pieces" end
    local pw, ph = page_size(opts.items)
    local w, werr = Pdf.writer(opts.path)
    if not w then return nil, werr end
    local fonts
    local function font_dict()
        if not fonts then
            local function f(base)
                return w:addObject(Pdf.Dict{ Type = Pdf.Name("Font"), Subtype = Pdf.Name("Type1"),
                    BaseFont = Pdf.Name(base), Encoding = Pdf.Name("WinAnsiEncoding") })
            end
            fonts = Pdf.Dict{ F1 = f("Helvetica"), F2 = f("Helvetica-Bold") }
        end
        return fonts
    end
    local function made_page(content, at)
        return w:addPage(Pdf.Dict{
            MediaBox = Pdf.Arr{ 0, 0, pw, ph },
            Resources = Pdf.Dict{ Font = font_dict() },
        }, content, at)
    end

    local part = Pages.trim(opts.part)
    local name = Pages.trim(opts.title)
    local spans, missing = {}, 0
    local ok, err = pcall(function()
        for i, it in ipairs(opts.items) do
            if opts.progress and opts.progress(i, #opts.items, it.title) == false then error({ msg = "stopped" }) end
            local start = w:pageCount() + 1
            if it.divider then
                -- A section divider: its name, large, on a page of its own.
                local num = made_page(Pages.title_page(winansi(it.title), "", pw, ph))
                spans[i] = { start = start, count = 1, obj = num }
            elseif it.path then
                local doc, derr = Pdf.open(it.path)
                if not doc then error({ msg = "Can't read " .. tostring(it.file or it.title) .. ": " .. tostring(derr) }) end
                local pages = doc:pages()
                if #pages == 0 then doc:close(); error({ msg = "'" .. it.title .. "' has no pages." }) end
                for _, page in ipairs(pages) do w:copyPage(doc, page) end
                doc:close()
                spans[i] = { start = start, count = #pages, obj = w:pageObject(start) }
            else
                missing = missing + 1
                local num = made_page(Pages.missing_page(winansi(it.title),
                    winansi(it.missing_text or opts.missing_text
                            or ("Not in the " .. (part ~= "" and part or "part's") .. " music yet")), pw, ph))
                spans[i] = { start = start, count = 1, obj = num }
            end
        end
    end)
    if not ok then
        w:abort()
        return nil, type(err) == "table" and err.msg or tostring(err)
    end

    local front, front_outline, row_item = 0, {}, {}
    local ok2, err2 = pcall(function()
        if opts.include_title then
            front = front + 1
            -- Pictures on the title page (website setlists only): its logo and/or its YouTube
            -- playlist's QR code (tappable), side by side.
            local grid
            if type(opts.playlist) == "string" and opts.playlist:match("^https?://") then
                local okq, qrencode = pcall(require, "ffi/qrencode")
                if okq and qrencode then
                    local okg, good, g = pcall(qrencode.qrcode, opts.playlist)
                    if okg and good and type(g) == "table" then grid = g end
                end
            end
            local logo
            if type(opts.logo) == "string" and opts.logo ~= "" then
                local okl, Logo = pcall(require, "bslogo")
                local pic = okl and Logo.read(opts.logo)
                if pic then logo = pic end
            end
            if (grid or logo) and Pages.title_page_art then
                local content, rect = Pages.title_page_art(winansi(name), winansi(part), pw, ph,
                    { grid = grid, caption = grid and winansi("Scan or tap to play the videos") or nil,
                      logo = logo and { w = logo.w, h = logo.h } or nil })
                local res = Pdf.Dict{ Font = font_dict() }
                if logo then
                    res.XObject = Pdf.Dict{ Logo = w:addStream(Pdf.Dict{
                        Type = Pdf.Name("XObject"), Subtype = Pdf.Name("Image"), Width = logo.w, Height = logo.h,
                        ColorSpace = Pdf.Name("DeviceGray"), BitsPerComponent = 8, Filter = Pdf.Name("FlateDecode"),
                        DecodeParms = Pdf.Dict{ Predictor = 15, Colors = 1, BitsPerComponent = 8, Columns = logo.w },
                    }, logo.data) }
                end
                local page = { MediaBox = Pdf.Arr{ 0, 0, pw, ph }, Resources = res }
                if rect then
                    page.Annots = Pdf.Arr{ w:addObject(Pdf.Dict{
                        Type = Pdf.Name("Annot"), Subtype = Pdf.Name("Link"),
                        Rect = Pdf.Arr{ rect[1], rect[2], rect[3], rect[4] }, Border = Pdf.Arr{ 0, 0, 0 },
                        A = Pdf.Dict{ S = Pdf.Name("URI"), URI = Pdf.byteString(opts.playlist) },
                    }) }
                end
                w:addPage(Pdf.Dict(page), content, front)
            else
                made_page(Pages.title_page(winansi(name), winansi(part), pw, ph), front)
            end
            table.insert(front_outline, { title = "Title page", page = 1 })
        end
        if opts.include_index then
            -- A piece with several files (one after another) is one row, at its first file.
            local titles = {}
            for i, it in ipairs(opts.items) do
                if M.first_of_piece(opts.items, i) then
                    local r = #titles + 1
                    row_item[r] = i
                    if it.divider then
                        titles[r] = { text = winansi(it.title), bold = true }   -- bold, not numbered
                    else
                        local len = opts.lengths and opts.lengths[it.title]
                        titles[r] = winansi(it.title .. (len and len ~= "" and ("  (" .. len .. ")") or ""))
                    end
                end
            end
            local heading = winansi(name .. (part ~= "" and (" \194\183 " .. part) or ""))
            local cpages = Pages.contents_pages(heading, titles, pw, ph)
            if #cpages > 0 then table.insert(front_outline, { title = "Index", page = front + 1 }) end
            -- (1.5.1) the index rows don't jump to their pieces when tapped: on a stand a tap meant to turn
            -- the page could land on one (John, 12 Nov). The bookmarks still do.
            for _, cp in ipairs(cpages) do
                front = front + 1
                w:addPage(Pdf.Dict{
                    MediaBox = Pdf.Arr{ 0, 0, pw, ph },
                    Resources = Pdf.Dict{ Font = font_dict() },
                }, cp.content, front)
            end
        end
    end)
    if not ok2 then
        w:abort()
        return nil, tostring(err2)
    end
    local outline = front_outline
    -- distinct files per piece (a piece repeated with the same file still has one)
    local files_of, seen_file = {}, {}
    for _, it in ipairs(opts.items) do
        if not it.divider and it.path then
            local k = string.lower(it.title)
            local fk = k .. "\n" .. tostring(file_key(it) or it.path)
            if not seen_file[fk] then
                seen_file[fk] = true
                files_of[k] = (files_of[k] or 0) + 1
            end
        end
    end
    for i, it in ipairs(opts.items) do
        local label = it.title
        -- a piece with several files: each bookmark says which (the part words in its file name)
        if not it.divider and it.path and (files_of[string.lower(it.title)] or 0) > 1 then
            label = it.title .. " \194\183 " .. (M.part_label(it.file) or tostring(it.file))
        end
        table.insert(outline, { title = label, page = spans[i].start + front })
    end
    local info = { Title = name .. (part ~= "" and (" - " .. part) or ""), Producer = "Band Sync Tool" }
    if opts.json_encode then
        local pieces = {}
        for i, it in ipairs(opts.items) do
            if it.divider then
                pieces[i] = { title = it.title, divider = true, first = spans[i].start + front, pages = 1 }
            elseif it.path then
                pieces[i] = { title = it.title, file = it.file, folder = it.folder or opts.folder, size = tonumber(it.size),
                              hash = it.hash, first = spans[i].start + front, pages = spans[i].count }
            else
                pieces[i] = { title = it.title, missing = true, first = spans[i].start + front, pages = 1 }
            end
        end
        local okj, text = pcall(opts.json_encode, { v = 1, made_by = opts.made_by or "Band Sync Tool", ensemble = opts.ensemble,
                                                    setlist = name, folder = opts.folder, part = part,
                                                    pieces = pieces })
        if okj and type(text) == "string" then info.BandPieces = text end
    end
    local fin, ferr = w:finish{ outline = outline, info = info }
    if not fin then return nil, ferr end
    return { pages = w:pageCount(), pieces = #opts.items, missing = missing }
end

return M
