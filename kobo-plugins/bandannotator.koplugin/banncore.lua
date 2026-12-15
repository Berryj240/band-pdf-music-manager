--[[--
Band PDF Annotator: pure helpers (no KOReader modules), so they can be tested with
plain LuaJIT. (From JBs PDF Annotator 1.6.1.)

Annotations use the same shapes as the website editor's annotation files, so they can
be sent to the server later without converting:
    {t="path", id=.., w=3, pts={{x,y},...}}               pen stroke
    {t="line", id=.., w=3, a={x,y}, b={x,y}, arrow=bool}  straight line / arrow
Coordinates are PDF points on the page as displayed (rotation applied, origin
top-left) - the same as KOReader's page coordinates at zoom 1.
]]

local Core = {}

-- Thin / Medium / Thick. Pen widths in PDF points (one step finer than the website's
-- 1.5 / 3 / 5, which look heavy on a Kobo). Eraser radius in screen units
-- (Screen:scaleBySize), so it stays finger-sized whatever the zoom.
Core.PEN_SIZES = { 0.75, 1.5, 3 }
Core.ERASER_SIZES = { 7, 13, 22 }
Core.DEFAULT_SIZE = 2               -- index into PEN_SIZES / ERASER_SIZES

-- Zoom while drawing: from the page-fit zoom up to this many times it.
Core.MAX_ZOOM_FACTOR = 5

--- New zoom after a pinch/spread, kept between fit and fit * MAX_ZOOM_FACTOR.
-- Returns nil when the change is too small to bother re-rendering.
function Core.pinchZoom(current, start_span, end_span, fit)
    if not (current and start_span and end_span and fit) or start_span <= 0 or end_span <= 0 then
        return nil
    end
    local z = current * end_span / start_span
    if z < fit then z = fit end
    if z > fit * Core.MAX_ZOOM_FACTOR then z = fit * Core.MAX_ZOOM_FACTOR end
    if math.abs(z - current) / current < 0.03 then return nil end
    return z
end

---------------------------------------------------------------------------
-- Which piece is this page?
---------------------------------------------------------------------------

--- Decode the piece list Band Sync Tool puts in each setlist PDF it builds (/BandPieces, JSON):
-- { v, made_by, ensemble = {id, name}, setlist, folder, part, pieces = {
--     {title, file, folder, size, hash, first, pages} | {title, missing, first, pages} } }
-- `folder` of a piece = the part folder its music came from (another one for a part that
-- also includes other folders' music), so annotations follow the music file itself.
-- Returns the map table, or nil if missing / unreadable.
function Core.decodePieceMap(raw, json_decode)
    if type(raw) ~= "string" or raw == "" or not json_decode then return nil end
    local ok, map = pcall(json_decode, raw)
    if not ok or type(map) ~= "table" or type(map.pieces) ~= "table" then return nil end
    return map
end

--- An ensemble id as the website makes them (letters, digits, - and _).
function Core.validEnsemble(id)
    return type(id) == "string" and #id > 0 and #id <= 80 and id:find("[^%w_%-\128-\255]") == nil
end

--- The ensemble id a piece map belongs to, or nil if it hasn't got a usable one.
function Core.mapEnsemble(map)
    local e = type(map) == "table" and map.ensemble or nil
    local id = type(e) == "table" and e.id or nil
    if Core.validEnsemble(id) then return id end
    return nil
end

--- 1.6.0: annotations kept by PDF file name ("named"). Key = "n|" + the file name in
-- small letters, so the same PDF shares its annotations wherever it is: in every setlist
-- Band Raw PDF Merger (or JBs Raw PDF Merger) makes with it, and opened on its own. Renaming a PDF
-- unlinks its annotations (renaming it back brings them back). Never synced.
function Core.namedKey(file)
    local base = (type(file) == "string" and file:match("([^/\\]+)$")) or tostring(file)
    return "n|" .. base:lower()
end

--- A named location: page `page` of the PDF called `file` (size = its bytes now).
function Core.namedLoc(file, page, size, title)
    local base = (type(file) == "string" and file:match("([^/\\]+)$")) or tostring(file)
    return { kind = "named", key = Core.namedKey(base), page = page, file = base,
             title = title or base:gsub("%.[Pp][Dd][Ff]$", ""), size = tonumber(size) }
end

--- Decode a merged setlist's piece list (/JBSimplePieces, JSON; written by Band Raw PDF Merger
-- and JBs Raw PDF Merger alike).
function Core.decodeNamedMap(raw, json_decode)
    local map = Core.decodePieceMap(raw, json_decode)
    if not map then return nil end
    local pieces = {}
    for _, p in ipairs(map.pieces) do
        if type(p) == "table" and type(p.file) == "string" and p.file ~= "" and tonumber(p.first) then
            pieces[#pieces + 1] = p
        end
    end
    if #pieces == 0 then return nil end
    map.pieces = pieces
    return map
end

--- Where a page of a merged setlist keeps its annotations: the
-- piece's file name, or "none" on the title and index pages.
function Core.resolveNamed(map, page)
    for _, p in ipairs(map.pieces) do
        local first, n = tonumber(p.first), tonumber(p.pages) or 1
        if page >= first and page < first + n then
            return Core.namedLoc(p.file, page - first + 1, p.size, type(p.title) == "string" and p.title or nil)
        end
    end
    return { kind = "none", reason = "front" }
end

--- Has this named record been annotated on a file of another size? (1.6.0)
function Core.namedChanged(record, size)
    return size ~= nil and record.size ~= nil and record.size ~= size and Core.annotationCount(record) > 0
end

--[[--
Where a page's annotations are kept.
Returns a table with `kind`:
  "piece"   a piece of an ensemble's music: in a setlist Band Sync Tool built (from its
            piece list), or a piece opened on its own from Band Sync Tool's library.
            key = ensemble + folder + exact source file, page = page inside that piece.
            Annotations show wherever that file is, and sync with the website for the player.
            Also: ensemble (id), folder, file, title, size, hash (the music's fingerprint).
  "local"   a PDF with no piece list: see Editor:locate (kept by file name, "named", or
            with that PDF only), never synced. page = page in the file.
  "named"   annotations kept by file name on this device (Core.namedLoc / Core.resolveNamed),
            never synced.
  "none"    nothing can be annotated here; `reason` = "contents" (title or index page),
            "front" (a merged setlist's title or index page) or "missing" (stand-in page for
            a piece that isn't in this part's music).
]]
function Core.resolvePage(filename, page, map)
    local base = (type(filename) == "string" and filename:match("([^/\\]+)$")) or tostring(filename)
    local ensemble = Core.mapEnsemble(map)
    if map and ensemble then
        for _, p in ipairs(map.pieces) do
            local first, n = tonumber(p.first), tonumber(p.pages) or 1
            if first and page >= first and page < first + n then
                if p.divider == true then
                    return { kind = "none", reason = "contents", title = p.title }
                end
                if p.missing or type(p.file) ~= "string" or type(p.folder) ~= "string" then
                    return { kind = "none", reason = "missing", title = p.title }
                end
                return {
                    kind = "piece",
                    key = "piece|" .. ensemble .. "|" .. p.folder .. "|" .. p.file,
                    page = page - first + 1,
                    folder = p.folder, file = p.file, title = p.title,
                    size = p.size, hash = p.hash, ensemble = ensemble,
                }
            end
        end
        return { kind = "none", reason = "contents" }
    end
    return { kind = "local", key = "local", page = page, file = base }
end

--- A piece opened on its own from Band Sync Tool's library. info = {ensemble, folder, file,
-- size, hash} (BandSync:libraryPiece), page = page in the file.
function Core.libraryLoc(info, page)
    if type(info) ~= "table" or not Core.validEnsemble(info.ensemble) or type(info.folder) ~= "string"
            or type(info.file) ~= "string" then
        return nil
    end
    return {
        kind = "piece", key = "piece|" .. info.ensemble .. "|" .. info.folder .. "|" .. info.file,
        page = page, folder = info.folder, file = info.file,
        title = info.title or info.file:gsub("%.[Pp][Dd][Ff]$", ""),
        size = info.size, hash = info.hash, ensemble = info.ensemble,
    }
end

--- A file name for a storage key: readable start + short hash for uniqueness.
function Core.storageName(key, hash_fn)
    local readable = key:gsub("[^%w%-_ ]", "_"):gsub("_+", "_"):sub(1, 120)
    local h = hash_fn and hash_fn(key) or Core.simpleHash(key)
    return readable .. "_" .. h:sub(1, 10) .. ".lua"
end

--- Small string hash as hex (two 31-multiplier hashes), used when no md5 is available.
function Core.simpleHash(s)
    local h1, h2 = 7, 1
    for i = 1, #s do
        local c = s:byte(i)
        h1 = (h1 * 31 + c) % 4294967291
        h2 = (h2 * 131 + c) % 2147483647
    end
    return string.format("%08x%08x", h1, h2)
end

---------------------------------------------------------------------------
-- Annotations
---------------------------------------------------------------------------

-- Annotation ids must be unique across a player's devices: time + counter + a random part
-- (seeded once from the clock, so two Kobos don't share a sequence).
local id_counter = 0
local seeded = false
function Core.newId(now)
    if not seeded then
        seeded = true
        math.randomseed(os.time() + math.floor((os.clock() * 1e6) % 1e6))
    end
    id_counter = id_counter + 1
    return string.format("kobo-%d-%d-%06x%06x", now or os.time(), id_counter,
        math.random(0, 0xFFFFFF), math.random(0, 0xFFFFFF))
end

local function round2(v) return math.floor(v * 100 + 0.5) / 100 end
Core.round2 = round2

--- Arrow head strokes for a line, as the server draws them.
function Core.arrowHead(a, b, w)
    local ang = math.atan2(b[2] - a[2], b[1] - a[1])
    local head = 10 + 2 * w
    local d = math.rad(28)
    return {
        { b[1] - head * math.cos(ang - d), b[2] - head * math.sin(ang - d) },
        { b[1] - head * math.cos(ang + d), b[2] - head * math.sin(ang + d) },
    }
end

--- Polylines that make up an annotation (page coordinates).
function Core.opPolylines(op)
    if op.t == "path" then
        return { op.pts }
    elseif op.t == "line" then
        local lines = { { op.a, op.b } }
        if op.arrow then
            for _, h in ipairs(Core.arrowHead(op.a, op.b, op.w)) do
                lines[#lines + 1] = { op.b, h }
            end
        end
        return lines
    end
    return {}
end

local function distToSegment(px, py, ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    local len2 = dx * dx + dy * dy
    local t = 0
    if len2 > 0 then
        t = ((px - ax) * dx + (py - ay) * dy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local cx, cy = ax + t * dx, ay + t * dy
    return math.sqrt((px - cx) ^ 2 + (py - cy) ^ 2)
end
Core.distToSegment = distToSegment

--- Does point (x, y) touch the annotation, within `radius` (page points)?
-- measure(op) gives a text annotation's width in page points (optional).
function Core.opHit(op, x, y, radius, measure)
    if op.t == "text" then
        local b = Core.textBounds(op, measure)
        return x >= b.x - radius and x <= b.x + b.w + radius and y >= b.y - radius and y <= b.y + b.h + radius
    end
    local reach = radius + (op.w or 3) / 2
    for _, line in ipairs(Core.opPolylines(op)) do
        if #line == 1 then
            if distToSegment(x, y, line[1][1], line[1][2], line[1][1], line[1][2]) <= reach then return true end
        end
        for i = 2, #line do
            if distToSegment(x, y, line[i - 1][1], line[i - 1][2], line[i][1], line[i][2]) <= reach then
                return true
            end
        end
    end
    return false
end

--- Drop points closer than `min_gap` to the previous kept one (keeps first and last).
function Core.simplify(pts, min_gap)
    if #pts <= 2 then return pts end
    local out = { pts[1] }
    for i = 2, #pts - 1 do
        local last = out[#out]
        if (pts[i][1] - last[1]) ^ 2 + (pts[i][2] - last[2]) ^ 2 >= min_gap * min_gap then
            out[#out + 1] = pts[i]
        end
    end
    out[#out + 1] = pts[#pts]
    return out
end

---------------------------------------------------------------------------
-- Records: a player's annotations on one piece, as last seen from the server plus
-- what this Kobo hasn't sent yet.
--   { format = 3, key, player, kind = "piece"|"local"|"named", ensemble, folder, file, title,
--     size, hash,                     -- music fingerprint when annotating started here
--     server  = { pages = {["1"] = {op..}}, removed = {[id] = time}, size, hash, updated },
--     pending = { add = {["1"] = {op..}}, remove = {[id] = true}, ack = {size, hash} | nil,
--                 shared = {[id] = true} | nil } }
-- What's shown = server ops not pending removal + pending adds.
-- pending.shared: kept from JBs PDF Annotator (annotations handed to a phone in a QR code); unused
-- here for now, as there is no phone annotating yet.
---------------------------------------------------------------------------

--- Where a record is kept: "e|<player>|<ensemble id>|<folder>|<file>" for music,
-- the key itself for annotations by file name, "local" for annotations kept with one PDF.
function Core.recordKey(player, loc)
    if loc.kind == "piece" then
        return "e|" .. player .. "|" .. loc.ensemble .. "|" .. loc.folder .. "|" .. loc.file
    end
    if loc.kind == "named" then return loc.key end   -- by file name, not by player
    return "local"   -- kept in the PDF's own .sdr settings, not by player
end

function Core.newRecord(key, player, loc)
    return {
        format = 3, key = key, player = player, kind = loc.kind,
        folder = loc.folder, file = loc.file, title = loc.title, ensemble = loc.ensemble,
        size = loc.size, hash = loc.hash,
        server = { pages = {}, removed = {} },
        pending = { add = {}, remove = {} },
    }
end

--- Make sure an older/partial record has every table we use.
function Core.normalise(record)
    record.server = record.server or {}
    record.server.pages = record.server.pages or {}
    record.server.removed = record.server.removed or {}
    record.pending = record.pending or {}
    record.pending.add = record.pending.add or {}
    record.pending.remove = record.pending.remove or {}
    return record
end

local function pageKey(page) return tostring(math.floor(tonumber(page) or 1)) end

--- Ops shown on a page (server ops not pending removal, then this Kobo's new ones).
function Core.mergedOps(record, page)
    local key = pageKey(page)
    local out = {}
    for _, op in ipairs(record.server.pages[key] or {}) do
        if not record.pending.remove[op.id] then out[#out + 1] = op end
    end
    for _, op in ipairs(record.pending.add[key] or {}) do
        if not record.server.removed[op.id] then out[#out + 1] = op end
    end
    return out
end

function Core.annotationCount(record)
    local n = 0
    local pages = {}
    for k in pairs(record.server.pages) do pages[k] = true end
    for k in pairs(record.pending.add) do pages[k] = true end
    for k in pairs(pages) do n = n + #Core.mergedOps(record, k) end
    return n
end

function Core.addOp(record, page, op, at)
    local key = pageKey(page)
    record.pending.remove[op.id] = nil   -- put back (undo / redo) after a QR code had it
    local list = record.pending.add[key] or {}
    record.pending.add[key] = list
    if at and at >= 1 and at <= #list + 1 then table.insert(list, at, op) else list[#list + 1] = op end
end

--- Remove a shown annotation. Returns an undo token, or nil if it wasn't there.
function Core.removeOp(record, page, id)
    local key = pageKey(page)
    local list = record.pending.add[key]
    if list then
        for i, op in ipairs(list) do
            if op.id == id then
                table.remove(list, i)
                if #list == 0 then record.pending.add[key] = nil end
                -- A QR code may have taken it to the website already: rub it out there too.
                if record.pending.shared and record.pending.shared[id] then record.pending.remove[id] = true end
                return { where = "pending", page = key, op = op, at = i }
            end
        end
    end
    for _, op in ipairs(record.server.pages[key] or {}) do
        if op.id == id and not record.pending.remove[id] then
            record.pending.remove[id] = true
            return { where = "server", page = key, op = op }
        end
    end
    return nil
end

function Core.restoreOp(record, token)
    if token.where == "pending" then
        Core.addOp(record, token.page, token.op, token.at)
    else
        record.pending.remove[token.op.id] = nil
    end
end

function Core.hasPending(record)
    return next(record.pending.add) ~= nil or next(record.pending.remove) ~= nil or record.pending.ack ~= nil
end

--- What to send for this record: { num, file, add, remove, size, hash, ack, ensemble }.
function Core.pushItem(record)
    local remove = {}
    for id in pairs(record.pending.remove) do remove[#remove + 1] = id end
    table.sort(remove)
    local item = { num = record.folder, file = record.file, add = {}, remove = remove,
                   size = record.size, hash = record.hash, ensemble = record.ensemble }
    for k, ops in pairs(record.pending.add) do
        if #ops > 0 then item.add[k] = ops end
    end
    if record.pending.ack then
        item.size, item.hash, item.ack = record.pending.ack.size, record.pending.ack.hash, true
    end
    -- (1.2.3) the music these annotations were made on, so the website can find it if it has been renamed
    -- since (same contents, new name); only used for that
    item.music_hash = record.hash or (record.server and record.server.hash) or nil
    return item
end

--- A copy of something decoded from the website's JSON with JSON nulls dropped: KOReader's JSON
-- turns null into a function value, which can't be saved in a settings file (the record's file
-- would then fail to load). Strings, numbers, booleans and tables only.
function Core.clean(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" then return v end
    if t ~= "table" or depth > 12 then return nil end
    local out = {}
    for k, x in pairs(v) do
        if type(k) == "string" or type(k) == "number" then out[k] = Core.clean(x, depth + 1) end
    end
    return out
end

local function copyServer(server)
    return {
        pages = server.pages or {}, removed = server.removed or {},
        size = server.size, hash = server.hash, updated = server.updated,
    }
end

--- Forget QR-code notes for annotations that are no longer waiting to be sent.
local function pruneShared(record)
    local shared = record.pending.shared
    if not shared then return end
    local waiting = {}
    for _, ops in pairs(record.pending.add) do
        for _, op in ipairs(ops) do waiting[op.id] = true end
    end
    for id in pairs(shared) do
        if not waiting[id] then shared[id] = nil end
    end
    if next(shared) == nil then record.pending.shared = nil end
end

--- After a "Annotate on your phone" QR code carried these unsent annotations (ids = {[id] = true}).
-- Returns how many of the record's annotations were noted.
function Core.noteShared(record, ids)
    local n = 0
    for _, ops in pairs(record.pending.add) do
        for _, op in ipairs(ops) do
            if ids[op.id] then
                record.pending.shared = record.pending.shared or {}
                record.pending.shared[op.id] = true
                n = n + 1
            end
        end
    end
    return n
end

--- Drop pending adds the server says were deleted (on another device).
local function pruneRemoved(record)
    for k, ops in pairs(record.pending.add) do
        local keep = {}
        for _, op in ipairs(ops) do
            if not record.server.removed[op.id] then keep[#keep + 1] = op end
        end
        record.pending.add[k] = (#keep > 0) and keep or nil
    end
end

--- After a successful push of `item`: take the server's copy, forget what was sent.
function Core.afterPush(record, item, server)
    record.server = copyServer(server)
    local sent = {}
    for _, ops in pairs(item.add or {}) do
        for _, op in ipairs(ops) do sent[op.id] = true end
    end
    for k, ops in pairs(record.pending.add) do
        local keep = {}
        for _, op in ipairs(ops) do
            if not sent[op.id] then keep[#keep + 1] = op end
        end
        record.pending.add[k] = (#keep > 0) and keep or nil
    end
    for _, id in ipairs(item.remove or {}) do record.pending.remove[id] = nil end
    if item.ack then record.pending.ack = nil end
    pruneRemoved(record)
    pruneShared(record)
end

--- A newer server copy arrived (pull).
function Core.applyPull(record, server)
    record.server = copyServer(server)
    pruneRemoved(record)
    for id in pairs(record.pending.remove) do
        local still = false
        for _, ops in pairs(record.server.pages) do
            for _, op in ipairs(ops) do if op.id == id then still = true end end
        end
        if not still then record.pending.remove[id] = nil end   -- already gone
    end
    pruneShared(record)
end

--- The music fingerprint the player's annotations were made against (or checked against).
function Core.annotatedHash(record)
    if record.pending.ack then return record.pending.ack.hash end
    return record.server.hash or record.hash
end

--- Has the music changed since this player annotated it (and are there annotations)?
function Core.musicChanged(record, current_hash)
    local annotated = Core.annotatedHash(record)
    return current_hash ~= nil and annotated ~= nil and annotated ~= current_hash and Core.annotationCount(record) > 0
end

--- Text annotation size in page points: width via measure(op) (or a rough guess), height from lines.
function Core.textBounds(op, measure)
    local lines = {}
    for line in (op.text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    local w = measure and measure(op) or 0
    if w <= 0 then
        for _, l in ipairs(lines) do w = math.max(w, #l * op.size * 0.6) end
    end
    return { x = op.x, y = op.y, w = math.max(10, w), h = #lines * op.size * 1.2 }
end

---------------------------------------------------------------------------
-- Drawing maths (screen pixels)
---------------------------------------------------------------------------

--- Half-widths of a filled disc of radius r, one per row from -r to r.
local disc_cache = {}
function Core.discSpans(r)
    r = math.max(0, math.floor(r + 0.5))
    if disc_cache[r] then return disc_cache[r] end
    local spans = {}
    for dy = -r, r do
        spans[#spans + 1] = { dy, math.floor(math.sqrt(math.max(0, r * r - dy * dy)) + 0.5) }
    end
    disc_cache[r] = spans
    return spans
end

--- Centres to stamp a round brush along a segment, spaced so the stroke is solid.
-- Does not include the start point (the previous segment stamped it).
function Core.stampPoints(x1, y1, x2, y2, r)
    local dx, dy = x2 - x1, y2 - y1
    local len = math.sqrt(dx * dx + dy * dy)
    local step = math.max(1, r * 0.5)
    local n = math.max(1, math.ceil(len / step))
    local out = {}
    for i = 1, n do
        out[i] = { x1 + dx * i / n, y1 + dy * i / n }
    end
    return out
end

return Core
