--[[--
Mouthpiece Showdown's cards: brass band mouthpieces from Denis Wick, Mercer & Barker, Vincent Bach, Alliance,
Warburton and Randefalk, and the decks they're dealt from. Pure Lua (no KOReader modules), so it can be tested on its own.

Where the numbers come from (checked 9 Dec 2026):
- Sizes (cup diameter, throat, rim width) are the makers' own published figures:
    Denis Wick: the cornet, flugelhorn, tenor horn, euphonium (Steven Mead), trombone and tuba spec tables
      (Denis Wick's comparison chart, as listed by Mouthpiece Express, Guitar Center and Thomann).
    Mercer & Barker: their specification sheet (soprano, cornet, flugel, tenor horn, baritone, euphonium,
      trombone, bass trombone, tuba), and Thomann's listings for the MB4-MvE, MB4.5-MW and MB2-F.
    Vincent Bach: the Bach Mouthpiece Manual. Bach gives cup diameters and throat drill sizes, but describes
      rims only in words ("medium wide"), so a Bach card's rim width is nil: shown "not published", and it
      loses that category (two nils tie). Bach tubas: the manual's standard tuba throat (as the 22's).
    Alliance: Alliance's own measures table (cup, depth, rim, throat for every model).
    Warburton: cornet tops are sold apart from backbores. Thomann gives each top's inner and outer cup
      diameter; rim width = (outer − inner) ÷ 2. The Philip Cobb tops have rounder rims and no outer
      diameter given, so their rim width is nil. Warburton publishes no throat for its tops (the
      throat is set by the backbore too), so every Warburton card's throat is nil.
- Prices: Thomann UK, silver plated, in pounds, as listed in December 2026. Prices change.
  A Warburton card's price = the top + Warburton's standard cornet backbore No. 7 (£69).
  Where Thomann's page gave no price, the same series' price is used (Bach tubas as the 22, Alliance
  Prestige tubas as the 2H, Alliance DC3 as the DC2/DC5, Wick horns as the 5, M&B horns and the GW5-B as
  their siblings).
- depth (Cup depth): our grading of each maker's own word on one five-step scale, 1 Shallow, 2 Medium-shallow,
  3 Medium, 4 Medium-deep, 5 Deep (Alliance "Standard" = Medium; Wick plain numbers vs "A" deeper; M&B
  horns graded by the Wick model M&B compares them with). A judgement, not a published figure. Deeper wins.

- Randefalk (0.4.0): cups and shanks are sold apart. Sizes from Randefalk's own pages and John Packer's
    (the UK dealer): "Rim Ø" = cup diameter, rim width = (outer Ø − rim Ø) ÷ 2 (the outer Ø is the top's,
    so a little wider than the rim's edge), throat = the bore of the shank: cornet, soprano and flugel the
    4.5 shank, horns the recommended shank, trombone/euphonium and tubas the bore given with each cup.
    The R3WV's cup is 16.50 (Randefalk's own page; one John Packer table says 16.80). The R2S and R3 are
    listed as euphonium, the R4 and R5 as trombone (Randefalk sells them as trombone/euphonium).
    Price = John Packer's silver cup + its shank: cornet, soprano, flugel £95 + £40; tenor horn £145 + £52;
    trombone/euphonium £170 + £65; tuba £145 + £69. Cup depth: Randefalk gives millimetres, not words;
    graded by us from those within each instrument (WU shallower than WV, the soprano R4WU very shallow).

Decks: a deck is a set of instruments (DECKS); "all" is every card.

To add a card: give it a new id (never reuse or change an id: games in progress are saved by id).
]]

local M = {}

-- Instruments: name, drawing shape, overall length (mm). Flats are written "b" (Eb, Bb): the ♭ sign comes
-- from a fallback font on Kobos and looks spaced out.
M.INSTRUMENTS = {
    soprano  = { name = "Soprano cornet", shape = "cornet", length = 72 },
    cornet   = { name = "Cornet",         shape = "cornet", length = 75 },
    flugel   = { name = "Flugelhorn",     shape = "funnel", length = 78 },
    horn     = { name = "Tenor horn",     shape = "funnel", length = 80 },
    baritone = { name = "Baritone",       shape = "bowl",   length = 88 },
    euph     = { name = "Euphonium",      shape = "bowl",   length = 90 },
    trombone = { name = "Trombone",       shape = "bowl",   length = 90 },
    btrom    = { name = "Bass trombone",  shape = "bowl",   length = 92 },
    ebbass   = { name = "Eb bass",        shape = "bowl",   length = 96 },
    bbbass   = { name = "Bb bass",        shape = "bowl",   length = 98 },
}

-- Cup depth grades, 1..5.
M.DEPTHS = { "Shallow", "Medium-shallow", "Medium", "Medium-deep", "Deep" }

-- The categories, in the order they're shown. high = true: the bigger value wins; false: the smaller.
M.CATEGORIES = {
    { key = "cup",    name = "Cup diameter", high = true },
    { key = "throat", name = "Throat",       high = true },
    { key = "rim",    name = "Rim width",    high = true },
    { key = "price",  name = "Price",        high = false, note = "cheapest wins" },
    { key = "depth",  name = "Cup depth",    high = true },
}

-- The decks, in the order they're offered. insts = nil: every card.
M.DECKS = {
    { id = "all",     name = "Standard",                          about = "every card, all mixed" },
    { id = "cornets", name = "Cornet, soprano and flugel",        insts = { "soprano", "cornet", "flugel" } },
    { id = "horns",   name = "Tenor horn",                        insts = { "horn" } },
    { id = "low",     name = "Trombone, euphonium and baritone",  insts = { "trombone", "btrom", "euph", "baritone" } },
    { id = "basses",  name = "Basses",                            insts = { "ebbass", "bbbass" } },
}

local W, MB, B, A, WB, R = "Denis Wick", "Mercer & Barker", "Vincent Bach", "Alliance", "Warburton", "Randefalk"

-- id, maker, model, nick (or nil), instrument, cup mm, throat mm (nil = not published), rim mm (nil = not
-- published), price £, depth 1..5
M.CARDS = {
    -- Denis Wick
    { id = "dw-s",     maker = W, model = "S",          inst = "soprano",  cup = 16.00, throat = 4.10, rim = 5.30, price = 52,  depth = 2 },
    { id = "dw-2b",    maker = W, model = "2B",         inst = "cornet",   cup = 17.00, throat = 4.27, rim = 4.92, price = 55,  depth = 3 },
    { id = "dw-4b",    maker = W, model = "4B",         inst = "cornet",   cup = 16.50, throat = 4.27, rim = 5.17, price = 60,  depth = 3 },
    { id = "dw-4fl",   maker = W, model = "4FL",        inst = "flugel",   cup = 16.50, throat = 4.58, rim = 5.17, price = 53,  depth = 5 },
    { id = "dw-th3",   maker = W, model = "3",          inst = "horn",     cup = 18.50, throat = 5.20, rim = 6.07, price = 53,  depth = 5 },
    { id = "dw-th1",   maker = W, model = "1",          inst = "horn",     cup = 19.50, throat = 5.20, rim = 5.82, price = 61,  depth = 4 },
    { id = "dw-th1a",  maker = W, model = "1A",         inst = "horn",     cup = 19.50, throat = 5.20, rim = 5.82, price = 61,  depth = 5 },
    { id = "dw-th2",   maker = W, model = "2",          inst = "horn",     cup = 19.00, throat = 5.20, rim = 5.82, price = 61,  depth = 4 },
    { id = "dw-th5",   maker = W, model = "5",          inst = "horn",     cup = 17.50, throat = 5.20, rim = 6.35, price = 61,  depth = 5 },
    { id = "dw-sm6u",  maker = W, model = "SM6U",       inst = "baritone", cup = 25.40, throat = 6.66, rim = 6.30, price = 111, depth = 3 },
    { id = "dw-sm3",   maker = W, model = "SM3",        inst = "euph",     cup = 26.40, throat = 7.38, rim = 6.80, price = 94,  depth = 5 },
    { id = "dw-sm4u",  maker = W, model = "SM4U",       inst = "euph",     cup = 26.00, throat = 7.40, rim = 6.30, price = 135, depth = 5 },
    { id = "dw-6bl",   maker = W, model = "6BL",        inst = "trombone", cup = 25.40, throat = 6.66, rim = 6.26, price = 69,  depth = 4 },
    { id = "dw-1al",   maker = W, model = "1AL",        inst = "btrom",    cup = 27.11, throat = 7.45, rim = 6.09, price = 69,  depth = 5 },
    { id = "dw-4l",    maker = W, model = "4L",         inst = "ebbass",   cup = 30.50, throat = 8.27, rim = 6.89, price = 107, depth = 5 },
    { id = "dw-5l",    maker = W, model = "5L",         inst = "ebbass",   cup = 30.00, throat = 7.89, rim = 7.14, price = 126, depth = 5 },
    { id = "dw-3l",    maker = W, model = "3L",         inst = "ebbass",   cup = 31.25, throat = 8.78, rim = 8.11, price = 126, depth = 5 },
    { id = "dw-2l",    maker = W, model = "2L",         inst = "bbbass",   cup = 32.00, throat = 8.45, rim = 7.73, price = 99,  depth = 5 },
    { id = "dw-1l",    maker = W, model = "1L",         inst = "bbbass",   cup = 32.50, throat = 8.43, rim = 7.48, price = 126, depth = 5 },
    -- Mercer & Barker
    { id = "mb-1pr",   maker = MB, model = "MB1-PR",    nick = "Paul Richards", inst = "soprano", cup = 16.25, throat = 4.00, rim = 5.78, price = 104, depth = 4 },
    { id = "mb-2c",    maker = MB, model = "MB2-C",     inst = "cornet",   cup = 17.00, throat = 4.60, rim = 4.95, price = 104, depth = 5 },
    { id = "mb-45mw",  maker = MB, model = "MB4.5-MW",  nick = "Mark Wilkinson", inst = "cornet", cup = 16.00, throat = 4.40, rim = 5.40, price = 104, depth = 5 },
    { id = "mb-2f",    maker = MB, model = "MB2-F",     inst = "flugel",   cup = 17.00, throat = 4.80, rim = 4.95, price = 119, depth = 5 },
    { id = "mb-3h",    maker = MB, model = "MB3-H",     inst = "horn",     cup = 18.50, throat = 5.20, rim = 6.25, price = 117, depth = 5 },
    { id = "mb-2h",    maker = MB, model = "MB2-H",     inst = "horn",     cup = 19.00, throat = 5.40, rim = 6.00, price = 117, depth = 5 },
    { id = "mb-1h",    maker = MB, model = "MB1-H",     inst = "horn",     cup = 19.50, throat = 5.40, rim = 6.00, price = 117, depth = 4 },
    { id = "mb-1asb",  maker = MB, model = "MB1A-SB",   inst = "horn",     cup = 19.50, throat = 5.40, rim = 6.10, price = 117, depth = 5 },
    { id = "mb-4h",    maker = MB, model = "MB4-H",     inst = "horn",     cup = 18.00, throat = 5.20, rim = 6.35, price = 117, depth = 5 },
    { id = "mb-gw4",   maker = MB, model = "GW4",       inst = "euph",     cup = 26.00, throat = 7.40, rim = 6.70, price = 157, depth = 3 },
    { id = "mb-gw5b",  maker = MB, model = "GW5-B",     inst = "baritone", cup = 25.70, throat = 7.40, rim = 6.85, price = 157, depth = 3 },
    { id = "mb-4mve",  maker = MB, model = "MB4-MvE",   nick = "Matthew van Emmerik", inst = "euph", cup = 25.90, throat = 6.75, rim = 7.30, price = 156, depth = 3 },
    { id = "mb-4gjp",  maker = MB, model = "MB4G-JP",   nick = "Dragon",   inst = "trombone", cup = 26.40, throat = 7.40, rim = 6.75, price = 156, depth = 4 },
    { id = "mb-5g",    maker = MB, model = "MB5G",      nick = "Raptor",   inst = "trombone", cup = 25.40, throat = 7.40, rim = 6.85, price = 156, depth = 4 },
    { id = "mb-1bt",   maker = MB, model = "MB1BT",     nick = "The Beast", inst = "btrom",   cup = 29.00, throat = 8.10, rim = 6.20, price = 156, depth = 5 },
    { id = "mb-1",     maker = MB, model = "MB1",       inst = "ebbass",   cup = 32.50, throat = 8.30, rim = 8.00, price = 180, depth = 5 },
    { id = "mb-3p",    maker = MB, model = "MB3",       nick = "Power",    inst = "bbbass",   cup = 31.55, throat = 9.00, rim = 8.00, price = 181, depth = 5 },
    { id = "mb-6",     maker = MB, model = "MB6",       nick = "Goliath",  inst = "bbbass",   cup = 33.50, throat = 8.30, rim = 7.75, price = 178, depth = 5 },
    -- Vincent Bach (rims not published)
    { id = "vb-3c",    maker = B, model = "3C",         inst = "cornet",   cup = 16.30, throat = 3.66, price = 58, depth = 3 },
    { id = "vb-2",     maker = B, model = "2",          inst = "cornet",   cup = 16.50, throat = 3.66, price = 64, depth = 5 },
    { id = "vb-3cfl",  maker = B, model = "3C",         inst = "flugel",   cup = 16.30, throat = 3.99, price = 51, depth = 5 },
    { id = "vb-12c",   maker = B, model = "12C",        inst = "baritone", cup = 24.50, throat = 5.85, price = 75, depth = 3 },
    { id = "vb-4",     maker = B, model = "4",          inst = "euph",     cup = 26.00, throat = 5.85, price = 83, depth = 3 },
    { id = "vb-65al",  maker = B, model = "6½AL",       inst = "trombone", cup = 25.40, throat = 6.63, price = 72, depth = 4 },
    { id = "vb-15g",   maker = B, model = "1½G",        inst = "btrom",    cup = 27.00, throat = 7.01, price = 80, depth = 5 },
    { id = "vb-22",    maker = B, model = "22",         inst = "ebbass",   cup = 31.60, throat = 8.33, price = 98, depth = 3 },
    { id = "vb-18",    maker = B, model = "18",         inst = "ebbass",   cup = 32.10, throat = 8.33, price = 98, depth = 3 },
    { id = "vb-24aw",  maker = B, model = "24AW",       inst = "bbbass",   cup = 31.25, throat = 8.33, price = 98, depth = 5 },
    { id = "vb-7",     maker = B, model = "7",          inst = "bbbass",   cup = 33.25, throat = 8.33, price = 98, depth = 3 },
    -- Alliance
    { id = "al-rm1",   maker = A, model = "RM1",        nick = "Richard Marshall", inst = "cornet", cup = 17.00, throat = 4.50, rim = 5.00, price = 74, depth = 5 },
    { id = "al-rm3a",  maker = A, model = "RM3A",       nick = "Richard Marshall", inst = "cornet", cup = 16.50, throat = 4.60, rim = 5.50, price = 82, depth = 1 },
    { id = "al-2a",    maker = A, model = "Prestige 2A", inst = "cornet",  cup = 16.75, throat = 4.50, rim = 5.00, price = 78, depth = 3 },
    { id = "al-2fl",   maker = A, model = "Prestige 2FL", inst = "flugel", cup = 17.00, throat = 4.60, rim = 5.00, price = 77, depth = 5 },
    { id = "al-jfl",   maker = A, model = "Prestige J", inst = "flugel",   cup = 16.50, throat = 4.60, rim = 5.00, price = 69, depth = 1 },
    { id = "al-th1",   maker = A, model = "Prestige 1", inst = "horn",     cup = 19.25, throat = 5.20, rim = 5.80, price = 87, depth = 5 },
    { id = "al-th2",   maker = A, model = "Prestige 2", inst = "horn",     cup = 19.00, throat = 5.20, rim = 5.80, price = 87, depth = 5 },
    { id = "al-th3",   maker = A, model = "Prestige 3", inst = "horn",     cup = 18.50, throat = 5.20, rim = 5.80, price = 87, depth = 5 },
    { id = "al-th3a",  maker = A, model = "Prestige 3A", inst = "horn",    cup = 18.50, throat = 5.20, rim = 5.80, price = 87, depth = 3 },
    { id = "al-of2",   maker = A, model = "OF2",        nick = "Owen Farr", inst = "horn",    cup = 19.00, throat = 5.20, rim = 5.80, price = 101, depth = 5 },
    { id = "al-of3",   maker = A, model = "OF3",        nick = "Owen Farr", inst = "horn",    cup = 18.75, throat = 5.20, rim = 5.75, price = 101, depth = 3 },
    { id = "al-dc2",   maker = A, model = "DC2",        nick = "David Childs", inst = "euph", cup = 26.40, throat = 7.40, rim = 6.70, price = 129, depth = 3 },
    { id = "al-dc3",   maker = A, model = "DC3",        nick = "David Childs", inst = "euph", cup = 26.00, throat = 7.45, rim = 6.73, price = 129, depth = 3 },
    { id = "al-dc5",   maker = A, model = "DC5",        nick = "David Childs", inst = "trombone", cup = 25.50, throat = 7.40, rim = 6.70, price = 129, depth = 3 },
    { id = "al-1h",    maker = A, model = "Prestige 1H", nick = "James Gourlay", inst = "bbbass", cup = 32.50, throat = 8.45, rim = 7.20, price = 175, depth = 5 },
    { id = "al-2h",    maker = A, model = "Prestige 2H", inst = "ebbass",  cup = 32.00, throat = 8.45, rim = 7.20, price = 175, depth = 5 },
    { id = "al-3a",    maker = A, model = "Prestige 3A", inst = "ebbass",  cup = 31.25, throat = 8.64, rim = 8.11, price = 175, depth = 3 },
    -- Warburton (top + No. 7 backbore; no throat published)
    { id = "wb-1",     maker = WB, model = "1MBC",      inst = "cornet",   cup = 17.50, rim = 5.25, price = 174, depth = 3 },
    { id = "wb-3",     maker = WB, model = "3MBC",      inst = "cornet",   cup = 17.00, rim = 5.20, price = 172, depth = 3 },
    { id = "wb-8",     maker = WB, model = "8MBC",      inst = "cornet",   cup = 15.75, rim = 5.48, price = 173, depth = 3 },
    { id = "wb-9",     maker = WB, model = "9MBC",      inst = "cornet",   cup = 15.50, rim = 5.60, price = 174, depth = 3 },
    { id = "wb-pc1",   maker = WB, model = "PC1MBC",    nick = "Philip Cobb", inst = "cornet", cup = 16.75, price = 190, depth = 3 },
    { id = "wb-pc2",   maker = WB, model = "PC2MBC",    nick = "Philip Cobb", inst = "cornet", cup = 16.50, price = 190, depth = 3 },
    -- Randefalk (0.4.0): cup + standard shank, sizes from Randefalk / John Packer (see the notes at the top)
    { id = "rf-r4wu",  maker = R, model = "R4WU",       inst = "soprano",  cup = 16.10, throat = 4.50, rim = 5.45, price = 135, depth = 1 },
    { id = "rf-r2wu",  maker = R, model = "R2WU",       inst = "cornet",   cup = 16.80, throat = 4.50, rim = 5.10, price = 135, depth = 3 },
    { id = "rf-r2wv",  maker = R, model = "R2WV",       inst = "cornet",   cup = 16.80, throat = 4.50, rim = 5.10, price = 135, depth = 4 },
    { id = "rf-r3wu",  maker = R, model = "R3WU",       inst = "cornet",   cup = 16.50, throat = 4.50, rim = 5.25, price = 135, depth = 3 },
    { id = "rf-r3wv",  maker = R, model = "R3WV",       inst = "cornet",   cup = 16.50, throat = 4.50, rim = 5.25, price = 135, depth = 4 },
    { id = "rf-r4wv",  maker = R, model = "R4WV",       inst = "cornet",   cup = 16.10, throat = 4.50, rim = 5.45, price = 135, depth = 3 },
    { id = "rf-gm",    maker = R, model = "GM",         inst = "flugel",   cup = 16.75, throat = 4.50, rim = 5.13, price = 135, depth = 4 },
    { id = "rf-g",     maker = R, model = "G",          inst = "flugel",   cup = 16.50, throat = 4.50, rim = 5.35, price = 135, depth = 3 },
    { id = "rf-th1",   maker = R, model = "R1",         inst = "horn",     cup = 19.20, throat = 5.25, rim = 5.85, price = 197, depth = 4 },
    { id = "rf-th2",   maker = R, model = "R2",         inst = "horn",     cup = 18.90, throat = 5.00, rim = 5.85, price = 197, depth = 4 },
    { id = "rf-r2s",   maker = R, model = "R2S",        inst = "euph",     cup = 26.40, throat = 7.60, rim = 6.55, price = 235, depth = 5 },
    { id = "rf-r3",    maker = R, model = "R3",         inst = "euph",     cup = 26.00, throat = 7.60, rim = 6.75, price = 235, depth = 5 },
    { id = "rf-r4",    maker = R, model = "R4",         inst = "trombone", cup = 25.70, throat = 7.10, rim = 6.90, price = 235, depth = 4 },
    { id = "rf-r5",    maker = R, model = "R5",         inst = "trombone", cup = 25.40, throat = 7.00, rim = 7.05, price = 235, depth = 3 },
    { id = "rf-r1x",   maker = R, model = "R1X",        inst = "bbbass",   cup = 33.40, throat = 8.20, rim = 7.80, price = 214, depth = 5 },
    { id = "rf-r15x",  maker = R, model = "R1.5X",      inst = "bbbass",   cup = 33.00, throat = 8.20, rim = 8.00, price = 214, depth = 5 },
    { id = "rf-r2x",   maker = R, model = "R2X",        inst = "ebbass",   cup = 32.30, throat = 8.00, rim = 8.00, price = 214, depth = 4 },
    { id = "rf-r3x",   maker = R, model = "R3X",        inst = "ebbass",   cup = 31.80, throat = 8.00, rim = 8.10, price = 214, depth = 3 },
    { id = "rf-r4sx",  maker = R, model = "R4SX",       inst = "ebbass",   cup = 31.00, throat = 8.00, rim = 8.50, price = 214, depth = 3 },
}

M.BY_ID = {}
for _i, c in ipairs(M.CARDS) do M.BY_ID[c.id] = c end

M.DECK_BY_ID = {}
for _i, d in ipairs(M.DECKS) do M.DECK_BY_ID[d.id] = d end

--- The card ids of a deck, in the list's order (nil for an unknown deck).
function M.deckIds(deck_id)
    local d = M.DECK_BY_ID[deck_id]
    if not d then return nil end
    local want
    if d.insts then
        want = {}
        for _i, k in ipairs(d.insts) do want[k] = true end
    end
    local ids = {}
    for _i, c in ipairs(M.CARDS) do
        if not want or want[c.inst] then table.insert(ids, c.id) end
    end
    return ids
end

--- The cards of a deck (a list), every card for an unknown deck.
function M.deckCards(deck_id)
    local ids = M.deckIds(deck_id)
    if not ids then return M.CARDS end
    local out = {}
    for _i, id in ipairs(ids) do table.insert(out, M.BY_ID[id]) end
    return out
end

function M.deckName(deck_id)
    local d = M.DECK_BY_ID[deck_id]
    return d and d.name or "?"
end

--- The sources, for the game's "Where the numbers come from".
M.SOURCES = [[Sizes are the makers' own published figures: Denis Wick's spec tables, Mercer & Barker's specification sheet, the Bach Mouthpiece Manual, Alliance's measures table, and Thomann's listings for Warburton tops, and Randefalk's and John Packer's pages for Randefalk. Bach describes rims only in words, and Warburton gives no throat for its tops (the backbore matters too), so those show "not published" and lose that category.

Prices: Thomann UK, silver plated, December 2026. Prices change. Warburton cards are priced as the top plus Warburton's standard No. 7 cornet backbore. A few prices Thomann didn't show are taken from the same series. Randefalk sells cups and shanks separately; its cards are priced as a silver cup plus a shank at John Packer.

Cup depth: each maker describes depth in its own words (Randefalk gives millimetres). We've put every mouthpiece on one scale, Shallow, Medium-shallow, Medium, Medium-deep, Deep, so it's our judgement rather than a published figure.

The drawings are made from each card's sizes. They're to scale with each other, but the cup shape is only approximate.]]

return M
