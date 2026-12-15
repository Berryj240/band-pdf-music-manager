--[[--
Band Chat & Games: Band chat. Text messages to the whole band, under the name chosen on this
Kobo (Band Sync Tool's "Who are you?", shared with the music and marks). Ported from JBs Games.

    ┌──────────────────────────────────────────────────────────┐
    │ [◀ Back to music]          Band chat                 [⋯] │
    ├──────────────────────────────────────────────────────────┤
    │                     — Sat 24 Oct —                       │
    │ Alice  14:01 (written 13:21)                             │
    │ Running late, start without me                           │
    │ Bob   14:05 · waiting to send                             │
    │ OK!                                                      │
    │ (status line)                                            │
    │ [ ✎ Write a message ]  [ ▲ Older ]  [ ▼ Latest ]         │
    └──────────────────────────────────────────────────────────┘

How it behaves (John's rules, from JBs Games):
- Only talks to the website while this screen is open: checks every 10 s, in a background
  process (bcnet.lua), so the Kobo never freezes on bad Wi-Fi. Nothing runs while the
  music is showing.
- No internet when opened (Wi-Fi off, a login page, nothing answering): it says Band chat
  isn't available, with Try again.
- Internet lost while chatting: messages wait ("waiting to send") and go when it's back.
- Back to music with a message still waiting: tries for up to 5 s, then goes anyway (the
  message stays waiting). A second tap on Back to music goes at once.
- Messages still waiting from an earlier visit are never sent by surprise: the player is
  asked (Send them / Delete them / Decide later).
- Once a day it compares this Kobo's clock with the band's local time from the website and, if it's
  out by more than 2 minutes, offers to set it.
State: koreader/settings/bandchat.lua, key "chat" (see bcchatcore.lua).
]]

local Button = require("ui/widget/button")
local ButtonDialog = require("ui/widget/buttondialog")
local ButtonTable = require("ui/widget/buttontable")
local CenterContainer = require("ui/widget/container/centercontainer")
local ConfirmBox = require("ui/widget/confirmbox")
local Core = require("bcchatcore")
local Device = require("device")
local Font = require("ui/font")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InfoMessage = require("ui/widget/infomessage")
local InputContainer = require("ui/widget/container/inputcontainer")
local InputDialog = require("ui/widget/inputdialog")
local LeftContainer = require("ui/widget/container/leftcontainer")
local Net = require("bcnet")
local Player = require("bcplayer")
local NetworkMgr = require("ui/network/manager")
local Size = require("ui/size")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local logger = require("logger")
local Screen = Device.screen
local T = require("ffi/util").template
local _ = require("gettext")

local CHAT_PATH = "/api/kobo/chat"
local POLL_SECONDS = 10     -- between checks when the website can't hold a question
local WAIT_SECONDS = 25     -- how long the website may hold "tell me when a message comes" (1.1.0)
local BACK_WAIT_SECONDS = 5

local Chat = {}
Chat.__index = Chat

Chat.rules = _([[Band chat: messages to the whole band.

Write a message: type it and tap Send. It goes under your name (⋯ → Your name).

While this screen is open it checks for new messages every 10 seconds. Nothing is checked while you're reading music.

No internet? Messages wait ("waiting to send") and go as soon as the connection is back, while Band chat is open. If you go back to the music with a message waiting, it tries for up to 5 seconds first (tap Back to music again to go straight away).

Times are the band's local times, from the band website.]])

function Chat.new(settings)
    local self = setmetatable({ settings = settings }, Chat)
    self.s = Core.state(settings:readSetting("chat"))
    self.phase = "starting"
    self.offset = 0
    math.randomseed(os.time() + math.floor((os.clock() * 1e6) % 1e6))
    return self
end

function Chat:save()
    self.settings:saveSetting("chat", self.s)
    self.settings:flush()
end

function Chat:player()
    return Player.me()
end

function Chat:refresh(mode)
    if self.frame and not self.stopped then self.frame:refresh(mode) end
end

---------------------------------------------------------------------------
-- Starting, stopping, going online
---------------------------------------------------------------------------

function Chat:start(frame)
    self.frame = frame
    self.stopped = false
    -- Anything still waiting was written before the chat was last closed: ask before sending.
    self.ask_held = Core.hold_all(self.s) > 0
    local cfg, err = Net.config()
    if not cfg then
        self.phase, self.problem = "setup", err
        return self:refresh()
    end
    self.cfg = cfg
    self:connect()
end

function Chat:stop()
    self.stopped = true
    if self.poll_fn then UIManager:unschedule(self.poll_fn) end
    if self.waking_fn then UIManager:unschedule(self.waking_fn) end
    if self.back_timer then UIManager:unschedule(self.back_timer) end
    for _i, job in ipairs({ self.job, self.check_job, self.names_job }) do
        if job then pcall(job.cancel) end
    end
    self.job, self.check_job, self.names_job = nil, nil, nil
    pcall(function() self:save() end)
end

function Chat:connect()
    if self.stopped then return end
    if not NetworkMgr:isConnected() then
        self.phase = "nowifi"
        self:refresh()
        -- KOReader's usual "Turn on Wi-Fi?" (or turns it on, depending on its settings).
        NetworkMgr:runWhenConnected(function()
            if not self.stopped then self:checkInternet() end
        end)
        return
    end
    self:checkInternet()
end

function Chat:checkInternet()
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
            if err then logger.warn("Band Chat & Games chat: internet check failed:", err) end
            self.phase = "online"
            self.link = "connecting"
            self:poll()
        end
        self:refresh()
    end, 30)
end

---------------------------------------------------------------------------
-- Talking to the website
---------------------------------------------------------------------------

function Chat:schedulePoll(seconds)
    if self.stopped then return end
    if not self.poll_fn then self.poll_fn = function() self:poll() end end
    UIManager:unschedule(self.poll_fn)
    UIManager:scheduleIn(seconds, self.poll_fn)
end

function Chat:poll()
    if self.stopped or self.phase ~= "online" then return end
    if self.job then
        if self.job_waiting and Core.has_unsent(self.s) then
            -- The website is holding our question: don't wait behind it, send the message now.
            pcall(self.job.cancel)
            self.job, self.job_waiting = nil, false
        else
            self.poll_again = true
            return
        end
    end
    if self.poll_fn then UIManager:unschedule(self.poll_fn) end
    self.poll_again = false
    local outgoing = Core.outgoing(self.s, os.time())
    self.sending = {}
    for _i, item in ipairs(outgoing) do self.sending[item.id] = true end
    local body = { room = "band", cursor = self.s.cursor, send = outgoing }
    -- 1.1.0: with nothing to send, ask the website to hold the question until a message comes.
    local waiting = #outgoing == 0 and self.hold_ok and self.s.cursor ~= nil and self.s.cursor ~= ""
    if waiting then body.wait = WAIT_SECONDS end
    local timeouts = (not self.contacted and Net.FIRST) or (waiting and Net.LONG) or Net.NORMAL
    local cfg = self.cfg
    self.job_waiting = waiting
    self.job_started = os.time()
    self.job = Net.run(function()
        return Net.request_task(cfg, "POST", CHAT_PATH, body, timeouts)
    end, function(res, err)
        self.job, self.job_waiting = nil, false
        self:onReply(res, err, waiting)
    end, timeouts.total + 10)
    if #outgoing > 0 then self:refresh() end -- show "sending…"
    if not self.contacted then
        -- The website may be asleep (it wakes in about a minute). Say so if it's slow.
        self.waking_fn = self.waking_fn or function()
            if self.job and not self.contacted and not self.stopped then
                self.link = "waking"
                self:refresh()
            end
        end
        UIManager:unschedule(self.waking_fn)
        UIManager:scheduleIn(6, self.waking_fn)
    end
end

function Chat:onReply(res, err, waited)
    if self.stopped then return end
    self.sending = nil
    local data, message, kind
    if err then
        message, kind = "Could not reach the band website.", "network"
    else
        data, message, kind = Net.decode(res)
    end
    local old_link = self.link
    if data then
        self.contacted = true
        self.link = "ok"
        self.reply_at = os.time()
        self.hold_ok = (tonumber(data.hold) or 0) > 0
        local changed = Core.merge(self.s, data)
        self.last_changed = changed
        self:save()
        if changed or old_link ~= "ok" then self:refresh() end
        self:afterSuccess(data)
        if self.back_go and not Core.has_unsent(self.s) then
            return self.back_go() -- Back to music was waiting for this send
        end
    elseif kind == "refused" then
        self.phase, self.problem = "setup", message
        self:refresh()
        return
    else
        logger.warn("Band Chat & Games chat:", message)
        self.link = (kind == "network") and "lost" or "error"
        self.link_message = message
        self:refresh()
    end
    if self.poll_again or (self.back_go and Core.has_unsent(self.s)) then
        self:schedulePoll(self.back_go and 0.5 or 0)
    elseif data and self.hold_ok then
        -- The website holds questions: ask again straight away, unless it answered a held
        -- question at once with nothing new (too busy to hold): then pause a little.
        local quick = waited and not self.last_changed and os.time() - (self.job_started or 0) < 2
        self:schedulePoll(quick and 3 or 0)
    else
        self:schedulePoll(POLL_SECONDS)
    end
end

function Chat:afterSuccess(data)
    if self.dialog_open then return end
    if self.ask_held then
        self.ask_held = false
        if #Core.held(self.s) > 0 then return self:askAboutHeld() end
    end
    if Device:setDateTime() and type(data.now) == "table" and type(data.today) == "string" then
        local kobo = os.date("*t")
        if Core.clock_check(self.s, data.today, kobo, data.now) then
            self:save()
            self:askAboutClock(kobo, data.now)
        else
            self:save()
        end
    end
end

---------------------------------------------------------------------------
-- Questions
---------------------------------------------------------------------------

local function preview(text, n)
    text = text:gsub("\n", " ")
    if #text > n then text = text:sub(1, n):gsub("[\128-\255]*$", "") .. "…" end
    return text
end

function Chat:askAboutHeld()
    local held = Core.held(self.s)
    local lines = {}
    for i, item in ipairs(held) do
        if i > 3 then
            table.insert(lines, T(_("…and %1 more"), #held - 3))
            break
        end
        table.insert(lines, T("“%1” (%2)", preview(item.text, 60), os.date("%H:%M", item.written or os.time())))
    end
    local dialog
    local function close() UIManager:close(dialog); self.dialog_open = false end
    self.dialog_open = true
    dialog = ButtonDialog:new{
        title = T(#held == 1 and _("A message from earlier wasn't sent:\n\n%1\n\nSend it now?")
                                or _("%2 messages from earlier weren't sent:\n\n%1\n\nSend them now?"),
                  table.concat(lines, "\n"), #held),
        title_align = "center",
        buttons = {
            { { text = #held == 1 and _("Send it") or _("Send them"), callback = function()
                close()
                Core.release_held(self.s)
                self:save()
                self:refresh()
                self:poll()
            end } },
            { { text = #held == 1 and _("Delete it") or _("Delete them"), callback = function()
                close()
                Core.drop_held(self.s)
                self:save()
                self:refresh()
            end } },
            { { text = _("Decide later"), callback = function() close() end } },
        },
    }
    UIManager:show(dialog)
end

function Chat:askAboutClock(kobo, uk)
    self.dialog_open = true
    UIManager:show(ConfirmBox:new{
        text = T(_("This Kobo's clock says %1, but the band website says it's %2.\n\nSet the Kobo's clock?"),
            Core.hhmm(kobo), Core.hhmm(uk)),
        ok_text = _("Set the clock"),
        cancel_text = _("Not now"),
        ok_callback = function()
            self.dialog_open = false
            self:setClock(uk)
        end,
        cancel_callback = function() self.dialog_open = false end,
    })
end

function Chat:setClock(uk)
    -- The band's time now = the website's time + however long ago its answer came.
    local base = os.time{ year = uk.y, month = uk.m, day = uk.d, hour = uk.H, min = uk.M, sec = uk.S, isdst = false }
    local target = os.date("*t", base + math.max(0, os.time() - (self.reply_at or os.time())))
    local before = os.time()
    local ok = Device:setDateTime(target.year, target.month, target.day, target.hour, target.min, target.sec)
    if ok then
        Core.shift_written(self.s, os.time() - before)
        self:save()
        UIManager:show(InfoMessage:new{ text = T(_("The clock now says %1."), os.date("%H:%M")), timeout = 3 })
    else
        UIManager:show(InfoMessage:new{
            text = _("Couldn't set the clock. You can set it in KOReader's settings: Time and date."),
        })
    end
    self:refresh()
end

---------------------------------------------------------------------------
-- Writing
---------------------------------------------------------------------------

function Chat:choosePlayer(done)
    Player.choose(function(name)
        self:refresh()
        if name then done(name) end
    end)
end

function Chat:write()
    local name = self:player()
    if not name then
        return self:choosePlayer(function() self:write() end)
    end
    local dialog
    dialog = InputDialog:new{
        title = T(_("Message to the band from %1"), name),
        input = self.draft or "",
        input_hint = _("Type your message"),
        allow_newline = false,
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function()
                    self.draft = dialog:getInputText()
                    UIManager:close(dialog)
                end,
            },
            {
                text = _("Send"),
                is_enter_default = true,
                callback = function()
                    local text = dialog:getInputText() or ""
                    local item = Core.add(self.s, name, text, os.time())
                    if not item then return end -- nothing typed: keep the box open
                    self.draft = nil
                    UIManager:close(dialog)
                    self.offset = 0
                    self:save()
                    if #Core.clean_text(text) < #text:gsub("^%s+", ""):gsub("%s+$", "") then
                        UIManager:show(InfoMessage:new{
                            text = T(_("That was long, so only the first %1 letters were kept."), Core.MAX_TEXT),
                            timeout = 3,
                        })
                    end
                    self:refresh()
                    if self.phase == "online" then self:poll() end
                end,
            },
        } },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

---------------------------------------------------------------------------
-- Back to music
---------------------------------------------------------------------------

--- Hold Back to music for up to 5 s while a waiting message is sent.
function Chat:beforeBack(frame, go)
    if self.phase ~= "online" or not Core.has_unsent(self.s) then return false end
    self.back_go = go
    self.back_timer = function() go() end
    UIManager:scheduleIn(BACK_WAIT_SECONDS, self.back_timer)
    self:refresh()
    self:poll() -- a held question is cancelled so the message goes now
    return true
end

---------------------------------------------------------------------------
-- ⋯ menu
---------------------------------------------------------------------------

function Chat:menuItems(frame)
    local items = {}
    if self.phase == "online" then
        table.insert(items, { text = _("Check for messages now"), callback = function() self:poll() end })
    end
    table.insert(items, {
        text = T(_("Your name: %1"), self:player() or _("not chosen")),
        callback = function() self:choosePlayer(function() self:refresh() end) end,
    })
    if #self.s.outbox > 0 or #self.s.failed > 0 then
        table.insert(items, {
            text = _("Delete messages that weren't sent"),
            callback = function()
                UIManager:show(ConfirmBox:new{
                    text = T(_("Delete %1 message(s) that weren't sent?"), #self.s.outbox + #self.s.failed),
                    ok_text = _("Delete"),
                    ok_callback = function()
                        self.s.outbox, self.s.failed = {}, {}
                        self:save()
                        self:refresh()
                    end,
                })
            end,
        })
    end
    return items
end

---------------------------------------------------------------------------
-- Drawing
---------------------------------------------------------------------------

local function faces()
    return {
        text = Font:getFace("cfont", 20),
        head = Font:getFace("cfont", 16),
        day = Font:getFace("cfont", 16),
        status = Font:getFace("cfont", 17),
        big = Font:getFace("cfont", 24),
    }
end

--- The message area: also turns a swipe into Older / Latest.
local SwipeArea = InputContainer:extend{ chat = nil }

function SwipeArea:init()
    self.ges_events = {
        Swipe = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
    }
end

function SwipeArea:onSwipe(_arg, ges)
    if ges.direction == "south" then
        self.chat:older()
    elseif ges.direction == "north" then
        self.chat:latest()
    end
    return true
end

function Chat:older()
    if self.more_older then
        self.offset = self.offset + math.max(1, self.shown or 1)
        self:refresh()
    end
end

function Chat:latest()
    if self.offset > 0 then
        self.offset = 0
        self:refresh()
    end
end

function Chat:entryWidget(entry, width, f)
    local head, text
    if entry.kind == "msg" then
        local m = entry.msg
        head = (m.from or "?") .. "   " .. (m.at or "")
        if m.wrote then head = head .. "   " .. T(_("(written %1)"), m.wrote) end
        text = m.text or ""
    else
        local item = entry.item
        local when = os.date("%H:%M", item.written or os.time())
        local state
        if entry.kind == "failed" then
            state = T(_("not sent: %1"), item.error or "?")
        elseif item.held then
            state = _("not sent yet (from earlier)")
        elseif self.sending and self.sending[item.id] and self.job then
            state = _("sending…")
        else
            state = _("waiting to send")
        end
        head = (item.from or "?") .. "   " .. when .. "  ·  " .. state
        text = item.text or ""
    end
    return VerticalGroup:new{
        align = "left",
        TextWidget:new{ text = head, face = f.head, bold = true, max_width = width },
        TextBoxWidget:new{ text = text, face = f.text, width = width },
        VerticalSpan:new{ width = Size.padding.large },
    }
end

local function day_line(label, width, f)
    return CenterContainer:new{
        dimen = Geom:new{ w = width, h = Screen:scaleBySize(30) },
        TextWidget:new{ text = "—  " .. label .. "  —", face = f.day },
    }
end

function Chat:statusText()
    local waiting = #self.s.outbox
    if self.back_go then
        return _("Sending your message… (tap Back to music again to go now)")
    end
    if self.link == "waking" then
        return _("Connecting… the band website can take a minute to wake up.")
    elseif self.link == "connecting" then
        return _("Connecting…")
    elseif self.link == "lost" then
        if waiting > 0 then
            return _("No connection right now. Your messages will send when it's back. Still trying…")
        end
        return _("No connection right now. Still trying…")
    elseif self.link == "error" then
        return self.link_message or _("Something went wrong. Still trying…")
    end
    if self.offset > 0 then return _("Showing older messages. Swipe up or tap Latest for the newest.") end
    return ""
end

function Chat:buildProblem(w, h, f)
    local text, retry = "", true
    if self.phase == "starting" or self.phase == "checking" then
        text, retry = _("Checking the internet connection…"), false
    elseif self.phase == "nowifi" then
        text = _("Band chat isn't available: Wi-Fi is off or not connected.\n\nTurn on Wi-Fi (or a phone hotspot) and tap Try again.")
    elseif self.phase == "login" then
        text = _("Band chat isn't available: no internet.\n\nThis Wi-Fi wants you to log in first (a login page). Try another Wi-Fi or a phone hotspot.")
    elseif self.phase == "nointernet" then
        text = _("Band chat isn't available: no internet.\n\nThe Wi-Fi is connected, but the internet can't be reached.")
    elseif self.phase == "setup" then
        text = T(_("Band chat isn't available:\n\n%1"), self.problem or "?")
    end
    local waiting = #self.s.outbox
    if waiting > 0 then
        text = text .. "\n\n" .. T(waiting == 1 and _("1 message is waiting to send.") or _("%1 messages are waiting to send."), waiting)
    end
    local group = VerticalGroup:new{
        align = "center",
        TextBoxWidget:new{ text = text, face = f.big, width = math.floor(w * 0.8), alignment = "center" },
    }
    if retry and self.phase ~= "setup" then
        table.insert(group, VerticalSpan:new{ width = Size.padding.large * 3 })
        table.insert(group, Button:new{
            text = _("Try again"),
            text_font_size = 22,
            text_font_bold = true,
            bordersize = Size.border.thick,
            radius = Size.radius.button,
            padding_h = Size.padding.large * 2,
            callback = function() self:connect() end,
            show_parent = self.frame,
        })
    end
    return CenterContainer:new{ dimen = Geom:new{ w = w, h = h }, group }
end

function Chat:build(w, h, frame)
    self.frame = frame
    local f = faces()
    if self.phase ~= "online" then
        return self:buildProblem(w, h, f)
    end
    local pad = Size.padding.large * 2
    local inner = w - 2 * pad
    local function button_row(older_enabled)
        return ButtonTable:new{
            width = inner,
            buttons = { {
                { text = "✎  " .. _("Write a message"), font_bold = true, callback = function() self:write() end },
                { text = "▲  " .. _("Older"), enabled = older_enabled, callback = function() self:older() end },
                { text = "▼  " .. _("Latest"), enabled = self.offset > 0, callback = function() self:latest() end },
            } },
            zero_sep = true,
            show_parent = frame,
        }
    end
    local status = TextWidget:new{ text = self:statusText(), face = f.status, max_width = inner }
    local list_h = h - button_row(true):getSize().h - status:getSize().h - 3 * Size.padding.large

    -- Newest at the bottom: take entries from the newest (less offset) back while they fit.
    local timeline = Core.timeline(self.s)
    local last = #timeline - self.offset
    if last < 1 and #timeline > 0 then
        self.offset = 0
        last = #timeline
    end
    local function day_of(entry) return entry and (entry.kind == "msg" and entry.msg.day or "now") end
    local picked, used = {}, 0
    local top_divided = false
    local i = last
    while i >= 1 do
        local entry = timeline[i]
        local widget = self:entryWidget(entry, inner, f)
        local divider
        if entry.kind == "msg" and day_of(timeline[i - 1]) ~= entry.msg.day then
            divider = day_line(entry.msg.day_label or entry.msg.day, inner, f)
        end
        local need = widget:getSize().h + (divider and divider:getSize().h or 0)
        if used + need > list_h and #picked > 0 then break end
        table.insert(picked, 1, widget)
        if divider then table.insert(picked, 1, divider) end
        top_divided = divider ~= nil
        used = used + need
        i = i - 1
    end
    self.shown = last - i
    self.more_older = i >= 1
    -- Older messages above: still say which day the top one is from.
    local top = timeline[i + 1]
    if self.more_older and not top_divided and top and top.kind == "msg" then
        local divider = day_line(top.msg.day_label or top.msg.day, inner, f)
        if used + divider:getSize().h <= list_h then
            table.insert(picked, 1, divider)
            used = used + divider:getSize().h
        end
    end
    local buttons = button_row(self.more_older)

    local list = VerticalGroup:new{ align = "left" }
    if #timeline == 0 then
        table.insert(list, CenterContainer:new{
            dimen = Geom:new{ w = inner, h = list_h },
            TextWidget:new{ text = self.contacted and _("No messages yet. Write the first one!") or "", face = f.big },
        })
    else
        table.insert(list, VerticalSpan:new{ width = math.max(0, list_h - used) })
        for _j, wdg in ipairs(picked) do table.insert(list, wdg) end
    end
    local area = SwipeArea:new{
        chat = self,
        dimen = Geom:new{ w = w, h = list_h },
        LeftContainer:new{
            dimen = Geom:new{ w = w, h = list_h },
            HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, list },
        },
    }
    return VerticalGroup:new{
        align = "left",
        VerticalSpan:new{ width = Size.padding.large },
        area,
        HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, status },
        VerticalSpan:new{ width = Size.padding.large },
        HorizontalGroup:new{ HorizontalSpan:new{ width = pad }, buttons },
    }
end

return Chat
