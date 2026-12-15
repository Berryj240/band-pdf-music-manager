--[[--
Band Kingdoms: the game's data (terrain, units, buildings, techs). No code that draws or saves.

Moves are counted in half-moves (a unit with 1 move has 2 points), so a road can cost half
a move. A unit that still has all its moves can always enter one tile, whatever it costs.
]]

local _ = require("gettext")

local R = {}

R.MAP_W, R.MAP_H = 24, 16
R.MAX_UNITS = 30           -- per side; keeps an online game's state small (design: ~30)
R.MAX_TURNS = 70
R.MIN_CITY_DISTANCE = 3    -- hexes between cities
R.CITY_RADIUS = 2          -- tiles a city can work (19 hexes)
R.SIZE_CAP, R.SIZE_CAP_TEMPLE = 6, 8
R.BOAT_SPACE = 2

-- id = one letter (used in the map string and saves)
R.TERRAIN = {
    g = { name = _("Grassland"), food = 2, prod = 0, sci = 1, cost = 2, defence = 0 },
    p = { name = _("Plains"),    food = 1, prod = 1, sci = 1, cost = 2, defence = 0 },
    f = { name = _("Forest"),    food = 1, prod = 2, sci = 0, cost = 4, defence = 25 },
    h = { name = _("Hills"),     food = 1, prod = 1, sci = 0, cost = 4, defence = 50 },
    m = { name = _("Mountains"), food = 0, prod = 1, sci = 0, cost = 6, defence = 100 },
    w = { name = _("Water"),     food = 1, prod = 0, sci = 2, cost = 2, defence = 0, water = true },
}

-- Settlers' work: turns on open ground; forest, hills and mountains take twice as long.
R.WORK = {
    road = { name = _("Road"), turns = 2 },
    farm = { name = _("Farm"), turns = 4, on = { g = true, p = true } },
    mine = { name = _("Mine"), turns = 5, on = { h = true } },
}

R.UNIT_ORDER = { "settlers", "warriors", "archers", "spearmen", "horsemen", "catapult", "swordsmen", "knights", "boat" }
R.UNITS = {
    settlers  = { name = _("Settlers"),  letter = "S", attack = 0, defence = 1, moves = 1, cost = 24, settler = true },
    warriors  = { name = _("Warriors"),  letter = "W", attack = 1, defence = 1, moves = 1, cost = 10 },
    archers   = { name = _("Archers"),   letter = "A", attack = 3, defence = 2, moves = 1, cost = 30, needs = "bronze" },
    spearmen  = { name = _("Spearmen"),  letter = "P", attack = 1, defence = 3, moves = 1, cost = 20, needs = "bronze" },
    horsemen  = { name = _("Horsemen"),  letter = "H", attack = 2, defence = 1, moves = 2, cost = 20, needs = "horses" },
    catapult  = { name = _("Catapult"),  letter = "C", attack = 6, defence = 1, moves = 1, cost = 40, needs = "maths" },
    swordsmen = { name = _("Swordsmen"), letter = "X", attack = 4, defence = 2, moves = 1, cost = 40, needs = "iron" },
    knights   = { name = _("Knights"),   letter = "K", attack = 4, defence = 2, moves = 2, cost = 40, needs = "feudalism" },
    boat      = { name = _("Boat"),      letter = "B", attack = 1, defence = 1, moves = 3, cost = 40, needs = "sailing", sea = true },
}

R.BUILDING_ORDER = { "granary", "barracks", "walls", "temple", "library", "market" }
R.BUILDINGS = {
    granary  = { name = _("Granary"),    cost = 40, needs = "pottery",   says = _("Keeps half the food store when the city grows") },
    barracks = { name = _("Barracks"),   cost = 30,                      says = _("New units start as veterans (+50%)") },
    walls    = { name = _("City walls"), cost = 60, needs = "masonry",   says = _("+100% defence in the city") },
    temple   = { name = _("Temple"),     cost = 40, needs = "mysticism", says = _("The city can grow to size 8") },
    library  = { name = _("Library"),    cost = 60, needs = "writing",   says = _("+50% science") },
    market   = { name = _("Market"),     cost = 60, needs = "currency",  says = _("+50% production") },
}

R.TECH_ORDER = { "pottery", "bronze", "alphabet", "horses", "masonry", "sailing", "writing", "mysticism",
    "maths", "wheel", "iron", "currency", "construction", "literacy", "philosophy", "monarchy", "feudalism" }
R.TECHS = {
    pottery      = { name = _("Pottery"),          needs = {},                        gives = _("Granary") },
    bronze       = { name = _("Bronze Working"),   needs = {},                        gives = _("Archers, Spearmen") },
    alphabet     = { name = _("Alphabet"),         needs = {},                        gives = _("Leads to Writing") },
    horses       = { name = _("Horseback Riding"), needs = {},                        gives = _("Horsemen") },
    masonry      = { name = _("Masonry"),          needs = {},                        gives = _("City walls") },
    sailing      = { name = _("Sailing"),          needs = { "pottery" },             gives = _("Boats") },
    writing      = { name = _("Writing"),          needs = { "alphabet" },            gives = _("Library") },
    mysticism    = { name = _("Mysticism"),        needs = { "alphabet" },            gives = _("Temple") },
    maths        = { name = _("Mathematics"),      needs = { "alphabet", "masonry" }, gives = _("Catapult") },
    wheel        = { name = _("The Wheel"),        needs = { "horses" },              gives = _("Settlers build roads twice as fast") },
    iron         = { name = _("Iron Working"),     needs = { "bronze" },              gives = _("Swordsmen") },
    currency     = { name = _("Currency"),         needs = { "bronze" },              gives = _("Market") },
    construction = { name = _("Construction"),     needs = { "pottery", "currency" }, gives = _("City walls cost half") },
    literacy     = { name = _("Literacy"),         needs = { "writing" },             gives = _("+1 science in every city") },
    philosophy   = { name = _("Philosophy"),       needs = { "mysticism", "literacy" }, gives = _("+25% science") },
    monarchy     = { name = _("Monarchy"),         needs = { "mysticism", "currency" }, gives = _("+1 production in every city") },
    feudalism    = { name = _("Feudalism"),        needs = { "monarchy", "wheel" },   gives = _("Knights") },
}

--- Science needed for the next tech, when `known` techs are known already.
function R.techCost(known)
    return math.floor((6 + 6 * known + known * known) * 0.7)
end

--- Food needed to grow from `size`.
function R.growFood(size)
    return 4 + 3 * size
end

R.CITY_NAMES = {
    "Oakford", "Ashbury", "Thornwick", "Millbrook", "Hollowmere", "Redcliff", "Fenwick",
    "Larkhill", "Stonebridge", "Westerby", "Brackenham", "Kingsmoor", "Elmstead", "Harrowgate",
    "Copperton", "Wyndale", "Saltmarsh", "Greyhaven", "Brightwater", "Northam", "Foxley",
    "Ravensby", "Summerfield", "Highcombe", "Mistlow", "Pebbleton", "Cresswell", "Amberly",
    "Dunholm", "Wexcombe",
}

return R
