--[[--
Band Raw PDF Merger: making the merged PDF. Uses only brmpdf (plain Lua + zlib)
and brmcore, so it can be tested on a PC; no KOReader widgets here.

Every page of each chosen PDF is copied byte for byte (nothing is redrawn), in
setlist order, with a bookmark per piece, and optionally a title page and an
index page (each line of the index jumps to its piece).

Piece list: the document info gets /JBSimplePieces (the format's name, kept so both JBs and
Band PDF Annotators read it), JSON
  { v = 1, made_by = "Band Raw PDF Merger", setlist = title,
    pieces = { { title, file = source file name, size = its bytes,
                 first = its first page in this PDF, pages = how many }, ... } }
so a drawing plugin can keep marks per piece (by file name) and show them in every
setlist with that piece. It's deliberately not the band setlists' /JBPieces, so
nothing treats these pieces as band music. Nothing here needs any other plugin.
]]

local Pdf = require("brmpdf")
local Core = require("brmcore")

local M = {}

--- A page's size as seen (honours /Rotate), or nil.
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

local function winansi(text) return Core.winansi(Pdf.codepoints(tostring(text or ""))) end

-- Used for the title and index pages when no piece gives a size: landscape A5.
M.DEFAULT_W, M.DEFAULT_H = 595, 420

--[[--
Make one merged PDF.
opts = {
    path = output file,
    title = setlist name (shown on the title and index pages, and the PDF's title),
    items = { {title=, path=, size=}, ... } in setlist order (files that exist),
    include_title = bool, include_index = bool,
    progress = function(i, n, title) -> false to stop,
    json_encode = function(table) -> text (for the piece list; none = no piece list),
}
Returns { pages=, pieces= } or nil, err ("stopped" if progress said stop).
]]
function M.make(opts)
    if #opts.items == 0 then return nil, "no pieces" end
    local w, werr = Pdf.writer(opts.path)
    if not w then return nil, werr end
    local docs = {}
    local function open(path)
        if docs[path] == nil then
            local d, err = Pdf.open(path)
            if not d then error({ msg = "Can't read " .. (path:match("([^/]+)$") or path) .. ": " .. tostring(err) }) end
            docs[path] = d
        end
        return docs[path]
    end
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

    local outline, item_first, item_pages = {}, {}, {}
    local page_w, page_h
    local ok, err = pcall(function()
        for i, it in ipairs(opts.items) do
            if opts.progress and opts.progress(i, #opts.items, it.title) == false then error({ msg = "stopped" }) end
            local doc = open(it.path)
            local pages = doc:pages()
            if #pages == 0 then error({ msg = "'" .. it.title .. "' has no pages." }) end
            local start = w:pageCount() + 1
            for _, page in ipairs(pages) do
                if not page_w then page_w, page_h = box_size(doc, page) end
                w:copyPage(doc, page)
            end
            item_first[i] = w:pageObject(start)
            item_pages[i] = { start = start, count = #pages }
            table.insert(outline, { title = it.title, page = start })
            -- Close files we won't need again (keeps open files few on big setlists).
            local again = false
            for j = i + 1, #opts.items do
                if opts.items[j].path == it.path then again = true; break end
            end
            if not again then doc:close(); docs[it.path] = false end
        end
    end)
    for _, d in pairs(docs) do if d then d:close() end end
    if not ok then
        w:abort()
        return nil, type(err) == "table" and err.msg or tostring(err)
    end

    local pw, ph = page_w or M.DEFAULT_W, page_h or M.DEFAULT_H
    local name = Core.trim(opts.title)
    local front = 0
    local front_outline = {}
    local ok2, err2 = pcall(function()
        if opts.include_title then
            front = front + 1
            w:addPage(Pdf.Dict{
                MediaBox = Pdf.Arr{ 0, 0, pw, ph },
                Resources = Pdf.Dict{ Font = font_dict() },
            }, Core.title_page(winansi(name), winansi(Core.piece_count(#opts.items)), pw, ph), front)
        end
        if opts.include_index then
            local titles = {}
            for i, it in ipairs(opts.items) do titles[i] = winansi(it.title) end
            local cpages = Core.contents_pages(winansi(name), titles, pw, ph)
            if #cpages > 0 then table.insert(front_outline, { title = "Index", page = front + 1 }) end
            for _, cp in ipairs(cpages) do
                local annots = Pdf.Arr()
                for _, l in ipairs(cp.links) do
                    annots[#annots + 1] = w:addObject(Pdf.Dict{
                        Type = Pdf.Name("Annot"), Subtype = Pdf.Name("Link"),
                        Rect = Pdf.Arr{ l.rect[1], l.rect[2], l.rect[3], l.rect[4] },
                        Border = Pdf.Arr{ 0, 0, 0 },
                        Dest = Pdf.Arr{ Pdf.ownRef(item_first[l.entry]), Pdf.Name("Fit") },
                    })
                end
                front = front + 1
                w:addPage(Pdf.Dict{
                    MediaBox = Pdf.Arr{ 0, 0, pw, ph },
                    Resources = Pdf.Dict{ Font = font_dict() },
                    Annots = #annots > 0 and annots or nil,
                }, cp.content, front)
            end
        end
    end)
    if not ok2 then
        w:abort()
        return nil, tostring(err2)
    end

    for _, o in ipairs(outline) do
        o.page = o.page + front
        table.insert(front_outline, o)
    end
    local info = { Title = name, Producer = "Band Raw PDF Merger" }
    if opts.json_encode then
        local pieces = {}
        for i, it in ipairs(opts.items) do
            pieces[i] = { title = it.title, file = (it.path:match("([^/]+)$") or it.path),
                          size = tonumber(it.size), first = item_pages[i].start + front,
                          pages = item_pages[i].count }
        end
        local okj, text = pcall(opts.json_encode, { v = 1, made_by = "Band Raw PDF Merger",
                                                    setlist = name, pieces = pieces })
        if okj and type(text) == "string" then info.JBSimplePieces = text end
    end
    local fin, ferr = w:finish{ outline = front_outline, info = info }
    if not fin then return nil, ferr end
    return { pages = w:pageCount(), pieces = #opts.items }
end

return M
