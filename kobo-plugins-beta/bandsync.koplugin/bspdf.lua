--[[--
Band Sync Tool: a small PDF reader and writer in plain Lua (a copy of Band Raw PDF Merger's
brmpdf, first written for JBs Offline Personal Setlist Builder; this copy has its own module
name, so the plugins never depend on each other).

KOReader's MuPDF build can open and draw PDFs but has no way to copy pages from
one PDF into another, so this module does it itself: it reads the cross-reference
table of each source PDF, finds the pages of a piece, and copies those page
objects and everything they use (fonts, images, drawing instructions) byte for
byte into a new PDF. Nothing is redrawn, so the music stays exactly as sharp as
the original.

Only `ffi` is needed (for zlib, used to read compressed cross-reference and
object streams). Everything else is plain Lua, so it can be tested on a PC with
LuaJIT.

Reading:   local doc = Pdf.open(path)     -> doc or nil, err
           doc:pages()                     -> { {ref=, dict=, inherited=}, ... }
           doc:info(key)                   -> text (UTF-8) or nil
           doc:close()
Writing:   local w = Pdf.writer(path)      (writes to path .. ".part", renamed by finish)
           w:copyPage(doc, page)           -> new page number in the output
           w:addPage(dict, content)        -> our own page (contents page)
           w:finish{ info=, outline=, page_mode= } -> true or nil, err
]]

local ffi = require("ffi")

local M = {}

---------------------------------------------------------------------------
-- Values
---------------------------------------------------------------------------

local NameMT, StrMT, RefMT, ArrMT, DictMT = {}, {}, {}, {}, {}
local NULL = setmetatable({}, { __tostring = function() return "null" end })
M.NULL = NULL

local function Name(s) return setmetatable({ s }, NameMT) end
local function RawStr(s) return setmetatable({ s }, StrMT) end
local function Ref(n, g) return setmetatable({ num = n, gen = g or 0 }, RefMT) end
local function Arr(t) return setmetatable(t or {}, ArrMT) end
local function Dict(t) return setmetatable(t or {}, DictMT) end
M.Name, M.Ref, M.Arr, M.Dict = Name, Ref, Arr, Dict

local function isName(v, s) return getmetatable(v) == NameMT and (s == nil or v[1] == s) end
local function isStr(v) return getmetatable(v) == StrMT end
local function isRef(v) return getmetatable(v) == RefMT end
local function isArr(v) return getmetatable(v) == ArrMT end
local function isDict(v) return getmetatable(v) == DictMT end
M.isName, M.isStr, M.isRef, M.isArr, M.isDict = isName, isStr, isRef, isArr, isDict

---------------------------------------------------------------------------
-- Text strings
---------------------------------------------------------------------------

local function utf8char(cp)
    if cp < 0x80 then return string.char(cp) end
    if cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    end
    if cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(0xF0 + math.floor(cp / 0x40000), 0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
end

--- UTF-8 -> list of code points (bad bytes become U+FFFD).
local function codepoints(s)
    local out, i, n = {}, 1, #s
    while i <= n do
        local c = s:byte(i)
        local cp, len
        if c < 0x80 then cp, len = c, 1
        elseif c >= 0xF0 and c < 0xF8 then cp, len = c - 0xF0, 4
        elseif c >= 0xE0 then cp, len = c - 0xE0, 3
        elseif c >= 0xC0 then cp, len = c - 0xC0, 2
        else cp, len = 0xFFFD, 1 end
        if len > 1 then
            for k = 1, len - 1 do
                local b = s:byte(i + k)
                if not b or b < 0x80 or b > 0xBF then cp, len = 0xFFFD, k; break end
                cp = cp * 0x40 + (b - 0x80)
            end
        end
        out[#out + 1] = cp
        i = i + len
    end
    return out
end
M.codepoints = codepoints

-- PDFDocEncoding bytes 0x80-0xA0 that differ from Latin-1.
local PDFDOC = {
    [0x80] = 0x2022, [0x81] = 0x2020, [0x82] = 0x2021, [0x83] = 0x2026, [0x84] = 0x2014,
    [0x85] = 0x2013, [0x86] = 0x0192, [0x87] = 0x2044, [0x88] = 0x2039, [0x89] = 0x203A,
    [0x8A] = 0x2212, [0x8B] = 0x2030, [0x8C] = 0x201E, [0x8D] = 0x201C, [0x8E] = 0x201D,
    [0x8F] = 0x2018, [0x90] = 0x2019, [0x91] = 0x201A, [0x92] = 0x2122, [0x93] = 0xFB01,
    [0x94] = 0xFB02, [0x95] = 0x0141, [0x96] = 0x0152, [0x97] = 0x0160, [0x98] = 0x0178,
    [0x99] = 0x017D, [0x9A] = 0x0131, [0x9B] = 0x0142, [0x9C] = 0x0153, [0x9D] = 0x0161,
    [0x9E] = 0x017E, [0xA0] = 0x20AC,
}

--- The bytes of a PDF string token (literal "(...)" or hex "<...>").
function M.stringBytes(raw)
    if raw:sub(1, 1) == "<" then
        local hex = raw:sub(2, -2):gsub("[^%x]", "")
        if #hex % 2 == 1 then hex = hex .. "0" end
        return (hex:gsub("%x%x", function(h) return string.char(tonumber(h, 16)) end))
    end
    local s, out, i, n = raw:sub(2, -2), {}, 1, #raw - 2
    local esc = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ["("] = "(", [")"] = ")", ["\\"] = "\\" }
    while i <= n do
        local c = s:sub(i, i)
        if c == "\\" then
            local d = s:sub(i + 1, i + 1)
            if esc[d] then
                out[#out + 1] = esc[d]; i = i + 2
            elseif d:match("[0-7]") then
                local oct = s:match("^[0-7][0-7]?[0-7]?", i + 1)
                out[#out + 1] = string.char(tonumber(oct, 8) % 256); i = i + 1 + #oct
            elseif d == "\r" then
                i = i + 2
                if s:sub(i, i) == "\n" then i = i + 1 end
            elseif d == "\n" then
                i = i + 2
            else
                out[#out + 1] = d; i = i + 2
            end
        elseif c == "\r" then
            -- An unescaped end of line in a string is read as a single \n.
            out[#out + 1] = "\n"; i = i + 1
            if s:sub(i, i) == "\n" then i = i + 1 end
        else
            out[#out + 1] = c; i = i + 1
        end
    end
    return table.concat(out)
end

--- A PDF text string (UTF-16 with a byte order mark, UTF-8 with one, or
-- PDFDocEncoding) as UTF-8.
function M.textToUtf8(bytes)
    if bytes:sub(1, 2) == "\254\255" or bytes:sub(1, 2) == "\255\254" then
        local be = bytes:sub(1, 1) == "\254"
        local out, i = {}, 3
        while i + 1 <= #bytes do
            local a, b = bytes:byte(i, i + 1)
            local u = be and (a * 256 + b) or (b * 256 + a)
            i = i + 2
            if u >= 0xD800 and u <= 0xDBFF and i + 1 <= #bytes then
                local c, d = bytes:byte(i, i + 1)
                local lo = be and (c * 256 + d) or (d * 256 + c)
                if lo >= 0xDC00 and lo <= 0xDFFF then
                    u = 0x10000 + (u - 0xD800) * 0x400 + (lo - 0xDC00)
                    i = i + 2
                end
            end
            out[#out + 1] = utf8char(u)
        end
        return table.concat(out)
    end
    if bytes:sub(1, 3) == "\239\187\191" then return bytes:sub(4) end
    return (bytes:gsub("[\128-\255]", function(ch)
        local b = ch:byte()
        return utf8char(PDFDOC[b] or b)
    end))
end

--- A new PDF string holding UTF-8 text: plain ASCII as a literal, anything else as
-- UTF-16 (so every reader shows it, e.g. in the bookmarks).
function M.textString(text)
    text = tostring(text or "")
    if not text:find("[\128-\255]") then
        return RawStr("(" .. text:gsub("[\\()]", "\\%0"):gsub("\r", "\\r"):gsub("\n", "\\n") .. ")")
    end
    local hex = { "<FEFF" }
    for _, cp in ipairs(codepoints(text)) do
        if cp >= 0x10000 then
            cp = cp - 0x10000
            hex[#hex + 1] = string.format("%04X%04X", 0xD800 + math.floor(cp / 0x400), 0xDC00 + cp % 0x400)
        else
            hex[#hex + 1] = string.format("%04X", cp)
        end
    end
    hex[#hex + 1] = ">"
    return RawStr(table.concat(hex))
end

--- A literal string of raw bytes (for text drawn on a page in WinAnsi).
function M.byteString(bytes)
    return RawStr("(" .. bytes:gsub("[\\()]", "\\%0"):gsub("\r", "\\r"):gsub("\n", "\\n") .. ")")
end

---------------------------------------------------------------------------
-- Parsing
---------------------------------------------------------------------------

local EOF = {} -- thrown when the text being parsed stops early (read more and retry)

local WS = { [0] = true, [9] = true, [10] = true, [12] = true, [13] = true, [32] = true }
local DELIM = { [40] = true, [41] = true, [60] = true, [62] = true, [91] = true, [93] = true,
                [123] = true, [125] = true, [47] = true, [37] = true }

local function skipWS(s, p)
    local n = #s
    while p <= n do
        local c = s:byte(p)
        if WS[c] then
            p = p + 1
        elseif c == 37 then -- % comment
            local e = s:find("[\r\n]", p)
            if not e then return n + 1 end
            p = e
        else
            return p
        end
    end
    return p
end

local function regularEnd(s, p)
    local n = #s
    while p <= n do
        local c = s:byte(p)
        if WS[c] or DELIM[c] then return p end
        p = p + 1
    end
    return p -- ran into the end; the caller decides whether that's EOF
end

local parseValue

local function parseLiteral(s, p)
    -- p at "("; find the matching ")" (nested pairs, backslash escapes).
    local depth, i, n = 1, p + 1, #s
    while i <= n do
        local c = s:byte(i)
        if c == 92 then
            i = i + 2
        else
            if c == 40 then depth = depth + 1
            elseif c == 41 then
                depth = depth - 1
                if depth == 0 then return RawStr(s:sub(p, i)), i + 1 end
            end
            i = i + 1
        end
    end
    error(EOF)
end

--- Read one value starting at p. Returns value, next position.
-- Keywords other than true/false/null come back as { kw = "word" }.
parseValue = function(s, p)
    p = skipWS(s, p)
    local n = #s
    if p > n then error(EOF) end
    local c = s:byte(p)
    if c == 47 then -- /Name
        local e = regularEnd(s, p + 1)
        if e > n then error(EOF) end
        return Name(s:sub(p + 1, e - 1)), e
    elseif c == 60 then
        if s:byte(p + 1) == 60 then -- << dict >>
            local d = Dict()
            p = p + 2
            while true do
                p = skipWS(s, p)
                if p > n then error(EOF) end
                if s:byte(p) == 62 then
                    if p + 1 > n then error(EOF) end
                    return d, p + 2
                end
                local key
                key, p = parseValue(s, p)
                if not isName(key) then error("bad dictionary key") end
                local val
                val, p = parseValue(s, p)
                if type(val) == "table" and val.kw then error("bad dictionary value") end
                if val ~= NULL then d[key[1]] = val end
            end
        end
        local e = s:find(">", p, true) -- <hex string>
        if not e then error(EOF) end
        return RawStr(s:sub(p, e)), e + 1
    elseif c == 91 then -- [ array ]
        local a = Arr()
        p = p + 1
        while true do
            p = skipWS(s, p)
            if p > n then error(EOF) end
            if s:byte(p) == 93 then return a, p + 1 end
            local val
            val, p = parseValue(s, p)
            if type(val) == "table" and val.kw then error("bad array value") end
            a[#a + 1] = val
        end
    elseif c == 40 then
        return parseLiteral(s, p)
    elseif c == 62 or c == 93 or c == 41 or c == 123 or c == 125 then
        error("unexpected '" .. string.char(c) .. "'")
    end
    local e = regularEnd(s, p)
    if e > n then error(EOF) end
    local tok = s:sub(p, e - 1)
    local num = tonumber(tok)
    if num and tok:match("^[%+%-]?%d*%.?%d*$") then
        -- "n g R" is a reference.
        if tok:match("^%d+$") then
            local p2 = skipWS(s, e)
            if p2 > n then error(EOF) end
            local e2 = regularEnd(s, p2)
            local tok2 = s:sub(p2, e2 - 1)
            if tok2:match("^%d+$") then
                local p3 = skipWS(s, e2)
                if p3 > n then error(EOF) end
                if s:sub(p3, p3) == "R" and (p3 == n or WS[s:byte(p3 + 1)] or DELIM[s:byte(p3 + 1)]) then
                    return Ref(num, tonumber(tok2)), p3 + 1
                end
            end
        end
        return num, e
    end
    if tok == "true" then return true, e end
    if tok == "false" then return false, e end
    if tok == "null" then return NULL, e end
    return { kw = tok }, e
end

--- Parse a value from a whole string (for tests and object streams).
function M.parse(s, p)
    local ok, v, np = pcall(parseValue, s, p or 1)
    if not ok then return nil, v == EOF and "unexpected end" or tostring(v) end
    return v, np
end

---------------------------------------------------------------------------
-- zlib
---------------------------------------------------------------------------

local libz
local function zlib()
    if libz ~= nil then return libz end
    pcall(ffi.cdef, [[
        int uncompress(unsigned char *, unsigned long *, const unsigned char *, unsigned long);
    ]])
    local ok, lib = pcall(function() return ffi.loadlib("z", 1) end)
    if not ok or not lib then ok, lib = pcall(ffi.load, "z") end
    if not ok or not lib then ok, lib = pcall(ffi.load, "libz.so.1") end
    libz = ok and lib or false
    return libz
end

function M.inflate(data)
    local z = zlib()
    if not z then return nil, "zlib is not available" end
    local cap = math.max(4096, #data * 4)
    for _ = 1, 12 do
        local buf = ffi.new("uint8_t[?]", cap)
        local len = ffi.new("unsigned long[1]", cap)
        local res = z.uncompress(buf, len, data, #data)
        if res == 0 then return ffi.string(buf, len[0]) end
        if res ~= -5 then return nil, "damaged compressed data (" .. res .. ")" end -- -5 = buffer too small
        cap = cap * 4
    end
    return nil, "compressed data too big"
end

--- PNG predictors (used by cross-reference streams).
local function unpredict(data, parms)
    local pred = parms and tonumber(parms.Predictor) or 1
    if pred < 10 then
        if pred == 1 then return data end
        return nil, "unsupported predictor " .. pred
    end
    local colors = tonumber(parms.Colors) or 1
    local bpc = tonumber(parms.BitsPerComponent) or 8
    local cols = tonumber(parms.Columns) or 1
    local bpp = math.max(1, math.floor(colors * bpc / 8))
    local rowlen = math.floor((cols * colors * bpc + 7) / 8)
    local out, prev = {}, {}
    for i = 1, rowlen do prev[i] = 0 end
    local p = 1
    while p + rowlen <= #data do
        local ft = data:byte(p)
        local row = { data:byte(p + 1, p + rowlen) }
        for i = 1, rowlen do
            local a = i > bpp and row[i - bpp] or 0
            local b = prev[i]
            local x = row[i]
            if ft == 1 then x = x + a
            elseif ft == 2 then x = x + b
            elseif ft == 3 then x = x + math.floor((a + b) / 2)
            elseif ft == 4 then
                local cc = i > bpp and prev[i - bpp] or 0
                local pp = a + b - cc
                local pa, pb, pc = math.abs(pp - a), math.abs(pp - b), math.abs(pp - cc)
                if pa <= pb and pa <= pc then x = x + a elseif pb <= pc then x = x + b else x = x + cc end
            end
            row[i] = x % 256
        end
        out[#out + 1] = string.char(unpack(row))
        prev = row
        p = p + rowlen + 1
    end
    return table.concat(out)
end

---------------------------------------------------------------------------
-- Reading a PDF file
---------------------------------------------------------------------------

local Doc = {}
Doc.__index = Doc

local MAX_WHOLE_FILE = 200 * 1024 * 1024

function M.open(path)
    local f, err = io.open(path, "rb")
    if not f then return nil, err end
    local doc = setmetatable({ path = path, f = f, size = f:seek("end"), xref = {},
                               cache = {}, objstm = {} }, Doc)
    local ok, e = pcall(function() doc:loadXref() end)
    if not ok or not doc.trailer then
        -- Damaged or unusual cross-reference table: find the objects by scanning.
        doc.xref, doc.trailer, doc.cache = {}, nil, {}
        local ok2, e2 = pcall(function() doc:reconstruct() end)
        if not ok2 or not doc.trailer then
            f:close()
            return nil, "can't read this PDF (" .. tostring(ok and e2 or e) .. ")"
        end
    end
    if doc.trailer.Encrypt then
        f:close()
        return nil, "this PDF is locked (encrypted)"
    end
    local root = doc:resolve(doc.trailer.Root)
    if not isDict(root) then
        f:close()
        return nil, "this PDF has no catalog"
    end
    doc.root = root
    return doc
end

function Doc:close()
    if self.f then self.f:close(); self.f = nil end
end

function Doc:read(off, n)
    if off < 0 then n = n + off; off = 0 end
    if n <= 0 then return "" end
    self.f:seek("set", off)
    return self.f:read(n) or ""
end

--- Parse "n g obj <value> [stream]" at a file offset. Returns num, gen, value, stream info.
function Doc:parseObjectAt(off)
    local want = 4096
    while true do
        local s = self:read(off, want)
        local ok, a, b, c, d = pcall(function()
            local num, p = parseValue(s, 1)
            local gen
            gen, p = parseValue(s, p)
            local kw
            kw, p = parseValue(s, p)
            if type(num) ~= "number" or type(gen) ~= "number" or type(kw) ~= "table" or kw.kw ~= "obj" then
                error("no object here")
            end
            local val
            val, p = parseValue(s, p)
            local p2 = skipWS(s, p)
            if p2 + 6 > #s and #s < self.size - off then error(EOF) end
            local stream
            if s:sub(p2, p2 + 5) == "stream" then
                local q = p2 + 6
                if s:sub(q, q + 1) == "\r\n" then q = q + 2
                elseif s:sub(q, q) == "\n" or s:sub(q, q) == "\r" then q = q + 1 end
                stream = { offset = off + q - 1 }
            end
            return num, gen, val, stream
        end)
        if ok then return a, b, c, d end
        if a ~= EOF or want >= self.size - off then
            error(a == EOF and "object cut short" or a, 0)
        end
        want = want * 8
    end
end

function Doc:loadXref()
    local tail = self:read(self.size - 1024, 1024)
    local start
    for pos in tail:gmatch("startxref%s+(%d+)") do start = tonumber(pos) end
    if not start then error("no startxref") end
    local seen = {}
    local off = start
    while off and not seen[off] do
        seen[off] = true
        local trailer = self:loadXrefSection(off)
        if not self.trailer then self.trailer = trailer end
        if trailer.XRefStm and not seen[trailer.XRefStm] then
            seen[trailer.XRefStm] = true
            self:loadXrefStream(tonumber(trailer.XRefStm))
        end
        off = tonumber(trailer.Prev)
    end
    if not self.trailer.Root then error("no Root") end
end

function Doc:setEntry(num, entry)
    if self.xref[num] == nil then self.xref[num] = entry end
end

--- One cross-reference section (classic table or stream). Returns its trailer.
function Doc:loadXrefSection(off)
    local head = self:read(off, 64)
    local lead = head:match("^%s*()")
    if head:sub(lead, lead + 3) == "xref" then
        local want = 65536
        local s, tpos
        while true do
            s = self:read(off, want)
            tpos = s:find("trailer", 1, true)
            if tpos or want >= self.size - off then break end
            want = want * 4
        end
        if not tpos then error("no trailer") end
        local body = s:sub(lead + 4, tpos - 1)
        local toks = {}
        for t in body:gmatch("%S+") do toks[#toks + 1] = t end
        local i = 1
        while i + 1 <= #toks do
            local first, count = tonumber(toks[i]), tonumber(toks[i + 1])
            if not first or not count then error("bad xref") end
            i = i + 2
            for k = 0, count - 1 do
                local o, g, t = tonumber(toks[i]), tonumber(toks[i + 1]), toks[i + 2]
                if not o or not g or (t ~= "n" and t ~= "f") then error("bad xref entry") end
                if t == "n" and o > 0 then
                    self:setEntry(first + k, { type = 1, offset = o, gen = g })
                else
                    self:setEntry(first + k, { type = 0 })
                end
                i = i + 3
            end
        end
        local tr = M.parse(s, tpos + 7)
        if not isDict(tr) then
            -- The trailer dictionary ran past what we read.
            tr = M.parse(self:read(off + tpos + 6, 65536), 1)
        end
        if not isDict(tr) then error("bad trailer") end
        return tr
    end
    return self:loadXrefStream(off)
end

function Doc:streamData(dict, stream)
    local len = self:resolve(dict.Length)
    len = tonumber(len)
    if not len or len < 0 or stream.offset + len > self.size then
        len = self:findStreamEnd(stream.offset)
    else
        -- Check the length really ends at "endstream"; fix it if not.
        local after = self:read(stream.offset + len, 32)
        if not after:match("^%s*endstream") then len = self:findStreamEnd(stream.offset) end
    end
    stream.length = len
    return len
end

--- Where "endstream" starts after a stream's data (for streams with a wrong /Length).
function Doc:findStreamEnd(start)
    local pos, chunk = start, 1024 * 1024
    while pos < self.size do
        local s = self:read(pos, chunk + 16)
        local i = s:find("endstream", 1, true)
        if i then
            local e = pos + i - 1
            -- Drop the end-of-line in front of "endstream".
            local before = self:read(e - 2, 2)
            if before == "\r\n" then e = e - 2
            elseif before:sub(2) == "\n" or before:sub(2) == "\r" then e = e - 1 end
            return e - start
        end
        pos = pos + chunk
    end
    error("stream has no end")
end

local function filterList(v)
    if v == nil then return {} end
    if isName(v) then return { v[1] } end
    local out = {}
    if isArr(v) then for _, f in ipairs(v) do out[#out + 1] = isName(f) and f[1] or "?" end end
    return out
end

--- The decoded contents of a stream object (only Flate, as used by xref and object streams).
function Doc:decodeStream(dict, stream)
    local len = stream.length or self:streamData(dict, stream)
    local data = self:read(stream.offset, len)
    local filters = filterList(self:resolve(dict.Filter))
    local parms = self:resolve(dict.DecodeParms)
    if isArr(parms) then parms = self:resolve(parms[1]) end
    for _, f in ipairs(filters) do
        if f == "FlateDecode" or f == "Fl" then
            local out, err = M.inflate(data)
            if not out then error(err) end
            data = out
            local d
            d, err = unpredict(data, isDict(parms) and parms or nil)
            if not d then error(err) end
            data = d
        else
            error("can't decode " .. f)
        end
    end
    return data
end

function Doc:loadXrefStream(off)
    local _num, _gen, dict, stream = self:parseObjectAt(off)
    if not isDict(dict) or not stream or not isName(dict.Type, "XRef") then error("bad xref stream") end
    local data = self:decodeStream(dict, stream)
    local w = dict.W
    if not isArr(w) or #w < 3 then error("bad xref stream widths") end
    local w1, w2, w3 = tonumber(w[1]), tonumber(w[2]), tonumber(w[3])
    local index = isArr(dict.Index) and dict.Index or { 0, tonumber(dict.Size) or 0 }
    local p = 1
    local function field(width, default)
        if width == 0 then return default end
        local v = 0
        for k = 0, width - 1 do v = v * 256 + (data:byte(p + k) or 0) end
        p = p + width
        return v
    end
    for i = 1, #index - 1, 2 do
        local first, count = tonumber(index[i]), tonumber(index[i + 1])
        for k = 0, count - 1 do
            if p > #data then break end
            local t = field(w1, 1)
            local a = field(w2, 0)
            local b = field(w3, 0)
            if t == 1 then
                self:setEntry(first + k, { type = 1, offset = a, gen = b })
            elseif t == 2 then
                self:setEntry(first + k, { type = 2, stm = a, idx = b })
            else
                self:setEntry(first + k, { type = 0 })
            end
        end
    end
    return dict
end

--- Rebuild the cross-reference table by scanning the whole file for "n g obj".
function Doc:reconstruct()
    if self.size > MAX_WHOLE_FILE then error("file too big to repair") end
    local s = self:read(0, self.size)
    local pos = 1
    while true do
        local a, b, num, gen = s:find("(%d+)[ \t\r\n\f%z]+(%d+)[ \t\r\n\f%z]+obj", pos)
        if not a then break end
        local before = a > 1 and s:byte(a - 1) or 10
        if WS[before] or DELIM[before] then
            -- Later copies of an object replace earlier ones (incremental updates).
            self.xref[tonumber(num)] = { type = 1, offset = a - 1, gen = tonumber(gen) }
        end
        pos = b + 1
    end
    local tr
    for tpos in s:gmatch("()trailer") do
        local d = M.parse(s, tpos + 7)
        if isDict(d) and d.Root then tr = d end
    end
    if not tr then
        -- No trailer (xref streams only): use the newest xref stream's dictionary,
        -- or find the catalog ourselves.
        for num, e in pairs(self.xref) do
            local ok, v = pcall(function() return self:get(num) end) -- (reading never adds entries)
            if ok and isDict(v) then
                if isName(v.Type, "XRef") and v.Root then tr = v; break end
                if isName(v.Type, "Catalog") then tr = Dict{ Root = Ref(num, e.gen) } end
            end
        end
    end
    if not tr then error("no catalog found") end
    -- Object streams found by the scan still need their members listed.
    local nums = {}
    for num in pairs(self.xref) do nums[#nums + 1] = num end
    for _i, num in ipairs(nums) do
        local ok, v, stream = pcall(function() return self:getWithStream(num) end)
        if ok and isDict(v) and stream and isName(v.Type, "ObjStm") then
            local ok2, members = pcall(function() return self:objectStream(num) end)
            if ok2 then
                for idx, m in ipairs(members.list) do
                    if not self.xref[m.num] then self.xref[m.num] = { type = 2, stm = num, idx = idx - 1 } end
                end
            end
        end
    end
    self.trailer = tr
end

--- An object stream's contents: {data=, first=, list={{num=, off=}, ...}}
function Doc:objectStream(num)
    local cached = self.objstm[num]
    if cached then return cached end
    local dict, stream = self:getWithStream(num)
    if not isDict(dict) or not stream then error("bad object stream") end
    local data = self:decodeStream(dict, stream)
    local n, first = tonumber(dict.N) or 0, tonumber(dict.First) or 0
    local list, p = {}, 1
    for i = 1, n do
        local onum, off
        onum, p = parseValue(data, p)
        off, p = parseValue(data, p)
        list[i] = { num = onum, off = off }
    end
    cached = { data = data, first = first, list = list }
    self.objstm[num] = cached
    return cached
end

--- Object number -> value, stream info (nil for objects that aren't streams).
function Doc:getWithStream(num)
    local c = self.cache[num]
    if c then return c.v, c.stream end
    local e = self.xref[num]
    local v, stream = NULL, nil
    if e and e.type == 1 then
        local onum, _gen
        local ok
        ok, onum, _gen, v, stream = pcall(self.parseObjectAt, self, e.offset)
        if not ok or onum ~= num then
            -- (1.7.1) The cross-reference table points to the wrong place (a file saved with wrong offsets,
            -- which MuPDF repairs quietly): find every object by scanning the file, once, and try again.
            if self.repairing or self.repaired then
                error("object " .. num .. " isn't where the table says")
            end
            self.repairing = true
            local keep_xref, keep_trailer = self.xref, self.trailer
            self.xref, self.objstm = {}, {}
            local rok = pcall(self.reconstruct, self)
            self.repairing, self.repaired = nil, true
            self.trailer = keep_trailer or self.trailer
            if not rok then self.xref = keep_xref end
            return self:getWithStream(num)
        end
    elseif e and e.type == 2 then
        local os_ = self:objectStream(e.stm)
        local m = os_.list[e.idx + 1]
        if not m or m.num ~= num then
            m = nil
            for _, cand in ipairs(os_.list) do if cand.num == num then m = cand end end
        end
        if m then v = parseValue(os_.data, os_.first + m.off + 1) end
    end
    if type(v) == "table" and v.kw then v = NULL end
    self.cache[num] = { v = v, stream = stream }
    return v, stream
end

function Doc:get(num)
    return (self:getWithStream(num))
end

function Doc:resolve(v, depth)
    depth = depth or 0
    while isRef(v) and depth < 32 do
        v = self:get(v.num)
        depth = depth + 1
    end
    return v
end

local INHERITED = { "Resources", "MediaBox", "CropBox", "Rotate" }

--- All pages in order: { {ref=Ref, dict=Dict, inherited={key=value}}, ... }
function Doc:pages()
    if self._pages then return self._pages end
    local out, seen = {}, {}
    local function walk(ref, node, inh, depth)
        if depth > 64 or #out > 100000 then return end
        if not isDict(node) then return end
        local here = {}
        for k, v in pairs(inh) do here[k] = v end
        for _, key in ipairs(INHERITED) do
            if node[key] ~= nil then here[key] = node[key] end
        end
        local kids = self:resolve(node.Kids)
        if isName(node.Type, "Pages") or (isArr(kids) and not isName(node.Type, "Page")) then
            if not isArr(kids) then return end
            for _, kid in ipairs(kids) do
                if isRef(kid) and not seen[kid.num] then
                    seen[kid.num] = true
                    walk(kid, self:resolve(kid), here, depth + 1)
                end
            end
        else
            out[#out + 1] = { ref = ref, dict = node, inherited = here }
        end
    end
    local pref = self.root.Pages
    if isRef(pref) then seen[pref.num] = true end
    walk(pref, self:resolve(pref), {}, 0)
    self._pages = out
    return out
end

--- A text entry of the document information dictionary, as UTF-8.
function Doc:info(key)
    local info = self:resolve(self.trailer.Info)
    if not isDict(info) then return nil end
    local v = self:resolve(info[key])
    if isStr(v) then return M.textToUtf8(M.stringBytes(v[1])) end
    return nil
end

---------------------------------------------------------------------------
-- Writing
---------------------------------------------------------------------------

local function fmtNum(v)
    if v == math.floor(v) and math.abs(v) < 2^53 then return string.format("%d", v) end
    local s = string.format("%.6f", v):gsub("0+$", ""):gsub("%.$", "")
    if s == "-0" then s = "0" end
    return s
end

--- Serialise a value. remap(ref) -> new object number or nil (written as null).
local function serialize(v, remap, out)
    local t = type(v)
    if t == "number" then out[#out + 1] = fmtNum(v)
    elseif t == "boolean" then out[#out + 1] = v and "true" or "false"
    elseif v == NULL or v == nil then out[#out + 1] = "null"
    else
        local mt = getmetatable(v)
        if mt == NameMT then out[#out + 1] = "/" .. v[1]
        elseif mt == StrMT then out[#out + 1] = v[1]
        elseif mt == RefMT then
            local n = remap(v)
            out[#out + 1] = n and (n .. " 0 R") or "null"
        elseif mt == ArrMT then
            out[#out + 1] = "["
            for i, item in ipairs(v) do
                if i > 1 then out[#out + 1] = " " end
                serialize(item, remap, out)
            end
            out[#out + 1] = "]"
        elseif mt == DictMT then
            out[#out + 1] = "<<"
            local keys = {}
            for k in pairs(v) do keys[#keys + 1] = k end
            table.sort(keys)
            for _, k in ipairs(keys) do
                out[#out + 1] = "/" .. k .. " "
                serialize(v[k], remap, out)
                out[#out + 1] = " "
            end
            out[#out + 1] = ">>"
        else
            out[#out + 1] = "null"
        end
    end
    return out
end

function M.serialize(v, remap)
    return table.concat(serialize(v, remap or function(r) return r.num end, {}))
end

-- Annotations worth keeping when a page is copied (marks someone drew or typed
-- into the PDF itself). Links, form fields and pop-ups only make sense in the
-- original file, so they're left out.
local KEEP_ANNOTS = {
    Text = true, FreeText = true, Line = true, Square = true, Circle = true, Polygon = true,
    PolyLine = true, Highlight = true, Underline = true, Squiggly = true, StrikeOut = true,
    Stamp = true, Caret = true, Ink = true,
}

local Writer = {}
Writer.__index = Writer

function M.writer(path)
    local tmp = path .. ".part"
    local f, err = io.open(tmp, "wb")
    if not f then return nil, err end
    local w = setmetatable({ path = path, tmp = tmp, f = f, offsets = {}, next_num = 1, pos = 0,
                             kids = {}, maps = {}, queue = {} }, Writer)
    w:raw("%PDF-1.7\n%\226\227\207\211\n")
    w.pages_num = w:alloc()
    return w
end

function Writer:raw(s)
    local ok, err = self.f:write(s)
    if not ok then error("could not write the file: " .. tostring(err), 0) end
    self.pos = self.pos + #s
end

function Writer:alloc()
    local n = self.next_num
    self.next_num = n + 1
    return n
end

function Writer:writeObject(num, value, remap)
    self.offsets[num] = self.pos
    self:raw(num .. " 0 obj\n")
    self:raw(table.concat(serialize(value, remap or function() return nil end, {})))
    self:raw("\nendobj\n")
end

--- A stream object. data = string, or a function(write) that writes the bytes.
function Writer:writeStream(num, dict, data, length, remap)
    dict.Length = length or #data
    self.offsets[num] = self.pos
    self:raw(num .. " 0 obj\n")
    self:raw(table.concat(serialize(dict, remap or function() return nil end, {})))
    self:raw("\nstream\n")
    if type(data) == "function" then data(function(s) self:raw(s) end) else self:raw(data) end
    self:raw("\nendstream\nendobj\n")
end

--- New number for a source object, queueing it to be copied (nil for page-tree
-- objects, which are never copied through a reference).
function Writer:mapRef(doc, ref)
    local map = self.maps[doc]
    if not map then map = {}; self.maps[doc] = map end
    local n = map[ref.num]
    if n ~= nil then return n or nil end
    local ok, v = pcall(function() return doc:get(ref.num) end)
    if not ok or v == NULL then map[ref.num] = false; return nil end
    if isDict(v) and (isName(v.Type, "Page") or isName(v.Type, "Pages") or isName(v.Type, "Catalog")) then
        map[ref.num] = false
        return nil
    end
    n = self:alloc()
    map[ref.num] = n
    self.queue[#self.queue + 1] = { doc = doc, num = ref.num, new = n }
    return n
end

function Writer:flushQueue()
    while #self.queue > 0 do
        local job = table.remove(self.queue)
        local doc = job.doc
        local remap = function(r) return self:mapRef(doc, r) end
        local v, stream = doc:getWithStream(job.num)
        if stream and isDict(v) then
            local len = stream.length or doc:streamData(v, stream)
            local d = Dict()
            for k, val in pairs(v) do d[k] = val end
            local off = stream.offset
            self:writeStream(job.new, d, function(write)
                local done = 0
                while done < len do
                    local n = math.min(256 * 1024, len - done)
                    local chunk = doc:read(off + done, n)
                    if #chunk < n then error("the music file ended early", 0) end
                    write(chunk)
                    done = done + n
                end
            end, len, remap)
        else
            self:writeObject(job.new, v, remap)
        end
    end
end

--- Copy one page (an entry of doc:pages()) into the output. Returns its page number.
function Writer:copyPage(doc, page)
    local remap = function(r) return self:mapRef(doc, r) end
    local d = Dict()
    for k, v in pairs(page.dict) do
        if k ~= "Parent" and k ~= "Annots" and k ~= "B" and k ~= "StructParents" and k ~= "Tabs" then
            d[k] = v
        end
    end
    for _, key in ipairs(INHERITED) do
        if d[key] == nil and page.inherited[key] ~= nil then d[key] = page.inherited[key] end
    end
    if d.MediaBox == nil then d.MediaBox = Arr{ 0, 0, 612, 792 } end
    if d.Resources == nil then d.Resources = Dict() end
    d.Type = Name("Page")
    -- Keep drawn/typed annotations, as fresh objects that don't point back at the old file.
    local annots = doc:resolve(page.dict.Annots)
    if isArr(annots) then
        local kept = Arr()
        for _, a in ipairs(annots) do
            local ad = doc:resolve(a)
            if isDict(ad) and isName(ad.Subtype) and KEEP_ANNOTS[ad.Subtype[1]] then
                local copy = Dict()
                for k, v in pairs(ad) do
                    if k ~= "P" and k ~= "Popup" and k ~= "Parent" and k ~= "IRT" and k ~= "StructParent" then
                        copy[k] = v
                    end
                end
                local an = self:alloc()
                self:writeObject(an, copy, remap)
                kept[#kept + 1] = setmetatable({ num = an, gen = 0, own = true }, RefMT)
            end
        end
        if #kept > 0 then d.Annots = kept end
    end
    local num = self:alloc()
    d.Parent = setmetatable({ num = self.pages_num, gen = 0, own = true }, RefMT)
    self:writeObject(num, d, function(r)
        if r.own then return r.num end
        return self:mapRef(doc, r)
    end)
    self:flushQueue()
    self.kids[#self.kids + 1] = num
    return #self.kids, num
end

--- Our own page: dict entries (Resources etc.) + content stream text.
-- Refs marked own=true in dict are kept as they are.
function Writer:addPage(dict, content, at)
    local cnum = self:alloc()
    self:writeStream(cnum, Dict(), content)
    local num = self:alloc()
    dict.Type = Name("Page")
    dict.Contents = M.ownRef(cnum)
    dict.Parent = M.ownRef(self.pages_num)
    self:writeObject(num, dict, function(r) return r.own and r.num or nil end)
    if at then table.insert(self.kids, at, num) else self.kids[#self.kids + 1] = num end
    return num
end

function M.ownRef(n) return setmetatable({ num = n, gen = 0, own = true }, RefMT) end

--- An object we make ourselves (fonts etc.). Returns a reference to use in dicts.
function Writer:addObject(value)
    local n = self:alloc()
    self:writeObject(n, value, function(r) return r.own and r.num or nil end)
    return M.ownRef(n)
end

--- A stream object we make ourselves (a picture). Returns a reference to use in dicts.
function Writer:addStream(dict, data)
    local n = self:alloc()
    self:writeStream(n, dict, data, nil, function(r) return r.own and r.num or nil end)
    return M.ownRef(n)
end

function Writer:pageCount() return #self.kids end

--- Object number of output page i (1-based), for links and bookmarks.
function Writer:pageObject(i) return self.kids[i] end

--- Finish: page tree, bookmarks, catalog, info, cross-reference table; then rename.
-- opts.outline = { {title=, page=}, ... }, opts.info = { Key = "text" },
-- opts.contents_links = function(writer) (adds links once page numbers are final)
function Writer:finish(opts)
    opts = opts or {}
    local ok, err = pcall(function()
        local own = function(r) return r.own and r.num or nil end
        local kids = Arr()
        for i, n in ipairs(self.kids) do kids[i] = M.ownRef(n) end
        self:writeObject(self.pages_num, Dict{ Type = Name("Pages"), Kids = kids, Count = #self.kids }, own)

        local catalog = Dict{ Type = Name("Catalog"), Pages = M.ownRef(self.pages_num) }
        local items = {}
        for _, it in ipairs(opts.outline or {}) do
            if self.kids[it.page] then items[#items + 1] = it end
        end
        if #items > 0 then
            local root_num = self:alloc()
            local nums = {}
            for i = 1, #items do nums[i] = self:alloc() end
            for i, it in ipairs(items) do
                local d = Dict{
                    Title = M.textString(it.title),
                    Parent = M.ownRef(root_num),
                    Dest = Arr{ M.ownRef(self.kids[it.page]), Name("Fit") },
                }
                if i > 1 then d.Prev = M.ownRef(nums[i - 1]) end
                if i < #items then d.Next = M.ownRef(nums[i + 1]) end
                self:writeObject(nums[i], d, own)
            end
            self:writeObject(root_num, Dict{ Type = Name("Outlines"), First = M.ownRef(nums[1]),
                Last = M.ownRef(nums[#items]), Count = #items }, own)
            catalog.Outlines = M.ownRef(root_num)
            catalog.PageMode = Name("UseOutlines")
        end
        local cat_num = self:alloc()
        self:writeObject(cat_num, catalog, own)

        local info = Dict()
        for k, v in pairs(opts.info or {}) do info[k] = M.textString(v) end
        local info_num = self:alloc()
        self:writeObject(info_num, info, own)

        local xref_pos = self.pos
        local lines = { "xref\n0 " .. self.next_num .. "\n", "0000000000 65535 f \n" }
        for n = 1, self.next_num - 1 do
            local o = self.offsets[n]
            if o then
                lines[#lines + 1] = string.format("%010d 00000 n \n", o)
            else
                lines[#lines + 1] = "0000000000 65535 f \n"
            end
        end
        self:raw(table.concat(lines))
        local id = string.format("%08x%08x%08x%08x", os.time() % 0xFFFFFFFF, self.pos,
            math.random(0, 0x7FFFFFFF), self.next_num)
        self:raw("trailer\n" .. M.serialize(Dict{ Size = self.next_num, Root = M.ownRef(cat_num),
            Info = M.ownRef(info_num), ID = Arr{ RawStr("<" .. id .. ">"), RawStr("<" .. id .. ">") } }) ..
            "\nstartxref\n" .. xref_pos .. "\n%%EOF\n")
        local closed, cerr = self.f:close()
        self.f = nil
        if not closed then error("could not finish the file: " .. tostring(cerr), 0) end
        -- Swap the new file in, keeping the old one until the new one is in place.
        local old = self.path .. ".old"
        os.remove(old)
        local had_old = os.rename(self.path, old)
        local renamed, rerr = os.rename(self.tmp, self.path)
        if not renamed then
            if had_old then os.rename(old, self.path) end
            error("could not save the file: " .. tostring(rerr), 0)
        end
        if had_old then os.remove(old) end
    end)
    if not ok then
        self:abort()
        return nil, err
    end
    return true
end

function Writer:abort()
    if self.f then pcall(function() self.f:close() end); self.f = nil end
    os.remove(self.tmp)
end

return M
