--[[--
Band PDF Annotator: drawing annotations onto a BlitBuffer (the screen).
Round brush made of horizontal spans, which is quick on e-ink devices.
]]

local Core = require("banncore")

local Render = {}

local function inClip(clip, x, y)
    return not clip or (x >= clip.x and y >= clip.y and x < clip.x + clip.w and y < clip.y + clip.h)
end

--- Filled disc, clipped to `clip` ({x,y,w,h}) when given.
function Render.disc(bb, cx, cy, r, color, clip)
    cx, cy = math.floor(cx + 0.5), math.floor(cy + 0.5)
    if r < 1 then
        if inClip(clip, cx, cy) then bb:paintRect(cx, cy, 1, 1, color) end
        return
    end
    for _, span in ipairs(Core.discSpans(r)) do
        local y = cy + span[1]
        local x1, x2 = cx - span[2], cx + span[2]
        if clip then
            if y < clip.y or y >= clip.y + clip.h then
                x2 = x1 - 1   -- row outside the clip: skip it
            else
                if x1 < clip.x then x1 = clip.x end
                if x2 > clip.x + clip.w - 1 then x2 = clip.x + clip.w - 1 end
            end
        end
        if x2 >= x1 then bb:paintRect(x1, y, x2 - x1 + 1, 1, color) end
    end
end

--- Segment from (x1,y1) to (x2,y2), not re-stamping the start.
function Render.segment(bb, x1, y1, x2, y2, r, color, clip)
    for _, p in ipairs(Core.stampPoints(x1, y1, x2, y2, r)) do
        Render.disc(bb, p[1], p[2], r, color, clip)
    end
end

--- Screen rectangle covering a segment drawn with radius r.
function Render.segmentRect(x1, y1, x2, y2, r)
    local pad = math.ceil(r) + 2
    local x, y = math.floor(math.min(x1, x2)) - pad, math.floor(math.min(y1, y2)) - pad
    return { x = x, y = y, w = math.ceil(math.abs(x2 - x1)) + 2 * pad + 1, h = math.ceil(math.abs(y2 - y1)) + 2 * pad + 1 }
end

--- A polyline in screen pixels.
function Render.polyline(bb, pts, r, color, clip)
    if #pts == 0 then return end
    Render.disc(bb, pts[1][1], pts[1][2], r, color, clip)
    for i = 2, #pts do
        Render.segment(bb, pts[i - 1][1], pts[i - 1][2], pts[i][1], pts[i][2], r, color, clip)
    end
end

--- Pen radius in pixels for an annotation width in points at this zoom (never thinner than 1 px).
function Render.radius(w, zoom)
    return math.max(0.5, (w or 3) * zoom / 2)
end

--- A bold font face of `px` pixels (KOReader scales sizes by screen DPI, so undo that).
local face_cache = {}
function Render.face(px)
    px = math.max(4, math.floor(px + 0.5))
    if face_cache[px] then return face_cache[px] end
    local Font = require("ui/font")
    local Screen = require("device").screen
    local scale = Screen:scaleBySize(1000) / 1000
    local face = Font:getFace("tfont", px / scale)
    face_cache[px] = face
    return face
end

local function textLines(text)
    local lines = {}
    for line in (text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = line end
    return lines
end

--- Width of a text annotation in page points (for the eraser).
function Render.textWidth(op)
    local RenderText = require("ui/rendertext")
    local face = Render.face(op.size)
    local w = 0
    for _, line in ipairs(textLines(op.text)) do
        local ok, size = pcall(RenderText.sizeUtf8Text, RenderText, 0, 100000, face, line, true, false)
        if ok and size then w = math.max(w, size.x) end
    end
    return w
end

--- A text annotation (website notes; read-only on the Kobo): same layout as the
-- website and the printed copy - top-left at (x, y), size in points, lines 1.2 apart.
function Render.text(bb, op, ox, oy, zoom, color, clip)
    local RenderText = require("ui/rendertext")
    local px = op.size * zoom
    local face = Render.face(px)
    for i, line in ipairs(textLines(op.text)) do
        local baseline = math.floor(oy + (op.y + op.size * 0.85 + (i - 1) * op.size * 1.2) * zoom + 0.5)
        local x = math.floor(ox + op.x * zoom + 0.5)
        if not clip or (baseline > clip.y and baseline - px < clip.y + clip.h) then
            RenderText:renderUtf8Text(bb, x, baseline, face, line, true, false, color)
        end
    end
end

--- Draw one stored annotation. Page point (px, py) is at screen (ox + px*zoom, oy + py*zoom).
function Render.op(bb, op, ox, oy, zoom, color, clip)
    if op.t == "text" then return Render.text(bb, op, ox, oy, zoom, color, clip) end
    local r = Render.radius(op.w, zoom)
    for _, line in ipairs(Core.opPolylines(op)) do
        local pts = {}
        for i, p in ipairs(line) do
            pts[i] = { ox + p[1] * zoom, oy + p[2] * zoom }
        end
        Render.polyline(bb, pts, r, color, clip)
    end
end

return Render
