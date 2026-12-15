--[[--
Band Sync Tool: a title-page logo, read from the PNG the band website hands out.

The website always saves logos as 8-bit greyscale PNGs, not interlaced (bmm/logos.py), so the
picture data can go into a PDF exactly as it is: a PDF image with FlateDecode and the PNG
predictor reads PNG's compressed rows directly. Nothing is decoded here, so it's quick and
needs no image library.

read(path) -> { w, h, data } or nil, why
]]

local L = {}

local function u32(s, i)
    local a, b, c, d = s:byte(i, i + 3)
    return ((a * 256 + b) * 256 + c) * 256 + d
end

function L.parse(s)
    if type(s) ~= "string" or s:sub(1, 8) ~= "\137PNG\r\n\26\n" then return nil, "not a PNG" end
    local i, w, h, idat = 9, nil, nil, {}
    while i + 8 <= #s do
        local len, kind = u32(s, i), s:sub(i + 4, i + 7)
        local body = s:sub(i + 8, i + 7 + len)
        if #body < len then return nil, "cut short" end
        if kind == "IHDR" then
            w, h = u32(body, 1), u32(body, 5)
            local depth, colour, interlace = body:byte(9), body:byte(10), body:byte(13)
            if depth ~= 8 or colour ~= 0 or interlace ~= 0 then
                return nil, "not an 8-bit greyscale PNG"
            end
        elseif kind == "IDAT" then
            idat[#idat + 1] = body
        elseif kind == "IEND" then
            break
        end
        i = i + 12 + len
    end
    if not w or w < 1 or h < 1 or #idat == 0 then return nil, "no picture in it" end
    return { w = w, h = h, data = table.concat(idat) }
end

function L.read(path)
    local f = io.open(path, "rb")
    if not f then return nil, "missing" end
    local s = f:read("*a")
    f:close()
    return L.parse(s)
end

return L
