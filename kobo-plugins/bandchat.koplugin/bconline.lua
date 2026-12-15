--[[--
Band Chat & Games: games between band members on different Kobos, through the band website
(bmm/games.py). Ported from JBs Games' jbgonline.lua; here it knows no game's rules: each game
plugin supplies them (see main.lua, "A game plugin"). Opened from a game's submenu ("Against a
band member"), so each lobby shows one kind of game (self.type = the game's id), with a
reminder of anything waiting for you in the other kinds.

One screen with two views:
- the lobby: your games, challenges for you, open challenges ("anyone for…?"), your own
  challenges, and games that have just finished; ✚ New challenge (a named player or anyone);
  for a "band words" game (Hangman): words set for the whole band, and leaderboards;
- a game: the game plugin's own board (online view), with ◀ Lobby to go back.

Talks to the website ONLY while this screen is open (nothing runs while the music shows), in a
background process (bcnet.lua), so bad Wi-Fi never freezes the Kobo. A challenge nobody takes
up ends after 15 minutes; a game in progress ends after 7 days without a move (the website
decides). When the website can hold a question ("hold" in its reply), the Kobo asks "tell me
when something changes" and a move shows on the other Kobo within about a second.

A move is shown at once and sent straight away. If the connection is lost it waits
(koreader/settings/bandchat.lua, key "online" = { pending = { id, version, state, result } })
and goes at the next good exchange, including the next time the lobby is opened. The website
refuses a move made on an out-of-date board; the board then shows as it really is.
]]

local Blitbuffer = require("ffi/blitbuffer")
local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local LineWidget = require("ui/widget/linewidget")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local Net = require("bcnet")
local Player = require("bcplayer")
local NetworkMgr = require("ui/network/manager")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local GAMES_PATH = "/api/kobo/games"
local POLL_WAITING = 3      -- seconds between checks while waiting for the other player
local POLL_IDLE = 5         -- … otherwise (both only when the website can't hold a question)
local WAIT_SECONDS = 25     -- how long the website may hold "tell me when something changes" (1.1.0)
local REDRAW_AT_LEAST = 60  -- seconds: redraw now and then anyway, so "ends in" times stay right
local BACK_WAIT_SECONDS = 5

local Online = {}
Online.__index = Online

Online.rules = _([[Playing against other band members on their own devices (needs the internet).

Lobby:
• ✚ New challenge: pick a player, or "Anyone" for an open challenge any band member can take up. In some games (Chess, Draughts) you choose your colour.
• Hangman: ✚ Set a word for the whole band (or a random band word). Everyone plays their own go; fewest wrong letters wins. You see a word's leaderboard once you've finished it (the setter sees it all along). Words stay open 24 hours. Today's leaderboard adds up the day: 6 points for a word with no wrong letters, one less for each wrong letter, nothing if hanged, and 1 point to a setter for each of their words someone finished.
• Challenges for you: Accept or No thanks.
• Your games: tap Open to play.
• Some games (Chess, Draughts) have Offer draw. A draw offer stays until it's answered; making a move says no thanks.

A challenge nobody takes up ends after 15 minutes. A game in progress waits for the next move, even across engagements; it only ends by itself after 7 days with no move.

Your moves are sent straight away. With no connection a move waits and is sent as soon as the connection is back (while this screen is open). This screen only uses the internet while it's open: nothing runs while you're reading music.

Moves and challenges go under your name (⋯ → Your name, the same as in Band Sync Tool).]])

local function new_id()
    local chars = "abcdefghijklmnopqrstuvwxyz0123456789"
    local t = { "g", tostring(os.time()) }
    for _i = 1, 10 do
        local k = math.random(#chars)
        t[#t + 1] = chars:sub(k, k)
    end
    return table.concat(t)
end

--- opts.games = { [id] = info } for every installed game plugin that plays online, where info =
-- { id, name, mod (its game module), settings (its own LuaSettings), first/second (colour names
-- when the challenger chooses who starts), draws (offer draw), words (band words) };
-- opts.type = this lobby's game id.
function Online.new(settings, opts)
    local self = setmetatable({ settings = settings }, Online)
    self.info = opts.games or {}
    self.type = opts.type
    local s = settings:readSetting("online")
    self.s = type(s) == "table" and s or {}
    self.games = {}
    self.players = {}
    self.phase = "starting"
    math.randomseed(os.time() + math.floor((os.clock() * 1e6) % 1e6))
    return self
end

function Online:save()
    self.settings:saveSetting("online", self.s)
    self.settings:flush()
end

function Online:me()
    return Player.me()
end

function Online:typeName(gtype)
    local info = self.info[gtype]
    return info and info.name or gtype or "?"
end

--- A game where the challenger chooses who starts (chess, draughts).
function Online:picks(gtype)
    local info = self.info[gtype]
    return info ~= nil and info.first ~= nil
end

function Online:isWords(gtype)
    local info = self.info[gtype or self.type]
    return info ~= nil and info.words == true
end

function Online:refresh(mode)
    if self.frame and not self.stopped then
        self.drawn_key, self.drawn_at = self:drawKey(), os.time()
        local g = self.view and self:gameById(self.view)
        if self.view == "daily" then
            self.frame.title = T(_("%1: leaderboard"), self:typeName(self.type))
        elseif g and self.info[g.type] then
            self.frame.title = self:typeName(g.type)
        else
            self.frame.title = T(_("%1 (online)"), self:typeName(self.type))
        end
        self.frame:refresh(mode)
    end
end

function Online:gameById(id)
    for _i, g in ipairs(self.games) do
        if g.id == id then return g end
    end
end

---------------------------------------------------------------------------
-- Starting, stopping, going online (as Band chat)
---------------------------------------------------------------------------

function Online:start(frame)
    self.frame = frame
    self.stopped = false
    local cfg, err = Net.config()
    if not cfg then
        self.phase, self.problem = "setup", err
        return self:refresh()
    end
    self.cfg = cfg
    self:connect()
end

function Online:stop()
    self.stopped = true
    for _i, fn in ipairs({ self.poll_fn, self.waking_fn, self.back_timer }) do
        if fn then UIManager:unschedule(fn) end
    end
    for _i, job in ipairs({ self.job, self.check_job, self.names_job }) do
        if job then pcall(job.cancel) end
    end
    self.job, self.check_job, self.names_job = nil, nil, nil
    pcall(function() self:save() end)
end

function Online:connect()
    if self.stopped then return end
    if not NetworkMgr:isConnected() then
        self.phase = "nowifi"
        self:refresh()
        NetworkMgr:runWhenConnected(function()
            if not self.stopped then self:checkInternet() end
        end)
        return
    end
    self:checkInternet()
end

function Online:checkInternet()
    if self.stopped or self.check_job then return end
    self.phase = "checking"
    self:refresh()
    self.check_job = Net.run(Net.netcheck_task, function(status, err)
        self.check_job = nil
        if self.stopped then return end
        if status == "login" then
            self.phase = "login"
        elseif status == "none" then
            self.phase = "nointernet"
        else
            if err then logger.warn("Band Chat & Games online: internet check failed:", err) end
            self.phase = "online"
            self.link = "connecting"
            if not self:me() then
                self.phase = "noname"
            else
                self:poll()
            end
        end
        self:refresh()
    end, 30)
end

---------------------------------------------------------------------------
-- Talking to the website
---------------------------------------------------------------------------

function Online:schedulePoll(seconds)
    if self.stopped then return end
    if not self.poll_fn then self.poll_fn = function() self:poll() end end
    UIManager:unschedule(self.poll_fn)
    UIManager:scheduleIn(seconds, self.poll_fn)
end

--- One exchange: send `action` (or a waiting move), get the lobby back.
function Online:poll(action)
    if self.stopped or self.phase ~= "online" then return end
    if self.job then
        if self.job_waiting and (action or self.queued or self.s.pending) then
            -- A question is being held by the website: don't wait behind it, send this now.
            pcall(self.job.cancel)
            self.job, self.job_waiting = nil, false
        else
            if action then self.queued = action end
            self.poll_again = true
            return
        end
    end
    if self.poll_fn then UIManager:unschedule(self.poll_fn) end
    self.poll_again = false
    if not action and self.queued then action, self.queued = self.queued, nil end
    if not action and self.s.pending then action = self.s.pending end
    local body = { me = self:me(), action = action }
    local waiting = not action and self.hold_ok and self.tag ~= nil
    if waiting then
        body.since, body.wait = self.tag, WAIT_SECONDS
    end
    local timeouts = (not self.contacted and Net.FIRST) or (waiting and Net.LONG) or Net.NORMAL
    local cfg = self.cfg
    self.sent_action = action
    self.job_waiting = waiting
    self.job_started = os.time()
    self.job = Net.run(function()
        return Net.request_task(cfg, "POST", GAMES_PATH, body, timeouts)
    end, function(res, err)
        self.job, self.job_waiting = nil, false
        self:onReply(res, err, action, waiting)
    end, timeouts.total + 10)
    if not self.contacted then
        self.waking_fn = self.waking_fn or function()
            if self.job and not self.contacted and not self.stopped then
                self.link = "waking"
                self:redraw()
            end
        end
        UIManager:unschedule(self.waking_fn)
        UIManager:scheduleIn(6, self.waking_fn)
    end
end

--- Send something now (a challenge, accept, …): shown as "Sending…" until the reply.
function Online:act(action)
    if self.phase ~= "online" then return end
    self.busy = true
    self:refresh()
    self:poll(action)
end

--- KOReader's JSON reader turns null into a special value (a function): make those plain nil.
local function denull(t, depth)
    if type(t) ~= "table" or (depth or 0) > 20 then return t end
    for k, v in pairs(t) do
        if type(v) == "function" then t[k] = nil else denull(v, (depth or 0) + 1) end
    end
    return t
end
Online.denull = denull

--- The same game state? (Tables compared by content, keys in a fixed order.)
local function canon(v)
    if type(v) ~= "table" then return tostring(v) end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local parts = {}
    for _i, k in ipairs(keys) do
        local val = v[k]
        if val == nil then val = v[tonumber(k)] end
        parts[#parts + 1] = k .. "=" .. canon(val)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end
local function same_state(a, b)
    return type(a) == "table" and type(b) == "table" and canon(a) == canon(b)
end

--- What the screen shows, as text, leaving out the times that tick by (so a reply that
-- only has fresher "ends in" times doesn't cause a redraw).
function Online:drawKey()
    local games = {}
    for i, g in ipairs(self.games) do
        local c = {}
        for k, v in pairs(g) do
            if k ~= "expires_in" and k ~= "closes_in" and k ~= "age" then c[k] = v end
        end
        games[i] = c
    end
    return canon({ games = games, players = self.players, days = self.days, link = self.link or "",
                   busy = self.busy and 1 or 0, phase = self.phase, view = self.view or "",
                   pending = self.s.pending and 1 or 0 })
end
Online.same_state = same_state

--- Redraw only if something on the screen changed, or it's been a while.
function Online:redraw(mode)
    local key = self:drawKey()
    if key ~= self.drawn_key or not self.drawn_at or os.time() - self.drawn_at >= REDRAW_AT_LEAST then
        self:refresh(mode)
    end
end

--- Put the move (or Hangman letters) still on their way back onto the website's copy, when
-- that copy doesn't have them yet (a reply that left before the move was made). True if changed.
function Online:overlayPending()
    local p = self.s.pending
    if type(p) ~= "table" then return false end
    local g = self:gameById(p.id)
    if not g then return false end
    if p["do"] == "move" then
        if (tonumber(g.version) or 0) > (tonumber(p.version) or 0) then return false end -- the website has it
        self:applyMove(g, p)
        return true
    elseif p["do"] == "progress" then
        local have = type(g.mine) == "table" and type(g.mine.guessed) == "string" and g.mine.guessed or ""
        if #have >= #(p.guessed or "") then return false end
        local l = type(self.s.pending_local) == "table" and self.s.pending_local or {}
        self:applyProgress(g, p.guessed, l.wrong or 0, l.done)
        return true
    end
    return false
end

function Online:onReply(res, err, action, waited)
    if self.stopped then return end
    self.busy = false
    local data, message, kind
    if err then
        message, kind = "Could not reach the band website.", "network"
    else
        data, message, kind = Net.decode(res)
    end
    if data then
        denull(data)
        self.contacted = true
        self.link = "ok"
        self.checked_at = os.time()
        self.hold_ok = (tonumber(data.hold) or 0) > 0
        self.tag = type(data.tag) == "string" and data.tag or nil
        self.games = type(data.games) == "table" and data.games or {}
        self.players = type(data.players) == "table" and data.players or {}
        self.days = type(data.days) == "table" and data.days or self.days
        local r = data.result
        if action and r then
            if action == self.s.pending then
                self.s.pending = nil
                self.s.pending_local = nil
                self:save()
            end
            if not r.ok then
                local g = self:gameById(action.id)
                -- A move that already went through (the reply got lost last time): nothing to say.
                local already = action["do"] == "move" and g and same_state(g.state, action.state)
                if not already and r.error then
                    UIManager:show(InfoMessage:new{ text = r.error, timeout = 5 })
                end
            elseif r.game and (action["do"] == "accept") then
                self.view = r.game.id -- straight into the game you took up
            end
        end
        if self.s.pending then self:overlayPending() end
        if self.view and self.view ~= "daily" and not self:gameById(self.view) then
            self.view = nil
            UIManager:show(InfoMessage:new{ text = _("That game has gone (nobody played for a while, or it was withdrawn)."), timeout = 5 })
        end
        self:redraw()
        if self.back_go and not self.s.pending then return self.back_go() end
    elseif kind == "refused" then
        self.phase, self.problem = "setup", message
        self:refresh()
        return
    else
        logger.warn("Band Chat & Games online:", message)
        self.link = (kind == "network") and "lost" or "error"
        self.link_message = message
        -- An action other than a waiting move isn't retried by itself: say so.
        if action and action ~= self.s.pending then
            UIManager:show(InfoMessage:new{ text = T(_("That wasn't sent: %1"), message), timeout = 5 })
        end
        self:redraw()
    end
    if self.queued or self.poll_again then
        self:schedulePoll(0)
    elseif data and self.hold_ok and not self.s.pending then
        -- The website holds questions: ask again straight away, unless it answered a held
        -- question at once with nothing new (it was too busy to hold): then pause a little.
        local quick = waited and data.unchanged and os.time() - (self.job_started or 0) < 2
        self:schedulePoll(quick and POLL_WAITING or 0)
    else
        local g = self.view and self:gameById(self.view)
        local waiting = g and g.status == "active" and g.turn ~= self:me()
        self:schedulePoll((self.s.pending or waiting or self.back_go) and POLL_WAITING or POLL_IDLE)
    end
end

---------------------------------------------------------------------------
-- Your name (as Band chat)
---------------------------------------------------------------------------

function Online:choosePlayer(done)
    Player.choose(function(name)
        if name then done(name) end
        self:refresh()
    end)
end

function Online:nameChosen()
    if self.phase == "noname" then self.phase = "online" end
    self.games, self.view = {}, nil
    self:refresh()
    self:poll()
end

---------------------------------------------------------------------------
-- Things to do
---------------------------------------------------------------------------

function Online:opponent(g)
    local me = self:me()
    if g.players then
        return g.players[1] == me and g.players[2] or g.players[1]
    end
    if g.from == me then return g.to end
    return g.from
end

--- Who to challenge: a list of players plus "Anyone"; then done(name or nil).
function Online:chooseOpponent(title, done)
    local dialog
    local rows = { { {
        text = _("Anyone (an open challenge)"),
        callback = function() UIManager:close(dialog); done(nil) end,
    } } }
    for _i, name in ipairs(self.players) do
        table.insert(rows, { { text = name, callback = function() UIManager:close(dialog); done(name) end } })
    end
    table.insert(rows, { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } })
    dialog = ButtonDialog:new{ title = title, title_align = "center", buttons = rows }
    UIManager:show(dialog)
end

--- Chess: which colour do you want? done("me" = White, "them" = Black, "random").
function Online:chooseColour(who, done, gtype)
    local info = self.info[gtype]
    local dialog
    local function pick(first) UIManager:close(dialog); done(first) end
    dialog = ButtonDialog:new{
        title = who and T(_("%1 with %2: you play…"), info.name, who) or T(_("%1 (open challenge): you play…"), info.name),
        title_align = "center", width_factor = 0.6,
        buttons = {
            { { text = T(_("%1 (you move first)"), info.first), callback = function() pick("me") end } },
            { { text = info.second, callback = function() pick("them") end } },
            { { text = _("Either (decided by luck)"), callback = function() pick("random") end } },
            { { text = _("Cancel"), callback = function() UIManager:close(dialog) end } },
        },
    }
    UIManager:show(dialog)
end

--- Clean a typed Hangman word: capitals, letters/spaces/hyphens only. Returns word or nil + why.
function Online.cleanWord(text)
    local w = tostring(text or ""):upper():gsub("%s+", " "):gsub("^ ", ""):gsub(" $", "")
    if w:find("[^A-Z %-]") then return nil, _("Use letters only (spaces and hyphens are allowed).") end
    local letters = select(2, w:gsub("[A-Z]", ""))
    if letters < 3 then return nil, _("The word needs at least 3 letters.") end
    if #w > 30 then return nil, _("That's too long: 30 characters at most.") end
    return w
end

--- Hangman: set a word (typed, or a random band word) for `who` (nil = anyone). done(word, hint).
function Online:setWord(who, done)
    local dialog
    dialog = MultiInputDialog:new{
        title = _("Hangman: a word for the band to guess"),
        fields = {
            { text = "", hint = _("Word or short phrase") },
            { text = "", hint = _("Hint (optional), e.g. Instrument") },
        },
        buttons = { {
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dialog) end },
            { text = _("Random band word"), callback = function()
                UIManager:close(dialog)
                local info = self.info[self.type]
                local word, hint = info.mod.randomWord()
                done(word, hint)
            end },
            { text = _("Send"), is_enter_default = true, callback = function()
                local f = dialog:getFields()
                local word, why = Online.cleanWord(f[1])
                if not word then
                    UIManager:show(InfoMessage:new{ text = why, timeout = 3 })
                    return
                end
                UIManager:close(dialog)
                local hint = tostring(f[2] or ""):gsub("^%s+", ""):gsub("%s+$", "")
                done(word, hint:sub(1, 60))
            end },
        } },
    }
    UIManager:show(dialog)
    pcall(function() dialog:onShowKeyboard() end)
end

--- The starting state for a new game of `gtype` (the game plugin decides; `prev` = the last
-- game's state, for a rematch).
function Online:startState(gtype, prev)
    local info = self.info[gtype]
    if info and info.mod.onlineState then return info.mod.onlineState(info.settings, prev) end
    return {}
end

--- Send a challenge of this lobby's kind to `who` (nil = anyone), asking what the game needs.
function Online:challenge(gtype, who)
    local function send(first, state)
        self:act({ ["do"] = "challenge", type = gtype, id = new_id(), to = who, first = first, state = state })
    end
    if self:picks(gtype) then
        self:chooseColour(who, function(first) send(first, self:startState(gtype)) end, gtype)
    else
        send("random", self:startState(gtype))
    end
end

--- Hangman: set a word (or a random band word) for the whole band.
function Online:setBandWord()
    if self.phase ~= "online" then return end
    self:setWord(nil, function(word, hint)
        self:act({ ["do"] = "set_word", id = new_id(), word = word, hint = hint })
    end)
end

function Online:newChallenge()
    if self.phase ~= "online" then return end
    if self:isWords() then return self:setBandWord() end
    local gtype = self.type
    self:chooseOpponent(T(_("%1: challenge who?"), self:typeName(gtype)), function(who)
        self:challenge(gtype, who)
    end)
end

--- Play the same person again. Games where the challenger chooses who starts: colours swap.
function Online:rematch(g)
    local who = self:opponent(g)
    if self:picks(g.type) then
        local went_first = g.players and g.players[1] == self:me()
        self:act({ ["do"] = "challenge", type = g.type, id = new_id(), to = who,
                   first = went_first and "them" or "me", state = self:startState(g.type, g.state) })
    else
        self:challenge(g.type, who)
    end
end

function Online:canDraw(gtype)
    local info = self.info[gtype]
    return info ~= nil and info.draws == true
end

function Online:offerDraw(g)
    self:act({ ["do"] = "offer_draw", id = g.id })
end

function Online:answerDraw(g, accept)
    self:act({ ["do"] = "answer_draw", id = g.id, accept = accept and true or false })
end

function Online:resign(g)
    UIManager:show(ConfirmBox:new{
        text = T(_("Resign this game? %1 wins."), self:opponent(g) or "?"),
        ok_text = _("Resign"),
        ok_callback = function() self:act({ ["do"] = "resign", id = g.id }) end,
    })
end

--- Show a move on our copy of a game (when it's made, and again over any older reply).
function Online:applyMove(g, a)
    g.state = a.state
    g.version = (tonumber(a.version) or 0) + 1
    g.draw_offer = (g.draw_offer == self:me()) and g.draw_offer or nil
    if not a.keep_turn then g.turn = self:opponent(g) end
    if a.result then
        g.status = "over"
        g.result = a.result
        g.turn = nil
    end
end

--- Can you move in this game right now?
function Online:canMove(g)
    return g.status == "active" and g.turn == self:me() and not self.s.pending and not self.busy
end

--- A move made on the Kobo (any game): show it at once, send it, keep it until confirmed.
-- result = { winner = name | nil, reason } when the move ended the game. keep_turn: hangman.
function Online:sendMove(g, state, result, keep_turn)
    local action = { ["do"] = "move", id = g.id, version = g.version, state = state, result = result,
                     keep_turn = keep_turn and true or nil }
    self:applyMove(g, action)
    self.s.pending = action
    self:save()
    self:refresh(result and "full" or "ui")
    self:poll(action)
end

---------------------------------------------------------------------------
-- Leaving
---------------------------------------------------------------------------

--- A move still on its way: hold Back to music up to 5 s (a second tap goes at once).
function Online:beforeBack(frame, go)
    if not self.s.pending or self.phase ~= "online" then return false end
    self.back_go = go
    self.back_timer = function() go() end
    UIManager:scheduleIn(BACK_WAIT_SECONDS, self.back_timer)
    self:refresh()
    self:poll() -- a held question is cancelled so the move goes now
    return true
end

function Online:menuItems(frame)
    local g = self.view and self:gameById(self.view)
    if self.view == "daily" or (g and g.kind == "word") then
        local items = { { text = "◀  " .. _("Lobby"), callback = function() self.view = nil; self:refresh("full") end } }
        if g then
            table.insert(items, { text = _("This word's leaderboard"), callback = function() self.view_board = true; self:refresh("full") end })
        end
        table.insert(items, { text = _("Today's leaderboard"), callback = function() self.view = "daily"; self.daily = "today"; self:refresh("full") end })
        table.insert(items, { text = _("Check now"), callback = function() self:poll() end })
        return items
    end
    if g and self.vobj and self.vobj.menuItems then return self.vobj:menuItems(frame) end
    local items = {}
    if g then
        for _i, item in ipairs(self:gameMenuItems(g)) do table.insert(items, item) end
        return items
    end
    if self.phase == "online" then
        table.insert(items, { text = _("✚  New challenge"), callback = function() self:newChallenge() end })
        table.insert(items, { text = _("Check now"), callback = function() self:poll() end })
    end
    table.insert(items, {
        text = T(_("Your name: %1"), self:me() or _("not chosen")),
        callback = function() self:choosePlayer(function() self:nameChosen() end) end,
    })
    return items
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

--- Seconds left before the website ends it (from the last reply), or nil.
local function seconds_left(g, checked_at)
    if not g.expires_in then return nil end
    return math.max(0, g.expires_in - (os.time() - (checked_at or os.time())))
end

--- " (ends in 5 h)" for a game with under a day left, " (12 min left)" for a challenge, else "".
local function left_text(g, checked_at)
    local left = seconds_left(g, checked_at)
    if not left then return "" end
    if g.status == "challenge" then return T(_(" (%1 min left)"), math.max(1, math.ceil(left / 60))) end
    if left < 3600 then return T(_(" (ends in %1 min unless someone moves)"), math.max(1, math.ceil(left / 60))) end
    if left < 86400 then return T(_(" (ends in %1 h unless someone moves)"), math.ceil(left / 3600)) end
    return ""
end
Online.leftText = left_text

function Online:linkText()
    if self.back_go then return _("Sending your move… (tap Back to music again to go now)") end
    if self.s.pending then
        if self.link == "lost" then return _("No connection right now: your move will be sent when it's back.") end
        return _("Sending your move…")
    end
    if self.busy then return _("Sending…") end
    if self.link == "waking" then return _("Waking the band website up (this can take a minute)…") end
    if self.link == "connecting" then return _("Connecting…") end
    if self.link == "lost" then return _("No connection right now. Still trying…") end
    if self.link == "error" then return self.link_message or "" end
    return ""
end

function Online:buildProblem(w, h)
    local text, retry, name_button = "", true, false
    if self.phase == "starting" or self.phase == "checking" then
        text, retry = _("Checking the internet connection…"), false
    elseif self.phase == "nowifi" then
        text = _("Playing online needs the internet: Wi-Fi is off or not connected.\n\nTurn on Wi-Fi (or a phone hotspot) and tap Try again.")
    elseif self.phase == "login" then
        text = _("Playing online needs the internet.\n\nThis Wi-Fi wants you to log in first (a login page). Try another Wi-Fi or a phone hotspot.")
    elseif self.phase == "nointernet" then
        text = _("Playing online needs the internet.\n\nThe Wi-Fi is connected, but the internet can't be reached.")
    elseif self.phase == "noname" then
        text, retry, name_button = _("Who are you?\n\nChoose your name so other players know who they're playing."), false, true
    elseif self.phase == "setup" then
        text, retry = T(_("Playing online isn't available:\n\n%1"), self.problem or "?"), false
    end
    local group = VerticalGroup:new{
        align = "center",
        TextBoxWidget:new{ text = text, face = Font:getFace("cfont", 22), width = math.floor(w * 0.8), alignment = "center" },
    }
    local function big_button(label, cb)
        table.insert(group, VerticalSpan:new{ width = Size.padding.large * 3 })
        table.insert(group, Button:new{
            text = label, text_font_size = 22, text_font_bold = true,
            bordersize = Size.border.thick, radius = Size.radius.button, padding_h = Size.padding.large * 2,
            callback = cb, show_parent = self.frame,
        })
    end
    if retry then big_button(_("Try again"), function() self:connect() end) end
    if name_button then big_button(_("Choose your name"), function() self:choosePlayer(function() self:nameChosen() end) end) end
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, group }
end

--- Text for a challenge made to you.
function Online:challengeText(g)
    return T(_("%1 challenges you to %2"), g.from, self:typeName(g.type)) .. self:challengeExtra(g)
end

--- " (you'd be White)" for chess and draughts challenges.
function Online:challengeExtra(g)
    local info = self.info[g.type]
    if not self:picks(g.type) then return "" end
    if g.first == "me" then return " " .. T(_("(you'd be %1)"), info.second) end
    if g.first == "them" then return " " .. T(_("(you'd be %1)"), info.first) end
    return ""
end

--- Anything waiting for you in the other kinds of game: { count, type } of the first, or nil.
function Online:waitingElsewhere()
    local me = self:me()
    local count, first = 0, nil
    for _i, g in ipairs(self.games) do
        if g.type ~= self.type and self.info[g.type] then
            local needs = (g.status == "active" and g.turn == me) or (g.status == "challenge" and g.to == me)
                or (g.kind == "word" and g.status == "open" and not g.setter and not (g.mine and g.mine.done))
            if needs then
                count = count + 1
                first = first or g.type
            end
        end
    end
    if count > 0 then return count, first end
end

--- The lobby's rows: { text, gray, buttons = { {text, callback} } }, in the order shown.
--- "open for 5 h more" / "40 min more" for a word.
local function open_for(w)
    local left = w.closes_in or 0
    if left >= 3600 then return T(_("open for %1 h more"), math.floor(left / 3600)) end
    return T(_("open for %1 min more"), math.max(1, math.ceil(left / 60)))
end

local function ordinal(n)
    local suffix = "th"
    if n % 100 < 11 or n % 100 > 13 then
        suffix = ({ "st", "nd", "rd" })[n % 10] or "th"
    end
    return n .. suffix
end
Online.ordinal = ordinal

--- Your place on a word's board, e.g. "2nd of 5", or "".
function Online:placeText(w)
    for _i, r in ipairs(w.board or {}) do
        if r.name == self:me() and r.place then
            local n = 0
            for _j, x in ipairs(w.board) do if x.place then n = n + 1 end end
            return T(_("%1 of %2"), ordinal(r.place), n)
        end
    end
    return ""
end

--- Hangman's lobby rows: words to play, playing, your words, finished.
function Online:wordRows()
    local rows = { to_play = {}, playing = {}, mine = {}, done = {} }
    local function open_view(w, board)
        return function() self.view = w.id; self.view_board = board; self:refresh("full") end
    end
    for _i, w in ipairs(self.games) do
        if w.kind == "word" then
            local hint = (w.hint and w.hint ~= "") and (" · " .. w.hint) or ""
            local m = w.mine
            if w.setter then
                local playing = 0
                for _j, r in ipairs(w.board or {}) do if not r.done then playing = playing + 1 end end
                local state = w.status == "open" and open_for(w) or _("closed")
                local text = T(_("Your word %1%2: %3 played"), w.word, hint, w.played or 0)
                if playing > 0 then text = text .. T(_(", %1 playing now"), playing) end
                local buttons = { { text = _("Board"), callback = open_view(w, true) } }
                if w.status == "open" then
                    table.insert(buttons, { text = _("Close"), callback = function() self:closeWord(w) end })
                end
                table.insert(rows.mine, { text = text .. " · " .. state, gray = w.status ~= "open", buttons = buttons })
            elseif m and m.done then
                local how = m.done == "solved" and T(_("solved, %1 wrong"), m.wrong or 0) or _("hanged")
                local place = self:placeText(w)
                table.insert(rows.done, {
                    text = T(_("%1's word%2: %3"), w.from, hint, how) .. (place ~= "" and (" · " .. place) or "")
                        .. " · " .. T(_("%1 points"), w.points or 0),
                    gray = true,
                    buttons = { { text = _("Board"), callback = open_view(w, true) } },
                })
            elseif w.status ~= "open" then
                table.insert(rows.done, {
                    text = T(_("%1's word%2: closed before you finished"), w.from, hint), gray = true,
                    buttons = { { text = _("Board"), callback = open_view(w, true) } },
                })
            elseif m then
                table.insert(rows.playing, {
                    text = T(_("%1's word%2: %3 wrong so far"), w.from, hint, m.wrong or 0) .. " · " .. open_for(w),
                    bold = true,
                    buttons = { { text = _("Carry on"), callback = open_view(w, false) } },
                })
            else
                table.insert(rows.to_play, {
                    text = T(_("%1's word%2"), w.from, hint) .. " · " .. T(_("%1 played"), w.played or 0) .. " · " .. open_for(w),
                    bold = true,
                    buttons = { { text = _("Play"), callback = open_view(w, false) } },
                })
            end
        end
    end
    local out = {}
    local function section(title, list)
        if #list == 0 then return end
        table.insert(out, { heading = title })
        for _i, r in ipairs(list) do table.insert(out, r) end
    end
    section(_("Words to play"), rows.to_play)
    section(_("Playing"), rows.playing)
    section(_("Your words"), rows.mine)
    section(_("Finished"), rows.done)
    return out
end

function Online:closeWord(w)
    UIManager:show(ConfirmBox:new{
        text = T(_("Close your word %1 now? Nobody else will be able to play it."), w.word or ""),
        ok_text = _("Close it"),
        ok_callback = function() self:act({ ["do"] = "close_word", id = w.id }) end,
    })
end

function Online:canPlayWord(w)
    return w.status == "open" and not w.setter and not (w.mine and w.mine.done) and not self.s.pending and not self.busy
end

--- A letter played on a band word: show it at once, send all your letters so far.
function Online:applyProgress(w, guessed, wrong, done)
    if type(w.mine) ~= "table" then
        w.mine = {}
        w.played = (w.played or 0) + 1 -- you've just started it
    end
    w.mine.guessed, w.mine.wrong, w.mine.done = guessed, wrong, done
    if done then w.points = (done == "solved") and (6 - wrong) or 0 end
end

function Online:sendProgress(w, guessed, wrong, done)
    local action = { ["do"] = "progress", id = w.id, guessed = guessed }
    self:applyProgress(w, guessed, wrong, done)
    self.s.pending = action
    self.s.pending_local = { wrong = wrong, done = done }
    self:save()
    self:refresh(done and "full" or "ui")
    self:poll(action)
end

function Online:lobbyRows()
    if self:isWords() then return self:wordRows() end
    local me = self:me()
    local rows = { yours = {}, for_you = {}, open = {}, mine = {}, done = {} }
    for _i, g in ipairs(self.games) do
      if g.type == self.type then
        local name = self:typeName(g.type)
        local other = self:opponent(g)
        local ends = left_text(g, self.checked_at)
        if g.status == "active" then
            local whose = (g.turn == me) and _("your turn") or T(_("%1's turn"), g.turn or "?")
            if self:canDraw(g.type) and g.draw_offer == other then
                whose = whose .. " · " .. _("draw offered")
            end
            table.insert(rows.yours, {
                text = T(_("%1 with %2: %3"), name, other or "?", whose) .. ends,
                bold = g.turn == me,
                buttons = { { text = _("Open"), callback = function() self.view = g.id; self.last_square = nil; self:refresh("full") end } },
            })
        elseif g.status == "challenge" and g.to == me then
            table.insert(rows.for_you, {
                text = self:challengeText(g) .. ends,
                bold = true,
                buttons = {
                    { text = _("Accept"), callback = function() self:act({ ["do"] = "accept", id = g.id }) end },
                    { text = _("No thanks"), callback = function() self:act({ ["do"] = "decline", id = g.id }) end },
                },
            })
        elseif g.status == "challenge" and g.from ~= me then
            table.insert(rows.open, {
                text = T(_("%1: anyone for %2?"), g.from, name) .. self:challengeExtra(g) .. ends,
                buttons = { { text = _("Play"), callback = function() self:act({ ["do"] = "accept", id = g.id }) end } },
            })
        elseif g.status == "challenge" then
            table.insert(rows.mine, {
                text = (g.to and T(_("You challenged %1 to %2: waiting"), g.to, name) or T(_("Your open challenge (%1): waiting for anyone"), name)) .. ends,
                gray = true,
                buttons = { { text = _("Withdraw"), callback = function() self:act({ ["do"] = "withdraw", id = g.id }) end } },
            })
        else
            local r = g.result or {}
            local text
            if g.status == "expired" and r.reason == "not_taken" then
                text = g.to and T(_("%1 didn't take up your challenge (%2)"), g.to, name)
                    or T(_("Nobody took up your open challenge (%1)"), name)
            elseif g.status == "expired" then
                text = T(_("%1 with %2: ended, nobody moved for 7 days"), name, other or "?")
            elseif r.reason == "agreed" then
                text = T(_("%1 with %2: draw agreed"), name, other or "?")
            elseif r.reason == "resigned" then
                text = (r.winner == me) and T(_("%1 resigned: you win"), other or "?") or T(_("You resigned against %1"), other or "?")
            elseif r.winner == nil then
                text = T(_("%1 with %2: a draw"), name, other or "?")
            elseif r.winner == me then
                text = T(_("%1: you beat %2"), name, other or "?")
            else
                text = T(_("%1: %2 won"), name, other or "?")
            end
            local buttons = {}
            if g.players then
                table.insert(buttons, { text = _("See"), callback = function() self.view = g.id; self:refresh("full") end })
            end
            if other then table.insert(buttons, { text = _("Rematch"), callback = function() self:rematch(g) end }) end
            table.insert(rows.done, { text = text, gray = true, buttons = buttons })
        end
      end
    end
    local out = {}
    local function section(title, list)
        if #list == 0 then return end
        table.insert(out, { heading = title })
        for _i, r in ipairs(list) do table.insert(out, r) end
    end
    section(_("Challenges for you"), rows.for_you)
    section(_("Your games"), rows.yours)
    section(_("Open challenges"), rows.open)
    section(_("Your challenges"), rows.mine)
    section(_("Finished"), rows.done)
    return out
end

function Online:buildLobby(w, h)
    local m = Size.padding.large * 2
    local inner = w - 2 * m
    local key_h = Screen:scaleBySize(52)
    local gap = Size.padding.default
    local busy = self.busy or self.s.pending ~= nil
    local function button(text, cb, width, big)
        return Button:new{
            text = text, text_font_size = big and 22 or 18, text_font_bold = big or false,
            width = width, height = big and Screen:scaleBySize(60) or key_h,
            bordersize = big and Size.border.thick or Size.border.button, radius = Size.radius.button,
            enabled = not busy, callback = cb, show_parent = self.frame,
        }
    end
    local bottom
    if self:isWords() then
        local half = math.floor((inner - gap * 2) / 2)
        bottom = HorizontalGroup:new{
            button(_("✚  Set a word"), function() self:setBandWord() end, half, true),
            HorizontalSpan:new{ width = gap * 2 },
            button(_("Today's leaderboard"), function() self.view = "daily"; self.daily = "today"; self:refresh("full") end, half, true),
        }
    else
        bottom = HorizontalGroup:new{
            button(_("✚  New challenge"), function() self:newChallenge() end, math.floor(inner * 0.5), true),
        }
    end
    local status = TextBoxWidget:new{
        text = T(_("Playing as %1."), self:me() or "?") .. " " .. self:linkText(),
        face = Font:getFace("cfont", 18), width = inner, fgcolor = Blitbuffer.COLOR_DARK_GRAY,
    }
    -- "Also: your turn in 1 chess game" (other kinds of game are in their own lobbies)
    local also
    local n_else, type_else = self:waitingElsewhere()
    if n_else then
        local go = button(T(_("Go to %1"), self:typeName(type_else)), function()
            self.type = type_else
            self:refresh("full")
        end, Screen:scaleBySize(260))
        local text_w = inner - go:getSize().w - gap * 2
        also = HorizontalGroup:new{
            align = "center",
            TextBoxWidget:new{
                text = T(n_else == 1 and _("Also: 1 %2 game or challenge is waiting for you.")
                    or _("Also: %1 games or challenges in other games are waiting for you."), n_else, self:typeName(type_else):lower()),
                face = Font:getFace("cfont", 19), bold = true, width = text_w,
            },
            HorizontalSpan:new{ width = gap * 2 },
            go,
        }
    end
    local avail = h - 2 * m - bottom:getSize().h - status:getSize().h - 3 * gap - (also and (also:getSize().h + gap) or 0)
    local list = VerticalGroup:new{ align = "left" }
    local rows = self:lobbyRows()
    if #rows == 0 then
        table.insert(list, TextBoxWidget:new{
            text = self.link == "ok" and (self:isWords()
                    and _("No words to play at the moment.\n\nTap ✚ Set a word to give the band one.")
                    or T(_("No %1 games or challenges at the moment.\n\nTap ✚ New challenge to start one."), self:typeName(self.type):lower()))
                or _("Looking for games…"),
            face = Font:getFace("cfont", 21), width = inner,
        })
    end
    local used, shown = 0, 0
    for idx, r in ipairs(rows) do
        local widget
        if r.heading then
            widget = VerticalGroup:new{
                align = "left",
                VerticalSpan:new{ width = idx > 1 and gap * 2 or 0 },
                TextBoxWidget:new{ text = r.heading, face = Font:getFace("cfont", 18), bold = true, width = inner, fgcolor = Blitbuffer.COLOR_DARK_GRAY },
                LineWidget:new{ dimen = Geom:new{ w = inner, h = Size.line.medium }, background = Blitbuffer.COLOR_GRAY },
            }
        else
            local bw = Screen:scaleBySize(140)
            local btns = HorizontalGroup:new{ align = "center" }
            for j, b in ipairs(r.buttons) do
                if j > 1 then table.insert(btns, HorizontalSpan:new{ width = gap }) end
                table.insert(btns, button(b.text, b.callback, bw))
            end
            local text_w = inner - btns:getSize().w - gap * 2
            local tb = TextBoxWidget:new{
                text = r.text, face = Font:getFace("cfont", 20), bold = r.bold, width = text_w,
                fgcolor = r.gray and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
            }
            local hgt = math.max(tb:getSize().h, btns:getSize().h)
            widget = VerticalGroup:new{
                VerticalSpan:new{ width = gap },
                HorizontalGroup:new{
                    align = "center",
                    CenterContainer:new{ dimen = Geom:new{ w = text_w, h = hgt }, tb },
                    HorizontalSpan:new{ width = gap * 2 },
                    btns,
                },
            }
        end
        local hh = widget:getSize().h
        local more_h = Screen:scaleBySize(30)
        if used + hh > avail - ((idx < #rows) and more_h or 0) then
            local hidden = 0
            for k = idx, #rows do if not rows[k].heading then hidden = hidden + 1 end end
            if hidden > 0 then
                table.insert(list, TextBoxWidget:new{ text = T(_("…and %1 more"), hidden), face = Font:getFace("cfont", 18), width = inner, fgcolor = Blitbuffer.COLOR_DARK_GRAY })
            end
            break
        end
        table.insert(list, widget)
        used = used + hh
        shown = shown + 1
    end
    local filler = avail - list:getSize().h
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, list },
        VerticalSpan:new{ width = math.max(0, filler) + gap },
        also and HorizontalGroup:new{ HorizontalSpan:new{ width = m }, also } or VerticalSpan:new{ width = 0 },
        VerticalSpan:new{ width = also and gap or 0 },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, status },
        VerticalSpan:new{ width = gap },
        CenterContainer:new{ dimen = Geom:new{ w = w, h = bottom:getSize().h }, bottom },
    }
end

--- How a game the website ended (resigned, agreed draw, nobody moved) or a finished one reads.
function Online:endText(g)
    local me = self:me()
    local other = self:opponent(g) or "?"
    local r = g.result or {}
    if g.status == "expired" then return _("This game has ended: nobody moved for 7 days.") end
    if r.reason == "resigned" then
        return r.winner == me and T(_("%1 resigned: you win!"), other) or _("You resigned.")
    end
    if r.reason == "agreed" then return _("Draw agreed.") end
    if r.winner == nil then return _("A draw.") end
    return r.winner == me and _("You win!") or T(_("%1 wins this one."), other)
end

--- Connection and "ends in…" text for under a game.
function Online:infoText(g)
    local parts = {}
    local link = self:linkText()
    if link ~= "" then parts[#parts + 1] = link end
    local ends = g.status == "active" and left_text(g, self.checked_at) or ""
    if ends ~= "" then
        parts[#parts + 1] = (ends:gsub("^ %((.*)%)$", function(x) return x:sub(1, 1):upper() .. x:sub(2) .. "." end))
    end
    return table.concat(parts, " ")
end

--- The buttons under (or instead of the keyboard in) a game.
function Online:gameButtons(g)
    if g.kind == "word" then
        return {
            { text = "◀  " .. _("Lobby"), callback = function() self.view = nil; self:refresh("full") end },
            { text = _("Leaderboard"), callback = function() self.view_board = true; self:refresh("full") end },
        }
    end
    local busy = self.busy or self.s.pending ~= nil
    local me = self:me()
    local other = self:opponent(g)
    local lobby = { text = "◀  " .. _("Lobby"), callback = function() self.view = nil; self:refresh("full") end }
    if g.status ~= "active" then
        local list = { lobby }
        if g.players then
            table.insert(list, { text = _("Rematch"), enabled = not busy, callback = function() self:rematch(g); self.view = nil end })
        end
        return list
    end
    if self:canDraw(g.type) then
        if g.draw_offer == other then
            return {
                { text = _("Accept draw"), enabled = not busy, callback = function() self:answerDraw(g, true) end },
                { text = _("No thanks"), enabled = not busy, callback = function() self:answerDraw(g, false) end },
                lobby,
            }
        end
        return {
            lobby,
            { text = g.draw_offer == me and _("Draw offered") or _("Offer draw"),
              enabled = not busy and g.draw_offer ~= me, callback = function() self:offerDraw(g) end },
            { text = _("Resign"), enabled = not busy, callback = function() self:resign(g) end },
        }
    end
    return { lobby, { text = _("Resign"), enabled = not busy, callback = function() self:resign(g) end } }
end

--- ⋯ items while a game is open.
function Online:gameMenuItems(g)
    local items = { { text = "◀  " .. _("Lobby"), callback = function() self.view = nil; self:refresh("full") end } }
    if g.status == "active" and g.players then
        if self:canDraw(g.type) and g.draw_offer ~= self:me() then
            table.insert(items, { text = _("Offer a draw"), callback = function() self:offerDraw(g) end })
        end
        table.insert(items, { text = _("Resign"), callback = function() self:resign(g) end })
    end
    table.insert(items, { text = _("Check now"), callback = function() self:poll() end })
    return items
end

--- A list screen: title, a gray line, rows of text, buttons at the bottom (leaderboards).
function Online:buildList(w, h, title, sub, lines, buttons)
    local m = Size.padding.large * 2
    local inner = w - 2 * m
    local gap = Size.padding.default
    local key_h = Screen:scaleBySize(56)
    local row = HorizontalGroup:new{}
    local each = math.floor((inner - gap * 2 * (#buttons - 1)) / math.max(1, #buttons))
    for i, b in ipairs(buttons) do
        if i > 1 then table.insert(row, HorizontalSpan:new{ width = gap * 2 }) end
        table.insert(row, Button:new{
            text = b.text, text_font_size = 20, width = each, height = key_h,
            bordersize = Size.border.thick, radius = Size.radius.button,
            enabled = b.enabled ~= false, callback = b.callback, show_parent = self.frame,
        })
    end
    local group = VerticalGroup:new{
        align = "left",
        TextBoxWidget:new{ text = title, face = Font:getFace("cfont", 24), bold = true, width = inner },
        TextBoxWidget:new{ text = sub, face = Font:getFace("cfont", 18), width = inner, fgcolor = Blitbuffer.COLOR_DARK_GRAY },
        VerticalSpan:new{ width = gap * 2 },
        LineWidget:new{ dimen = Geom:new{ w = inner, h = Size.line.medium }, background = Blitbuffer.COLOR_GRAY },
    }
    local avail = h - 2 * m - group:getSize().h - row:getSize().h - gap * 3
    local used = 0
    for i, line in ipairs(lines) do
        local tb = TextBoxWidget:new{
            text = line.text, face = Font:getFace("cfont", 20), bold = line.bold, width = inner,
            fgcolor = line.gray and Blitbuffer.COLOR_DARK_GRAY or Blitbuffer.COLOR_BLACK,
        }
        local hh = tb:getSize().h + gap
        if used + hh > avail then
            tb:free()
            table.insert(group, TextBoxWidget:new{ text = T(_("…and %1 more"), #lines - i + 1), face = Font:getFace("cfont", 18), width = inner, fgcolor = Blitbuffer.COLOR_DARK_GRAY })
            used = used + Screen:scaleBySize(30)
            break
        end
        table.insert(group, VerticalSpan:new{ width = gap })
        table.insert(group, tb)
        used = used + hh
    end
    group:resetLayout() -- rows were added after it measured itself
    local filler = math.max(0, avail - used)
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = m },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, group },
        VerticalSpan:new{ width = filler + gap * 2 },
        HorizontalGroup:new{ HorizontalSpan:new{ width = m }, row },
    }
end

--- One word's leaderboard.
function Online:buildWordBoard(wd, w, h)
    local lobby = { text = "◀  " .. _("Lobby"), callback = function() self.view = nil; self.view_board = nil; self:refresh("full") end }
    local hint = (wd.hint and wd.hint ~= "") and (" (" .. wd.hint .. ")") or ""
    local title = wd.setter and T(_("Your word: %1%2"), wd.word, hint) or T(_("%1's word%2"), wd.from, hint)
    local finished = wd.mine and wd.mine.done
    if not wd.setter and (finished or wd.status ~= "open") then title = title .. ": " .. wd.word end
    local sub = (wd.status == "open" and open_for(wd) or _("Closed")) .. " · " .. T(_("%1 played"), wd.played or 0)
    if wd.day_label and wd.day_label ~= "" then sub = sub .. " · " .. T(_("set %1"), wd.day_label) end
    local lines = {}
    if not wd.board then
        table.insert(lines, { text = _("You'll see how everyone did once you've finished this word."), gray = true })
    end
    for _i, r in ipairs(wd.board or {}) do
        local text
        if r.done == "solved" then
            text = T(_("%1. %2: solved, %3 wrong (%4 points)"), r.place, r.name, r.wrong, 6 - r.wrong)
        elseif r.done == "hanged" then
            text = T(_("%1. %2: hanged (0 points)"), r.place, r.name)
        else
            text = T(_("%1: playing, %2 wrong so far"), r.name, r.wrong)
        end
        table.insert(lines, { text = text, bold = r.name == self:me(), gray = not r.done })
    end
    if wd.board and #wd.board == 0 then
        table.insert(lines, { text = _("Nobody has played it yet."), gray = true })
    end
    local buttons = { lobby }
    if wd.setter and wd.status == "open" then
        table.insert(buttons, { text = _("Close it now"), callback = function() self:closeWord(wd) end })
    end
    table.insert(buttons, { text = _("Today's leaderboard"), callback = function() self.view = "daily"; self.daily = "today"; self:refresh("full") end })
    return self:buildList(w, h, title, sub, lines, buttons)
end

--- The day's leaderboard (today or yesterday).
function Online:buildDaily(w, h)
    local which = self.daily == "yesterday" and "yesterday" or "today"
    local d = self.days and self.days[which]
    local title = (which == "today" and _("Today's leaderboard") or _("Yesterday's leaderboard"))
        .. ((d and d.label) and (" (" .. d.label .. ")") or "")
    local sub = _("6 points for a word solved with no wrong letters, 1 less for each wrong one, 0 if hanged; +1 to the setter for each of their words someone finished.")
    local lines = {}
    for _i, r in ipairs(d and d.rows or {}) do
        local parts = { T(r.points == 1 and _("%1. %2: 1 point") or _("%1. %2: %3 points"), r.place, r.name, r.points) }
        if (r.played or 0) > 0 then parts[#parts + 1] = T(_("%1 of %2 solved"), r.solved or 0, r.played) end
        if (r.set or 0) > 0 then parts[#parts + 1] = T(r.set == 1 and _("set 1 word") or _("set %1 words"), r.set) end
        table.insert(lines, { text = table.concat(parts, " · "), bold = r.name == self:me() })
    end
    if #lines == 0 then
        table.insert(lines, { text = which == "today" and _("No words finished yet today.") or _("No words were finished yesterday."), gray = true })
    end
    local other = which == "today" and "yesterday" or "today"
    return self:buildList(w, h, title, sub, lines, {
        { text = "◀  " .. _("Lobby"), callback = function() self.view = nil; self:refresh("full") end },
        { text = which == "today" and _("Yesterday") or _("Today"), callback = function() self.daily = other; self:refresh("full") end },
    })
end

--- The game plugin's screen for a game (or a band word), made afresh whenever the website's copy
-- changes (so a piece picked up stays picked up between checks).
function Online:viewObject(g)
    local key = table.concat({ g.id, tostring(g.version), g.status or "", tostring(g.draw_offer), tostring(g.turn),
        tostring(type(g.mine) == "table" and g.mine.guessed) }, "|")
    if self.vobj and self.vobj_key == key then
        self.vobj.online = g -- the same game, but keep pointing at the latest copy from the website
        return self.vobj
    end
    local info = self.info[g.type]
    if g.kind == "word" then
        self.vobj = info.mod.newBandWord(info.settings, self, g)
    else
        self.vobj = info.mod.newOnline(info.settings, self, g)
    end
    self.vobj_key = key
    return self.vobj
end

function Online:build(w, h, frame)
    self.frame = frame
    self.board = nil
    if self.phase ~= "online" then return self:buildProblem(w, h) end
    if self.view == "daily" then return self:buildDaily(w, h) end
    local g = self.view and self:gameById(self.view)
    if g and g.kind == "word" then
        if self.view_board or g.setter or g.status ~= "open" and not g.mine then
            self.vobj = nil
            return self:buildWordBoard(g, w, h)
        end
        local v = self:viewObject(g)
        local ok, content = xpcall(function() return v:build(w, h, frame) end, debug.traceback)
        if ok then return content end
        logger.warn("Band Chat & Games online: couldn't draw the word:", content)
        self.vobj, self.view = nil, nil
        return self:buildLobby(w, h)
    end
    if g and g.players and self.info[g.type] then
        local v = self:viewObject(g)
        local ok, content = xpcall(function() return v:build(w, h, frame) end, debug.traceback)
        if ok then return content end
        logger.warn("Band Chat & Games online: couldn't draw the game:", content)
        self.vobj = nil
        self.view = nil
    end
    self.vobj = nil
    return self:buildLobby(w, h)
end

return Online
