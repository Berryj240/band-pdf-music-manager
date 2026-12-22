"""Band Tools & Games' games in the Web Reader (9 Dec 2026, John; the band chat removed 17 Dec).

The Kobo game plugins keep their rules in plain Lua files with no KOReader parts (btttcore.lua and
the like). The Web Reader runs those same files in the browser (wasmoon, static/reader/vendor/), so
a Kobo player and a Web Reader player share one game state worked out by the same code, and draws
each game's screen itself in HTML. This file says which games the Web Reader has and which Lua
files each needs, and follows the band's choices on Site admin → Plugins: a game (or Band Tools &
Games itself) set to Not offered isn't in the Web Reader either. Metronome is here too (17 Dec 2026,
Web Reader 1.19.0: its timing rules are the Kobo's bmetcore.lua), and so are
Speech Timer, 80s Games and Kingdoms (22 Dec 2026, 1.20.0): everything the Kobos have.

To add a game to the Web Reader: its screen in static/reader/games.js (WR_GAMES; tools.js and
kingdoms.js add theirs with WRGames.add), any glue it needs
in static/reader/wrglue.lua, and a line here listing its pure Lua files (they're served to signed-in
devices only, as the stable Kobo copy).
"""

import re

from . import bandplugins

HUB = "bandchat.koplugin"   # Band Tools & Games (its folder keeps the old name)

# folder -> the game's id (as its band_game table and the website's lobby call it), name, Lua files
GAMES = {
    # tools first (as Band Tools & Games lists them on a Kobo)
    "bandmetronome.koplugin": {"id": "metronome", "name": "Metronome", "files": ["bmetcore.lua"], "tool": True},
    "bandspeech.koplugin": {"id": "speech", "name": "Speech Timer", "files": ["btmcore.lua"], "tool": True},
    "bandttt.koplugin": {"id": "ttt", "name": "Noughts and crosses", "files": ["btttcore.lua"]},
    "bandchess.koplugin": {"id": "chess", "name": "Chess", "files": ["bchesscore.lua", "bchessai.lua"]},
    "banddraughts.koplugin": {"id": "draughts", "name": "Draughts", "files": ["bdrcore.lua"]},
    "bandhangman.koplugin": {"id": "hangman", "name": "Hangman", "files": ["bhangcore.lua", "bhangwords.lua"]},
    "bandshowdown.koplugin": {"id": "showdown", "name": "Mouthpiece Showdown",
                              "files": ["bmpscards.lua", "bmpscore.lua", "bmpsdraw.lua"]},
    "bandkingdoms.koplugin": {"id": "kingdoms", "name": "Kingdoms",
                              "files": ["bkingrules.lua", "bkingmap.lua", "bkingcore.lua", "bkingai.lua",
                                        "bkingturn.lua", "bkingpack.lua"]},
    "band80s.koplugin": {"id": "eighties", "name": "80s Games",
                         "files": ["b80snakecore.lua", "b80invcore.lua", "b80blockscore.lua"]},
}

FILE_RE = re.compile(r"[a-z0-9_]+\.lua")


def offered():
    """{on: bool, games: [{id, folder, name, version, files}]} for the Web Reader. `chat` repeats `on`
    for Web Readers older than 1.18.0, which showed the games tile only with it."""
    plugins = {p["folder"]: p for p in bandplugins.kobo_manifest()["plugins"]}
    if HUB not in plugins:
        return {"on": False, "chat": False, "games": []}
    games = []
    for folder, g in GAMES.items():
        p = plugins.get(folder)
        if not p:
            continue
        have = {f["path"] for f in p.get("files") or []}
        if not all(f in have for f in g["files"]):
            continue
        games.append({"id": g["id"], "folder": folder, "name": g["name"], "version": p.get("version", ""),
                      "files": list(g["files"]), "tool": bool(g.get("tool"))})
    return {"on": True, "chat": True, "games": games}


def lua_path(folder, name):
    """The full path of one of a Web Reader game's Lua files, or None (anything else is refused)."""
    g = GAMES.get(folder)
    if not g or name not in g["files"] or not FILE_RE.fullmatch(name):
        return None
    return bandplugins.kobo_file_path(folder, name, "stable")
