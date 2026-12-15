--[[--
Mouthpiece Showdown's drawings: a mouthpiece cut in half along its length, made from the card's sizes.

    rim ┌──╮__
        │   ╲  ╲______________________   ← the metal (filled black), outside above, bore below
   cup  │    ╲_____________________
  ······│········· throat ··· backbore ····· (centre line)
        │     ____________________
        │   ╱  ╱‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾‾
        └──╯‾‾

Every card is drawn at the same scale (so a tuba's is twice a cornet's), lying on its side, rim at the
left. Cup diameter, throat and rim width are the card's own; the cup's depth and shape, the backbore and
the outside are only approximate. A rim that isn't published (Bach) is drawn from a typical one.
Only black and white (paintRect), as the game screen uses quick black-and-white refreshes.

profile(card) is pure Lua (tested on its own); paint(bb, …) draws with a KOReader BlitBuffer.
]]

local Cards = require("bmpscards")

local M = {}

M.MAX_LENGTH = 100   -- mm: the longest drawing fits the width
M.MAX_WIDTH = 52     -- mm: the widest (rim to rim) fits the height

local DEPTH = { 0.38, 0.42, 0.46, 0.51, 0.57 }   -- by cup depth grade 1..5

--- The rim width the drawing uses (a typical one when it isn't published) and whether it was guessed.
function M.rimFor(card)
    if card.rim then return card.rim, false end
    return card.cup * 0.27, true
end

--- The shape of a card's mouthpiece: a table with length and a function r(x) → inner, outer radius
-- (mm, x in mm from the rim face), or nil past the ends.
function M.profile(card)
    local inst = Cards.INSTRUMENTS[card.inst] or Cards.INSTRUMENTS.cornet
    local cupR = card.cup / 2
    local rim = M.rimFor(card)
    local thrR = (card.throat or card.cup * 0.25) / 2   -- no throat published (Warburton): a typical one
    local L = inst.length
    local rimT = math.max(1.6, rim * 0.4)
    local depth = card.cup * (DEPTH[card.depth] or 0.5)
    local cupEnd = rimT + depth
    local thrEnd = cupEnd + 2.5
    local exitR = thrR * 1.45
    local wall = math.max(1.2, card.cup * 0.11)
    local shankR = exitR + wall
    local shoulder = rimT + depth * 1.1           -- where the outside has narrowed to the stem
    local stemR = shankR * 1.25
    local shape = inst.shape

    local function inner(x)
        if x <= cupEnd then
            local t = (x - rimT) / depth
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
            local k
            if shape == "bowl" then
                k = math.sqrt(math.max(0, 1 - t * t))
            elseif shape == "funnel" then
                k = (1 - t) ^ 1.3
            else -- cornet: a V-ish cup, between the two
                k = (1 - t) ^ 0.75
            end
            return thrR + (cupR - thrR) * k
        elseif x <= thrEnd then
            return thrR
        end
        local t = (x - thrEnd) / math.max(1, L - thrEnd)
        return thrR + (exitR - thrR) * t
    end

    local function outer(x)
        local o
        if x <= shoulder then
            local t = (x - rimT) / math.max(0.1, shoulder - rimT)
            if t < 0 then t = 0 end
            local k = (1 + math.cos(math.pi * t)) / 2     -- 1 at the rim, 0 at the shoulder
            o = stemR + (cupR + rim - stemR) * k
        else
            local t = (x - shoulder) / math.max(1, L - shoulder)
            o = stemR + (shankR - stemR) * t
        end
        return math.max(o, inner(x) + wall * 0.6)
    end

    local function r(x)
        if x < 0 or x > L then return nil end
        if x <= rimT then
            -- the rim's rounded face: a half-round bead from the cup edge to the outer edge
            local c, h = cupR + rim / 2, rim / 2
            local u = 1 - x / rimT
            local f = math.sqrt(math.max(0, 1 - u * u))
            return c - h * f, c + h * f
        end
        return inner(x), outer(x)
    end

    return { length = L, r = r, cupR = cupR, rim = rim, thrR = thrR }
end

--- The scale (pixels per mm) for drawings in a box of w × h, the same for every card.
function M.scaleFor(w, h)
    return math.min(w / M.MAX_LENGTH, h / M.MAX_WIDTH)
end

--- Draw card's cross-section into bb, centred in the box (x, y, w, h), at scale s (pixels per mm).
function M.paint(bb, card, x, y, w, h, s, black, white)
    bb:paintRect(x, y, w, h, white)
    local p = M.profile(card)
    local len_px = p.length * s
    local x0 = math.floor(x + (w - len_px) / 2)
    local cy = math.floor(y + h / 2)
    for px = 0, math.floor(len_px) do
        local ri, ro = p.r(px / s)
        if ri then
            local a, b = math.floor(ri * s + 0.5), math.floor(ro * s + 0.5)
            if b > a then
                bb:paintRect(x0 + px, cy - b, 1, b - a, black)      -- upper half
                bb:paintRect(x0 + px, cy + a, 1, b - a, black)      -- lower half
            end
        end
    end
    -- the centre line, dashed
    local dash, gap = math.max(4, math.floor(s * 2)), math.max(3, math.floor(s * 1.2))
    local t = math.max(1, math.floor(s / 6))
    local px = x0 - math.floor(s * 2)
    local stop = x0 + len_px + math.floor(s * 2)
    while px < stop do
        bb:paintRect(px, cy - math.floor(t / 2), math.min(dash, stop - px), t, black)
        px = px + dash + gap
    end
end

return M
