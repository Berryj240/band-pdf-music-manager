--[[--
Band Kingdoms: the hex map on screen.

Draws the part of the map that fits, in greys only (it must read on e-ink and never rely on
colour): each terrain has a shade and a symbol, cities are framed hexes with their size,
units carry a letter in a shape that says whose they are: your discs, Tidworth's squares,
Winchester's diamonds (black = fortified, exploring or working). Rival cities are grey with their side's
shape under the size. The selected unit's hex has a thick frame, with dots round the hexes it
can reach and a thick dark frame round enemies it can attack. Rival units show only where you can see now.

Tap a hex → game:onTile(tile). Swipe → scroll. Hold → game:onTileInfo(tile).
`small = true` draws the whole map tiny (the "Whole map" view): no letters, units as dots.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local InputContainer = require("ui/widget/container/inputcontainer")
local Map = require("bkingmap")
local RenderText = require("ui/rendertext")
local Rules = require("bkingrules")
local Core = require("bkingcore")
local Screen = Device.screen

local C8 = Blitbuffer.Color8
local BLACK, WHITE = Blitbuffer.COLOR_BLACK, Blitbuffer.COLOR_WHITE
local GRID = C8(0x99)
local SYMBOL_FONT = "freefont/FreeSerif.ttf"
local SQRT3 = math.sqrt(3)

-- Shade and symbol per terrain (grass is drawn as little tufts instead of a symbol).
local LOOK = {
    w = { shade = C8(0xCC), symbol = 0x2248, ink = C8(0x77) }, -- ≈
    g = { shade = WHITE },
    p = { shade = C8(0xEE) },
    f = { shade = C8(0xEE), symbol = 0x2663, ink = C8(0x66) }, -- ♣
    h = { shade = C8(0xEE), symbol = 0x2229, ink = C8(0x55) }, -- ∩
    m = { shade = C8(0xDD), symbol = 0x25B2, ink = C8(0x44) }, -- ▲
}
local ANCHOR = 0x2693 -- ⚓
local RIVAL_CITY = C8(0xBB)

local View = InputContainer:extend{
    width = 600,
    height = 400,
    game = nil,      -- bkinggame object: state(), selected(), reach(), scroll, onTile, onTileInfo
    small = false,
    hex_w = nil,     -- set from the screen when not given
}

function View:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = self.width, h = self.height }
    if self.small then
        -- the whole map fits the area
        local by_w = self.width / (Map.W + 0.5)
        local by_h = self.height / ((Map.H - 1) * 0.75 + 1) / 2 * SQRT3
        self.hex_w = math.floor(math.min(by_w, by_h))
    end
    self.hex_w = self.hex_w or View.hexWidth()
    self.r = self.hex_w / SQRT3
    self.row_h = self.r * 1.5
    self.map_w = math.ceil(self.hex_w * (Map.W + 0.5))
    self.map_h = math.ceil(2 * self.r + (Map.H - 1) * self.row_h)
    if self.small then
        -- just the map, so whatever holds it can centre it
        self.width, self.height = self.map_w, self.map_h
        self.dimen.w, self.dimen.h = self.map_w, self.map_h
    end
    self.ges_events = {
        TapMap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        HoldMap = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
        SwipeMap = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
    }
end

--- A hex about 7 mm across on any Kobo (64 px on a 300 dpi 1448 × 1072 screen).
function View.hexWidth()
    return Screen:scaleBySize(36)
end

function View:getSize() return Geom:new{ w = self.width, h = self.height } end

--- Furthest the view can scroll each way.
function View:maxScroll()
    return math.max(0, self.map_w - self.width), math.max(0, self.map_h - self.height)
end

function View:scroll()
    if self.small then return 0, 0 end
    local mx, my = self:maxScroll()
    local sx = math.max(0, math.min(mx, self.game.scroll_x or 0))
    local sy = math.max(0, math.min(my, self.game.scroll_y or 0))
    self.game.scroll_x, self.game.scroll_y = sx, sy
    return sx, sy
end

--- Centre of tile i in map pixels.
function View:centre(i)
    local c, r = Map.colrow(i)
    return self.hex_w * (c + 0.5 + (r % 2) * 0.5), self.r + r * self.row_h
end

--- Scroll so tile i is in view (with a hex of margin); true if the view moved.
function View:bringIntoView(i)
    if self.small then return false end
    local sx, sy = self:scroll()
    local cx, cy = self:centre(i)
    local m = self.hex_w * 1.5
    local nx, ny = sx, sy
    if cx - m < sx then nx = cx - self.width / 2 end
    if cx + m > sx + self.width then nx = cx - self.width / 2 end
    if cy - m < sy then ny = cy - self.height / 2 end
    if cy + m > sy + self.height then ny = cy - self.height / 2 end
    if nx == sx and ny == sy then return false end
    self.game.scroll_x, self.game.scroll_y = nx, ny
    self:scroll()
    return true
end

--- The tile under a screen point, or nil.
function View:tileAt(px, py)
    local sx, sy = self:scroll()
    local mx, my = px - self.dimen.x + sx, py - self.dimen.y + sy
    local row = math.floor((my - self.r / 2) / self.row_h)
    local best, best_d
    for r = row - 1, row + 2 do
        if r >= 0 and r < Map.H then
            local c = math.floor(mx / self.hex_w - 0.5 - (r % 2) * 0.5 + 0.5)
            for cc = c - 1, c + 1 do
                if cc >= 0 and cc < Map.W then
                    local i = Map.index(cc, r)
                    local x, y = self:centre(i)
                    local d = (x - mx) ^ 2 + (y - my) ^ 2
                    if not best_d or d < best_d then best, best_d = i, d end
                end
            end
        end
    end
    if best and best_d <= self.r * self.r then return best end
end

function View:onTapMap(_arg, ges)
    local i = ges and ges.pos and self:tileAt(ges.pos.x, ges.pos.y)
    if i then self.game:onTile(i, self) end
    return true
end

function View:onHoldMap(_arg, ges)
    local i = ges and ges.pos and self:tileAt(ges.pos.x, ges.pos.y)
    if i and self.game.onTileInfo then self.game:onTileInfo(i) end
    return true
end

function View:onSwipeMap(_arg, ges)
    if self.small or not ges then return true end
    local dist = math.max(ges.distance or 0, self.hex_w * 3)
    local dir = ges.direction or ""
    local sx, sy = self:scroll()
    -- The map follows the finger: a swipe to the left shows more of the right.
    if dir:find("west") then sx = sx + dist end
    if dir:find("east") then sx = sx - dist end
    if dir:find("north") then sy = sy + dist end
    if dir:find("south") then sy = sy - dist end
    self.game.scroll_x, self.game.scroll_y = sx, sy
    self:scroll()
    if self.game.onScrolled then self.game:onScrolled(self) end
    return true
end

---------------------------------------------------------------------------
-- Painting
---------------------------------------------------------------------------

--- paintRect, kept inside this widget.
function View:rect(bb, x, y, w, h, color)
    local x0 = math.max(x, self.dimen.x)
    local y0 = math.max(y, self.dimen.y)
    local x1 = math.min(x + w, self.dimen.x + self.width)
    local y1 = math.min(y + h, self.dimen.y + self.height)
    if x1 > x0 and y1 > y0 then bb:paintRect(x0, y0, x1 - x0, y1 - y0, color) end
end

--- A filled pointy-top hex of radius r centred on (cx, cy).
function View:hex(bb, cx, cy, r, color)
    local hw = r * SQRT3 / 2
    local top, bottom = math.floor(cy - r + 0.5), math.floor(cy + r + 0.5)
    for y = top, bottom - 1 do
        local dy = math.abs(y + 0.5 - cy)
        local half = dy <= r / 2 and hw or hw * (r - dy) / (r / 2)
        if half > 0 then
            local x0 = math.floor(cx - half + 0.5)
            self:rect(bb, x0, y, math.floor(cx + half + 0.5) - x0, 1, color)
        end
    end
end

--- A hex ring of thickness t (outer radius r).
function View:hexRing(bb, cx, cy, r, t, color)
    local hw = r * SQRT3 / 2
    local ri = r - t * 2 / SQRT3
    local hwi = ri * SQRT3 / 2
    local top, bottom = math.floor(cy - r + 0.5), math.floor(cy + r + 0.5)
    for y = top, bottom - 1 do
        local dy = math.abs(y + 0.5 - cy)
        local half = dy <= r / 2 and hw or hw * (r - dy) / (r / 2)
        local inner = (dy >= ri) and 0 or (dy <= ri / 2 and hwi or hwi * (ri - dy) / (ri / 2))
        if half > 0 then
            local x0 = math.floor(cx - half + 0.5)
            local x1 = math.floor(cx + half + 0.5)
            if inner <= 0 then
                self:rect(bb, x0, y, x1 - x0, 1, color)
            else
                local i0 = math.floor(cx - inner + 0.5)
                local i1 = math.floor(cx + inner + 0.5)
                self:rect(bb, x0, y, i0 - x0, 1, color)
                self:rect(bb, i1, y, x1 - i1, 1, color)
            end
        end
    end
end

--- A thick line of squares from (x0, y0) to (x1, y1).
function View:line(bb, x0, y0, x1, y1, t, color, gap)
    local n = math.max(1, math.floor(math.max(math.abs(x1 - x0), math.abs(y1 - y0))))
    for k = 0, n do
        if not gap or (k % (gap * 2)) < gap then
            local x = x0 + (x1 - x0) * k / n
            local y = y0 + (y1 - y0) * k / n
            self:rect(bb, math.floor(x - t / 2), math.floor(y - t / 2), t, t, color)
        end
    end
end

function View:face(size)
    self.faces = self.faces or {}
    if not self.faces[size] then
        local scale = Screen:scaleBySize(1000) / 1000
        self.faces[size] = Font:getFace(SYMBOL_FONT, math.max(6, math.floor(size / scale)))
    end
    return self.faces[size]
end

--- One symbol centred on (cx, cy), drawn in `color`.
function View:glyph(bb, cx, cy, codepoint, size, color, bold)
    local g = RenderText:getGlyph(self:face(size), codepoint, bold)
    if not g then return end
    local gw, gh = g.bb:getWidth(), g.bb:getHeight()
    local x, y = math.floor(cx - gw / 2), math.floor(cy - gh / 2)
    -- keep inside the widget
    if x < self.dimen.x or y < self.dimen.y or x + gw > self.dimen.x + self.width or y + gh > self.dimen.y + self.height then
        return
    end
    bb:colorblitFrom(g.bb, x, y, 0, 0, gw, gh, color)
end

function View:textFace(size)
    self.tfaces = self.tfaces or {}
    if not self.tfaces[size] then
        local scale = Screen:scaleBySize(1000) / 1000
        self.tfaces[size] = Font:getFace("cfont", math.max(6, math.floor(size / scale)))
    end
    return self.tfaces[size]
end

--- Text (letters, numbers) centred on (cx, cy), in the UI's sans font.
function View:text(bb, cx, cy, text, size, color, bold)
    local face = self:textFace(size)
    local w = RenderText:sizeUtf8Text(0, self.width, face, text, true, bold).x
    local x = math.floor(cx - w / 2)
    if x < self.dimen.x or x + w > self.dimen.x + self.width then return end
    local baseline = math.floor(cy + size * 0.36)
    if baseline - size < self.dimen.y or baseline + size * 0.3 > self.dimen.y + self.height then return end
    RenderText:renderUtf8Text(bb, x, baseline, face, text, true, bold, color)
end

function View:paintTerrain(bb, i, cx, cy, letter)
    local look = LOOK[letter]
    local r = self.r
    self:hex(bb, cx, cy, r, GRID)
    self:hex(bb, cx, cy, r - (self.small and 0.6 or 1.5), look.shade)
    if self.small then return end
    local s = self.hex_w
    if look.symbol then
        self:glyph(bb, cx, cy - r * 0.1, look.symbol, math.floor(s * 0.42), look.ink)
    elseif letter == "g" then
        -- little tufts of grass
        local t = math.max(1, math.floor(s / 30))
        for _k, d in ipairs({ { -0.22, -0.12 }, { 0.18, -0.2 }, { -0.02, 0.18 } }) do
            local x, y = cx + d[1] * s, cy + d[2] * s
            self:line(bb, x - s * 0.05, y - s * 0.06, x - s * 0.02, y + s * 0.03, t, C8(0x88))
            self:line(bb, x + s * 0.05, y - s * 0.06, x + s * 0.02, y + s * 0.03, t, C8(0x88))
        end
    end
end

function View:paintImprovements(bb, s, i, cx, cy)
    local size = self.hex_w
    if Core.hasRoad(s, i) and not self.small then
        local t = math.max(2, math.floor(size / 16))
        local any = false
        for _k, n in ipairs(Map.neighbours(i)) do
            if Core.hasRoad(s, n) then
                any = true
                local nx, ny = self:centre(n)
                local sx, sy = self:scroll()
                nx, ny = nx - sx + self.dimen.x, ny - sy + self.dimen.y
                self:line(bb, cx, cy, (cx + nx) / 2, (cy + ny) / 2, t, C8(0x55))
            end
        end
        if not any then self:rect(bb, math.floor(cx - t), math.floor(cy - t), 2 * t, 2 * t, C8(0x55)) end
    end
    local imp = s.imps[i]
    if imp and not self.small then
        -- ≡ furrows for a farm, ▼ for a mine, at the bottom of the hex
        self:glyph(bb, cx, cy + self.r * 0.55, imp == "farm" and 0x2261 or 0x25BC, math.floor(size * 0.26), BLACK)
    end
end

--- The side's shape (disc, square, diamond), filled, with "radius" r.
function View:shape(bb, kind, x, y, r, color)
    x, y, r = math.floor(x + 0.5), math.floor(y + 0.5), math.floor(r + 0.5)
    if r <= 0 then return end
    if kind == "square" then
        local h = math.floor(r * 0.86)
        self:rect(bb, x - h, y - h, 2 * h, 2 * h, color)
    elseif kind == "diamond" then
        local rr = math.floor(r * 1.12)
        for dy = -rr, rr - 1 do
            local half = rr - math.abs(dy + 0.5)
            if half > 0 then self:rect(bb, math.floor(x - half), y + dy, math.ceil(2 * half), 1, color) end
        end
    else
        bb:paintCircle(x, y, r, color)
    end
end

function View:paintCity(bb, c, cx, cy)
    local r = self.r
    local mine = c.owner == self.game:viewer()
    if self.small then
        self:hex(bb, cx, cy, r, mine and BLACK or C8(0x77))
        return
    end
    local t = math.max(3, math.floor(self.hex_w / 12))
    self:hex(bb, cx, cy, r - 2, mine and WHITE or RIVAL_CITY)
    self:hexRing(bb, cx, cy, r - 1, t, BLACK)
    self:text(bb, cx, cy - r * 0.08, tostring(c.size), math.floor(self.hex_w * 0.42), BLACK, true)
    local kind = Core.SIDES[c.owner] and Core.SIDES[c.owner].shape
    if not mine and kind then
        -- whose city: the side's shape under the number
        self:shape(bb, kind, cx, cy + r * 0.55, self.hex_w * 0.09, BLACK)
    end
end

function View:paintUnit(bb, u, count, cx, cy, in_city)
    local s = self.hex_w
    if self.small then
        self:rect(bb, math.floor(cx - s * 0.25), math.floor(cy - s * 0.25), math.ceil(s * 0.5), math.ceil(s * 0.5), C8(0x33))
        return
    end
    local ut = Rules.UNITS[u.type]
    local busy = u.fort or u.work or u.explore or u.auto or u.goal
    local kind = Core.SIDES[u.owner] and Core.SIDES[u.owner].shape or "disc"
    -- In a city the unit sits small in the top right corner, so the city's size stays readable.
    local rad = in_city and math.floor(s * 0.22) or math.floor(s * 0.33)
    local ux = in_city and cx + s * 0.27 or cx
    local uy = in_city and cy - s * 0.28 or cy
    local ring = math.max(2, math.floor(s / 22))
    -- a hex cut by the edge of the view: leave its unit out rather than spill past the edge
    if ux - rad < self.dimen.x or ux + rad > self.dimen.x + self.width
        or uy - rad < self.dimen.y or uy + rad > self.dimen.y + self.height then
        return
    end
    if busy then
        self:shape(bb, kind, ux, uy, rad, BLACK)
    else
        self:shape(bb, kind, ux, uy, rad, BLACK)
        self:shape(bb, kind, ux, uy, rad - ring, WHITE)
        if u.vet then
            -- a veteran has a second, thin outline
            local thin = math.max(1, math.floor(ring / 2))
            self:shape(bb, kind, ux, uy, rad - ring * 2, BLACK)
            self:shape(bb, kind, ux, uy, rad - ring * 2 - thin, WHITE)
        end
    end
    local ink = busy and WHITE or BLACK
    local size = math.floor(rad * (in_city and 1.5 or 1.35))
    if ut.sea then
        self:glyph(bb, ux, uy, ANCHOR, size, ink)
    else
        self:text(bb, ux, uy, ut.letter, size, ink, true)
    end
    if count > 1 then
        -- how many units share the hex (0.4.0: in a city too, top left, as its unit sits top right)
        local bx, by = cx + s * 0.33, cy - s * 0.30
        if in_city then bx = cx - s * 0.27 end
        local br = math.floor(s * 0.17)
        bb:paintCircle(math.floor(bx), math.floor(by), br, WHITE)
        bb:paintCircle(math.floor(bx), math.floor(by), br - 1, BLACK)
        self:text(bb, bx, by, tostring(count), math.floor(br * 1.5), WHITE, true)
    end
end

--- Dots on the corners of a hex the selected unit can reach (more dots: board or land;
--- a ⚔ badge: attack or take a city).
function View:paintReach(bb, cx, cy, kind)
    if kind == "attack" or kind == "capture" then
        -- a thick dark frame round the hex (the chosen unit's own frame is black)
        self:hexRing(bb, cx, cy, self.r - 1, math.max(5, math.floor(self.hex_w / 11)), C8(0x44))
        return
    end
    local r = self.r - 3
    local d = math.max(4, math.floor(self.hex_w / 11))
    for k = 0, 5 do
        local a = math.rad(60 * k - 90)
        local x, y = cx + r * math.cos(a), cy + r * math.sin(a)
        self:rect(bb, math.floor(x - d / 2), math.floor(y - d / 2), d, d, BLACK)
        local b = math.rad(60 * k - 60)
        local mx, my = cx + r * 0.87 * math.cos(b), cy + r * 0.87 * math.sin(b)
        if kind ~= "move" then self:rect(bb, math.floor(mx - d / 2), math.floor(my - d / 2), d, d, BLACK) end
    end
end

function View:paintTo(bb, x, y)
    self.dimen.x, self.dimen.y = x, y
    local game = self.game
    local s = game:state()
    local me = game:viewer()
    local seen = s.players[me].seen
    local terrain = Core.terrain(s)
    local sx, sy = self:scroll()
    bb:paintRect(x, y, self.width, self.height, WHITE)
    local reach = (not self.small) and game:reach() or {}
    local sel = game:selected()
    local vis = Core.visible(s, me)
    -- which unit to show on each hex: the selected one, else a boat, else the first
    local shown, counts = {}, {}
    for _k, u in ipairs(s.units) do
        if seen[u.i] and (u.owner == me or vis[u.i]) then
            counts[u.i] = (counts[u.i] or 0) + 1
            local cur = shown[u.i]
            if not cur or (sel and u.id == sel.id)
                or (not (sel and cur.id == sel.id) and Rules.UNITS[u.type].sea and not Rules.UNITS[cur.type].sea) then
                shown[u.i] = u
            end
        end
    end
    for i = 1, Map.W * Map.H do
        if seen[i] then
            local mx, my = self:centre(i)
            local cx, cy = mx - sx + x, my - sy + y
            if cx + self.hex_w > x and cx - self.hex_w < x + self.width
                and cy + self.r > y and cy - self.r < y + self.height then
                self:paintTerrain(bb, i, cx, cy, terrain:sub(i, i))
            end
        end
    end
    -- Roads, cities and units go on top of all the ground (a road reaches into its neighbour).
    for i = 1, Map.W * Map.H do
        if seen[i] then
            local mx, my = self:centre(i)
            local cx, cy = mx - sx + x, my - sy + y
            if cx + self.hex_w > x and cx - self.hex_w < x + self.width
                and cy + self.r > y and cy - self.r < y + self.height then
                local city = Core.cityAt(s, i)
                if not city then self:paintImprovements(bb, s, i, cx, cy) end
                if city then self:paintCity(bb, city, cx, cy) end
                if sel and sel.i == i and not self.small then
                    self:hexRing(bb, cx, cy, self.r - 1, math.max(4, math.floor(self.hex_w / 10)), BLACK)
                end
                if shown[i] then self:paintUnit(bb, shown[i], counts[i], cx, cy, city ~= nil) end
                if reach[i] then self:paintReach(bb, cx, cy, reach[i].kind) end
            end
        end
    end
    if self.small then
        -- the edge of the whole map, so its size shows even where nothing is explored yet
        self:rect(bb, x, y, self.width, 1, GRID)
        self:rect(bb, x, y + self.height - 1, self.width, 1, GRID)
        self:rect(bb, x, y, 1, self.height, GRID)
        self:rect(bb, x + self.width - 1, y, 1, self.height, GRID)
    end
    if self.small and game.small_mark then
        -- the part of the map the main view shows
        local m = game.small_mark
        local k = self.hex_w / m.hex_w
        local fx, fy = x + m.x * k, y + m.y * k
        local fw, fh = m.w * k, m.h * k
        local t = 3
        self:rect(bb, fx, fy, fw, t, BLACK)
        self:rect(bb, fx, fy + fh - t, fw, t, BLACK)
        self:rect(bb, fx, fy, t, fh, BLACK)
        self:rect(bb, fx + fw - t, fy, t, fh, BLACK)
    end
end

return View
