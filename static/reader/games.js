/* Band Chat & Games in the Web Reader (9 Dec 2026, John): the Kobos' Band Chat & Games, in a browser.

   - The website says which games the band offers (GET /api/kobo/web-games: Site admin → Plugins' "Not offered"
     games, or Band Chat & Games itself, aren't here either) and sends each game's rule files.
   - Each game's RULES are the Kobo plugin's own pure Lua file (btttcore.lua and the like), run here unchanged in a
     Lua engine (wasmoon, Lua 5.4 in WebAssembly, static/reader/vendor/). So a Kobo player and a Web Reader player
     share one game state worked out by the same code. Each game's SCREEN is drawn here in HTML (WR_GAMES below).
   - Playing a band member goes through the same lobby as the Kobos (POST /api/kobo/games, bmm/games.py), Band chat
     through POST /api/kobo/chat (bmm/chat.py). Both only talk to the website while their screen is open; the
     website may hold a question until something changes ("hold"), so a move or message shows within a second.
   - Rule files and the engine are kept on the device at each sync, so games against the computer or two players on
     one device work with no signal.
   reader.js hands over its helpers as window.WRKit and calls WRGames.init / afterSync / tile / open. */
(function () {
  "use strict";
  var K = null;                                   // reader.js's helpers (window.WRKit)
  var DATA = "wr-data", LIST_KEY = "/reader/_data/games.json", LUA_PREFIX = "/reader/_lua/";
  var ENGINE = "/static/reader/vendor/wasmoon-1.16.0/";
  var GLUE = "/static/reader/wrglue.lua";         // the Web Reader's Lua around the rules (JSON, bit, thinking, glue)
  var WAIT = 25;                                  // seconds the website may hold "tell me when something changes"
  var G = {list: null, luaP: null, mods: {}};

  // What the Web Reader knows about each game it can show (the rules come from the Kobo plugin's Lua).
  var WR_GAMES = {
    ttt: {
      blurb: "Three in a row, against the computer, two players on this device, or another band member.",
      modes: ["computer", "two", "online"], module: true,
      open: function (game, mode) { return Ttt.open(game, mode); },
    },
    chess: {
      blurb: "Against the computer (six strengths), two players on this device, or another band member.",
      modes: ["computer", "two", "online"], first: "White", second: "Black", draws: true,
      open: function (game, mode) { return Chess.open(game, mode); },
    },
    draughts: {
      blurb: "English rules. Against the computer (five strengths), two players on this device, or another band member.",
      modes: ["computer", "two", "online"], first: "Black", second: "White", draws: true,
      open: function (game, mode) { return Draughts.open(game, mode); },
    },
    hangman: {
      blurb: "Guess the band word, one letter at a time; online, words set for the whole band, with leaderboards.",
      modes: ["computer", "online"], words: true,
      open: function (game, mode) { return Hangman.open(game, mode); },
    },
    showdown: {
      blurb: "A card game of brass band mouthpieces: pick the category your card wins. Against the computer or another band member.",
      modes: ["computer", "online"],
      open: function (game, mode) { return Showdown.open(game, mode); },
    },
  };

  function esc(s) { return K.esc(s); }
  function $(id) { return document.getElementById(id); }
  function sleep(ms) { return new Promise(function (r) { setTimeout(r, ms); }); }
  function newId(prefix) {
    var a = prefix + Date.now().toString(36);
    for (var i = 0; i < 10; i++) a += "abcdefghijklmnopqrstuvwxyz0123456789"[Math.floor(Math.random() * 36)];
    return a;
  }
  function bar(title, more) {
    return '<header class="wr-top"><button class="wr-btn icon" id="gm-back" aria-label="Back">◀</button>' +
      '<div class="title">' + title + "</div>" +
      (more ? '<button class="wr-btn icon" id="gm-more" aria-label="More">⋯</button>' : '<span class="wr-spacer"></span>') +
      "</header>";
  }
  function menu(items) {           // [{text, fn}] in a pop-up, plus Close
    var d = K.dialog(items.map(function (it, i) {
      return '<button class="wr-btn wide" data-i="' + i + '">' + esc(it.text) + "</button>";
    }).join("") + '<button class="wr-btn wide" data-close>Close</button>');
    d.onclick = function (ev) {
      var b = ev.target.closest && ev.target.closest("button");
      if (!b) return;
      d.remove();
      if (b.hasAttribute("data-i")) items[+b.getAttribute("data-i")].fn();
    };
  }
  function tell(text) {
    var d = K.dialog("<p>" + esc(text).replace(/\n/g, "<br>") + '</p><button class="wr-btn wide" data-close>OK</button>');
    d.querySelector("[data-close]").onclick = function () { d.remove(); };
  }

  // ------------------------------------------------------------------ kept on the device
  async function cacheGet(key, text) {
    if (typeof caches === "undefined") return null;
    try { var c = await caches.open(DATA); var r = await c.match(key); return r ? (text ? r.text() : r.json()) : null; }
    catch (e) { return null; }
  }
  async function cachePut(key, body, type) {
    if (typeof caches === "undefined") return;
    try { var c = await caches.open(DATA); await c.put(key, new Response(body, {headers: {"Content-Type": type}})); }
    catch (e) {}
  }

  // ------------------------------------------------------------------ which games, and their rule files
  async function init(kit) {
    K = kit;
    G.list = await cacheGet(LIST_KEY);
    if (G.list && K.S.view === "home") K.showHome();
    // a device that hasn't synced since Chat & Games came: ask once now, so the tile shows without waiting
    if (!G.list && K.get("key", "") && navigator.onLine) {
      afterSync().then(function () { if (K.S.view === "home") K.showHome(); }).catch(function () {});
    }
  }

  // After each sync: the band's list, and every game's rule files and the engine kept for playing with no signal.
  async function afterSync() {
    var d = await K.api("kobo/web-games");
    var list = {chat: !!d.chat, games: d.games || []};
    G.list = list;
    await cachePut(LIST_KEY, JSON.stringify(list), "application/json");
    var want = {};
    for (var i = 0; i < list.games.length; i++) {
      var g = list.games[i];
      for (var j = 0; j < g.files.length; j++) { want[luaKey(g, g.files[j])] = 1; await luaText(g, g.files[j]); }
    }
    try {          // old versions' files go
      var c = await caches.open(DATA);
      (await c.keys()).forEach(function (r) {
        var p = new URL(r.url).pathname + new URL(r.url).search;
        if (p.indexOf(LUA_PREFIX) === 0 && !want[p]) c.delete(r);
      });
    } catch (e) {}
    if (list.games.length) {   // the service worker keeps these (they never change at their address)
      fetch(ENGINE + "index.js").catch(function () {});
      fetch(ENGINE + "glue.wasm").catch(function () {});
      fetch(GLUE).catch(function () {});
    }
  }

  function luaKey(g, f) { return LUA_PREFIX + g.folder + "/" + f + "?v=" + encodeURIComponent(g.version || ""); }
  async function luaText(g, f) {
    var key = luaKey(g, f), have = await cacheGet(key, true);
    if (have != null) return have;
    var r;
    try {
      r = await fetch("/api/kobo/web-lua?folder=" + encodeURIComponent(g.folder) + "&file=" + encodeURIComponent(f),
        {headers: {"X-Kobo-Key": K.get("key", "")}, cache: "no-store"});
    } catch (e) { throw new Error("This game needs a signal the first time it's opened (or a sync), to fetch its rules."); }
    if (!r.ok) throw new Error("The band website didn't send this game's rules (" + r.status + ").");
    var t = await r.text();
    await cachePut(key, t, "text/plain; charset=utf-8");
    return t;
  }

  function loadScript(src) {
    return new Promise(function (ok, bad) {
      var s = document.createElement("script");
      s.src = src; s.onload = ok;
      s.onerror = function () { bad(new Error("The game engine couldn't be loaded: open games once with a signal.")); };
      document.head.appendChild(s);
    });
  }
  // One Lua engine for every game. The Kobo plugins' rule files use nothing of KOReader; gettext (translations) and
  // Lua 5.1's unpack are the only things they may expect that Lua 5.4 lacks.
  function engine() {
    if (G.luaP) return G.luaP;
    G.luaP = (async function () {
      if (!window.wasmoon) await loadScript(ENGINE + "index.js");
      var glue = await glueText();
      var lua = await new window.wasmoon.LuaFactory(ENGINE + "glue.wasm").createEngine();
      lua.global.set("__wr_now", function () { return performance.now() / 1000; });
      // doStringSync, not doString: wasmoon 1.16.0's async doString corrupts its memory after ~45 calls (9 Dec);
      // calling Lua functions from JS is fine (124,000 calls tested)
      lua.doStringSync('unpack = unpack or table.unpack\n' +
        'package.preload["gettext"] = function() return function(s) return s end end\n' +
        'function __wr_preload(name, src) package.preload[name] = function(...) return assert(load(src, "=" .. name))(...) end end');
      lua.doStringSync(glue);
      LUA.call = lua.global.get("__wr_call");
      LUA.start = lua.global.get("__wr_think_start");
      LUA.step = lua.global.get("__wr_think_step");
      LUA.stop = lua.global.get("__wr_think_stop");
      return lua;
    })();
    G.luaP.catch(function () { G.luaP = null; });
    return G.luaP;
  }
  // The Web Reader's own Lua (static/reader/wrglue.lua): kept by the service worker like the rest of the app.
  async function glueText() {
    var r;
    try { r = await fetch(GLUE); } catch (e) { throw new Error("The game engine couldn't be loaded: open games once with a signal."); }
    if (!r.ok) throw new Error("The game engine couldn't be loaded (" + r.status + ").");
    return r.text();
  }
  // A game's rules: its Lua files made ready to require. Noughts and crosses' screen uses its module straight
  // (only text goes in and out); the others go through wrglue.lua's glue with JSON (lc below), as their states
  // are tables, which wasmoon would hand to Lua as proxies rather than tables.
  async function rules(game) {
    if (G.mods[game.id]) return G.mods[game.id];
    var lua = await engine(), pre = lua.global.get("__wr_preload");
    for (var i = 0; i < game.files.length; i++) pre(game.files[i].replace(/\.lua$/, ""), await luaText(game, game.files[i]));
    var w = WR_GAMES[game.id] || {};
    var mod = w.module ? lua.doStringSync('return require("' + game.files[0].replace(/\.lua$/, "") + '")') : true;
    G.mods[game.id] = mod;
    return mod;
  }

  // wrglue.lua's WR.<name>(args…), with JSON both ways. Throws if the Lua failed.
  var LUA = {call: null, start: null, step: null, stop: null};
  function lc(name) {
    var args = Array.prototype.slice.call(arguments, 1);
    var r = JSON.parse(LUA.call(name, JSON.stringify(args)));
    if (r && r.error) throw new Error(r.error);
    return r;
  }
  // A computer player's search, in short slices so the screen keeps going (as the Kobos' bdrthink.lua).
  // Resolves to WR.<name>'s answer, or null if stopThinking() came first.
  var thinkRun = 0;
  function think(name, args, seconds) {
    var run = ++thinkRun;
    LUA.start(name, JSON.stringify(args), seconds);
    return new Promise(function (ok, bad) {
      function step() {
        if (run !== thinkRun) return ok(null);
        var r;
        try { r = JSON.parse(LUA.step()); } catch (e) { return bad(e); }
        if (r.state === "run") return setTimeout(step, 0);
        if (r.state === "done") return ok(r.result);
        bad(new Error(r.error || "The computer couldn't think."));
      }
      setTimeout(step, 0);
    });
  }
  function stopThinking() { thinkRun++; if (LUA.stop) try { LUA.stop(); } catch (e) {} }

  // ------------------------------------------------------------------ Home's tile and the games home
  function shown() { return !!(G.list && G.list.chat); }
  function tile() {
    if (!shown()) return "";
    return '<button class="wr-tile" id="h-games"><strong>Chat &amp; Games</strong><span>Band chat' +
      (G.list.games.length ? ", " + G.list.games.map(function (g) { return g.name.toLowerCase(); }).join(", ") : "") +
      "</span></button>";
  }
  function bindTile() { var b = $("h-games"); if (b) b.onclick = function () { showGamesHome(); }; }

  function needName(then) {
    if (K.player()) return true;
    K.setMsg("Choose your name first, so band members know who's chatting or playing.", "warn");
    K.showWho();
    return false;
  }

  function showGamesHome() {
    stopThinking();
    stopNet();
    Chat.stop();
    K.S.view = "games";
    var list = G.list || {chat: false, games: []};
    var tiles = '<button class="gm-tile" data-chat><strong>Band chat</strong><span>Messages to the whole band</span></button>';
    list.games.forEach(function (g, i) {
      var w = WR_GAMES[g.id];
      if (!w) return;
      tiles += '<button class="gm-tile" data-g="' + i + '"><strong>' + esc(g.name) + "</strong><span>" + esc(w.blurb) + "</span></button>";
    });
    K.screen('<div class="wr-screen">' + bar("Chat &amp; Games") + '<div class="wr-body gm-home">' + K.msgHtml() +
      '<div class="gm-tiles">' + tiles + "</div></div></div>");
    K.setMsg("");
    $("gm-back").onclick = function () { K.showHome(); };
    Array.prototype.forEach.call(document.querySelectorAll(".gm-tile"), function (b) {
      b.onclick = function () {
        if (b.hasAttribute("data-chat")) { if (needName()) Chat.open(); return; }
        chooseMode(list.games[+b.getAttribute("data-g")]);
      };
    });
  }

  function chooseMode(game) {
    var w = WR_GAMES[game.id], names = {computer: "Against the computer", two: "Two players on this device",
      online: w.words ? "Band words (online)" : "Against a band member (online)"};
    menu(w.modes.map(function (m) {
      return {text: names[m], fn: function () {
        if (m === "online") { if (needName()) Lobby.open(game); return; }
        w.open(game, m);
      }};
    }));
  }

  async function withRules(game, fn) {
    try { fn(await rules(game)); }
    catch (e) { K.setMsg(e.message || String(e), "warn"); showGamesHome(); }
  }

  // ------------------------------------------------------------------ talking to the website (chat and games)
  // A loop while a chat or lobby screen is open: asks "anything new since <tag>?" and may be held by the website
  // until something changes. An action (a move, a message) aborts the held question so it goes straight away.
  function Net(path, buildBody, onReply, onTrouble) {
    this.path = path; this.build = buildBody; this.onReply = onReply; this.onTrouble = onTrouble;
    this.on = false; this.ctl = null; this.hold = false; this.run = 0;
  }
  Net.prototype.start = function () { this.on = true; this.run++; this.loop(this.run); };
  Net.prototype.stop = function () { this.on = false; this.run++; if (this.ctl) this.ctl.abort(); };
  Net.prototype.now = function () { if (this.ctl) this.ctl.abort(); };   // stop waiting: send / ask now
  Net.prototype.loop = async function (run) {
    var me = this, trouble = 0;
    while (me.on && me.run === run) {
      var body = me.build(me.hold), t0 = Date.now(), ctl = new AbortController();
      me.ctl = ctl;
      try {
        var d = await K.api(me.path, body, ctl.signal);
        if (me.run !== run) return;
        me.hold = (d.hold || 0) > 0;
        trouble = 0;
        me.onReply(d, body);
        // the website couldn't hold the question (busy) or can't hold at all: a pause before asking again
        if (!me.hold) await sleep(5000);
        else if (body.wait && Date.now() - t0 < 1500 && d.unchanged !== false && !(d.messages && d.messages.length)) await sleep(3000);
      } catch (e) {
        if (me.run !== run) return;
        if (e.name === "AbortError") continue;
        trouble++;
        me.onTrouble(e);
        if (e.code === "signed_out") { me.stop(); return; }
        await sleep(Math.min(15000, 3000 * trouble));
      } finally { if (me.ctl === ctl) me.ctl = null; }
    }
  };

  // ------------------------------------------------------------------ Band chat (bcchat / bcchatcore on the Kobos)
  // Saved (localStorage wr.chat): {cursor, messages [the website's messages, oldest first, at most 150],
  // outbox [{id, from, text, written, held}], failed [{…, error}]}. Messages left waiting when Band chat was closed
  // are "held": never sent by surprise, the player is asked next time.
  var Chat = (function () {
    var MAX_KEEP = 150, MAX_TEXT = 500, MAX_SEND = 20;
    var s = null, net = null, link = "", scrolled = false;
    function load() {
      s = K.get("chat", null) || {};
      ["messages", "outbox", "failed"].forEach(function (k) { if (!Array.isArray(s[k])) s[k] = []; });
      if (typeof s.cursor !== "string") s.cursor = "";
    }
    function save() { K.put("chat", s); }
    function clean(text) {
      text = String(text || "").replace(/\r\n?/g, "\n").replace(/[\u0000-\u0009\u000b-\u001f\u007f]/g, "")
        .replace(/\n{3,}/g, "\n\n").trim();
      var chars = Array.from(text);
      return chars.length > MAX_TEXT ? chars.slice(0, MAX_TEXT).join("").trim() : text;
    }
    function outgoing() {
      var now = Math.floor(Date.now() / 1000);
      return s.outbox.filter(function (m) { return !m.held; }).slice(0, MAX_SEND).map(function (m) {
        return {id: m.id, from: m.from, text: m.text, age: Math.max(0, now - (m.written || now))};
      });
    }
    function merge(reply) {
      var known = {};
      if (reply.reset) s.messages = [];
      s.messages.forEach(function (m) { known[m.id] = 1; });
      (reply.messages || []).forEach(function (m) { if (m && m.id && !known[m.id]) { known[m.id] = 1; s.messages.push(m); } });
      var done = {}, refused = {};
      (reply.results || []).forEach(function (r) {
        if (!r || !r.id) return;
        if (r.ok) { done[r.id] = 1; if (r.message && !known[r.id]) { known[r.id] = 1; s.messages.push(r.message); } }
        else refused[r.id] = r.error || "Not sent.";
      });
      s.messages.sort(function (a, b) { return (a.t || 0) - (b.t || 0); });
      while (s.messages.length > MAX_KEEP) s.messages.shift();
      s.outbox = s.outbox.filter(function (m) {
        if (done[m.id] || known[m.id]) return false;
        if (refused[m.id]) { m.error = refused[m.id]; delete m.held; s.failed.push(m); return false; }
        return true;
      });
      if (typeof reply.cursor === "string") s.cursor = reply.cursor;
      save();
    }
    function open() {
      load();
      K.S.view = "chat";
      scrolled = false; link = "Connecting…";
      K.screen('<div class="wr-screen">' + bar("Band chat", true) +
        '<div class="ch-list" id="ch-list" aria-live="polite"></div><div class="ch-link muted" id="ch-link"></div>' +
        '<form class="ch-compose" id="ch-form"><textarea class="wr-input text" id="ch-text" rows="2" maxlength="600" ' +
        'placeholder="Write a message to the band" aria-label="Message"></textarea>' +
        '<button class="wr-btn go" id="ch-send" type="submit">Send</button></form></div>');
      $("gm-back").onclick = function () { stop(); showGamesHome(); };
      $("gm-more").onclick = function () {
        menu([{text: "Check now", fn: function () { if (net) net.now(); }},
              {text: "How Band chat works", fn: function () {
                tell("Messages go to the whole band, under your name (" + K.player() + "). With no signal they wait " +
                  "(\"waiting to send\") and go as soon as the signal is back, while Band chat is open. Band chat only " +
                  "uses the internet while it's open.");
              }}]);
      };
      $("ch-form").onsubmit = function (ev) { ev.preventDefault(); send(); };
      $("ch-text").onkeydown = function (ev) {
        if (ev.key === "Enter" && !ev.shiftKey && !ev.isComposing) { ev.preventDefault(); send(); }
      };
      draw();
      var held = s.outbox.filter(function (m) { return m.held; });
      if (held.length) askHeld(held.length);
      net = new Net("kobo/chat", function (hold) {
        var out = outgoing(), body = {cursor: s.cursor, send: out};
        if (!out.length && hold && s.cursor) body.wait = WAIT;
        return body;
      }, function (d) { link = ""; merge(d); draw(); }, function (e) {
        link = e.offline ? "No signal right now. Still trying…" : e.message; drawLink();
      });
      net.start();
    }
    function askHeld(n) {
      var d = K.dialog("<p>" + n + (n === 1 ? " message was" : " messages were") + " written here last time but not sent. " +
        "Send them now?</p><div class=\"actions\"><button class=\"wr-btn go\" data-a=\"send\">Send them</button>" +
        '<button class="wr-btn" data-a="drop">Delete them</button><button class="wr-btn" data-a="later">Decide later</button></div>');
      d.onclick = function (ev) {
        var b = ev.target.closest && ev.target.closest("[data-a]");
        if (!b) return;
        d.remove();
        var a = b.getAttribute("data-a");
        if (a === "send") s.outbox.forEach(function (m) { delete m.held; });
        if (a === "drop") s.outbox = s.outbox.filter(function (m) { return !m.held; });
        save(); draw();
        if (a === "send" && net) net.now();
      };
    }
    function send() {
      var t = $("ch-text"), text = clean(t.value);
      if (!text) return;
      s.outbox.push({id: newId("web-"), from: K.player(), text: text, written: Math.floor(Date.now() / 1000)});
      save();
      t.value = "";
      scrolled = false;
      draw();
      if (net) net.now();
    }
    function stop() {
      if (net) net.stop();
      net = null;
      if (s && s.outbox.length) { s.outbox.forEach(function (m) { m.held = true; }); save(); }
    }
    function drawLink() {
      var el = $("ch-link");
      if (el) el.textContent = link || (s.outbox.some(function (m) { return !m.held; }) ? "Sending…" : "");
    }
    function draw() {
      var el = $("ch-list");
      if (!el) return;
      var atEnd = el.scrollHeight - el.scrollTop - el.clientHeight < 40, me = K.player(), day = "", html = "";
      s.messages.forEach(function (m) {
        if (m.day !== day) { day = m.day; html += '<div class="ch-day">' + esc(m.day_label || m.day) + "</div>"; }
        html += '<div class="ch-msg' + (m.from === me ? " me" : "") + '"><div class="ch-who"><strong>' + esc(m.from) +
          "</strong> " + esc(m.at || "") + (m.wrote ? ' <span class="muted">(written ' + esc(m.wrote) + ")</span>" : "") +
          '</div><div class="ch-text">' + esc(m.text) + "</div></div>";
      });
      s.failed.forEach(function (m, i) {
        html += '<div class="ch-msg me failed"><div class="ch-who"><strong>' + esc(m.from) + '</strong> <span class="chip bad">not sent: ' +
          esc(m.error || "") + '</span> <button class="wr-btn" data-drop="' + i + '">Delete</button></div><div class="ch-text">' +
          esc(m.text) + "</div></div>";
      });
      s.outbox.forEach(function (m) {
        html += '<div class="ch-msg me waiting"><div class="ch-who"><strong>' + esc(m.from) + '</strong> <span class="muted">' +
          (m.held ? "not sent yet" : "waiting to send") + '</span></div><div class="ch-text">' + esc(m.text) + "</div></div>";
      });
      el.innerHTML = html || '<div class="wr-empty">No messages yet. Say hello to the band.</div>';
      Array.prototype.forEach.call(el.querySelectorAll("[data-drop]"), function (b) {
        b.onclick = function () { s.failed.splice(+b.getAttribute("data-drop"), 1); save(); draw(); };
      });
      if (!scrolled || atEnd) { el.scrollTop = el.scrollHeight; scrolled = true; }
      drawLink();
    }
    return {open: open, stop: stop};
  })();

  // ------------------------------------------------------------------ the online lobby (bconline on the Kobos)
  // Any game: the website only knows players, turns and versions; each game's state is made by its rules.
  // A move is shown at once and kept (localStorage wr.game_pending) until the website has it; a move made on an
  // out-of-date board is refused and the board shows as it really is.
  // Chess and Draughts: the challenger picks a side ("first"), draws can be offered. Hangman ("words"): band words
  // set for the whole band, each played on its own; the website scores them and keeps the leaderboards.
  var Lobby = (function () {
    var game = null, rulesMod = null, net = null, games = [], players = [], days = null, checked = 0, view = null;
    var pending = null, busy = null, link = "", lastSquare = null, viewBoard = false, daily = "today";
    function me() { return K.player(); }
    function opponent(g) {
      if (g.players) return g.players[0] === me() ? g.players[1] : g.players[0];
      return g.from === me() ? g.to : g.from;
    }
    function find(id) { return games.filter(function (g) { return g.id === id; })[0] || null; }
    function open(gm) {
      game = gm; view = null; viewBoard = false;
      withRules(gm, function (mod) {
        rulesMod = mod;
        pending = K.get("game_pending", null);
        if (pending && pending.me !== me()) pending = null;
        K.S.view = "lobby";
        link = "Connecting…";
        draw();
        net = new Net("kobo/games", function (hold) {
          var body = {me: me()};
          if (G.tag) body.since = G.tag;
          var act = pending ? pending.action : busy;
          if (act) body.action = act;
          else if (hold && G.tag) body.wait = WAIT;
          return body;
        }, onReply, function (e) {
          link = e.offline ? (pending ? "No signal right now: your move will be sent when it's back." : "No signal right now. Still trying…") : e.message;
          draw();
        });
        net.start();
      });
    }
    function stop() { if (net) net.stop(); net = null; G.tag = ""; }
    function onReply(d, body) {
      games = d.games || []; players = d.players || []; days = d.days || days; checked = Date.now(); G.tag = d.tag || "";
      link = "";
      if (body.action) {
        if (pending && body.action === pending.action) { pending = null; K.put("game_pending", null); }
        if (body.action === busy) busy = null;
        if (d.result && d.result.ok === false) tell(d.result.error || "That didn't work.");
      }
      if (pending) {       // a move still on its way: show it over the website's older copy
        var g = find(pending.action.id);
        if (g && pending.action["do"] === "progress") applyProgress(g, pending.action.guessed, pending.local || {});
        else if (g && g.version === pending.action.version) applyMove(g, pending.action);
      }
      draw();
    }
    function act(action) {
      if (busy || pending) return;
      busy = action;
      draw();
      if (net) net.now();
    }
    function applyMove(g, a) {
      g.state = a.state;
      g.version = (+a.version || 0) + 1;
      if (g.draw_offer !== me()) delete g.draw_offer;
      if (!a.keep_turn) g.turn = opponent(g);
      if (a.result) { g.status = "over"; g.result = a.result; g.turn = null; delete g.draw_offer; }
    }
    // what a game's screen calls to move: state = the new state, result = {winner, reason} when it ended the game
    function sendMove(g, state, result, keepTurn) {
      var action = {"do": "move", id: g.id, version: g.version, state: state, result: result || null};
      if (keepTurn) action.keep_turn = true;
      applyMove(g, action);
      pending = {me: me(), action: action};
      K.put("game_pending", pending);
      draw();
      if (net) net.now();
    }
    function canMove(g) { return g.status === "active" && g.turn === me() && !pending && !busy; }
    function leftText(g) {
      if (g.expires_in == null) return "";
      var left = Math.max(0, g.expires_in - (Date.now() - checked) / 1000);
      if (g.status === "challenge") return " (" + Math.max(1, Math.ceil(left / 60)) + " min left)";
      if (left < 3600) return " (ends in " + Math.max(1, Math.ceil(left / 60)) + " min unless someone moves)";
      if (left < 86400) return " (ends in " + Math.ceil(left / 3600) + " h unless someone moves)";
      return "";
    }
    function endText(g) {
      var r = g.result || {}, other = opponent(g) || "?";
      if (g.status === "expired") return "This game has ended: nobody moved for 7 days.";
      if (r.reason === "resigned") return r.winner === me() ? other + " resigned: you win!" : "You resigned.";
      if (r.reason === "agreed") return "Draw agreed.";
      if (r.winner == null) return "A draw.";
      return r.winner === me() ? "You win!" : other + " wins this one.";
    }

    // ---- challenges (Chess and Draughts: the challenger picks a side)
    function picks() { return !!game.first; }
    function send(who, first, prev) {
      var st = game.online ? game.online(rulesMod, prev) : {};
      act({"do": "challenge", type: game.id, id: newId("w"), to: who || null, first: first, state: st});
    }
    function challenge(who, prev) {
      if (!picks()) return send(who, "random", prev);
      menu([{text: game.first + " (you move first)", fn: function () { send(who, "me", prev); }},
            {text: game.second, fn: function () { send(who, "them", prev); }},
            {text: "Either (decided by luck)", fn: function () { send(who, "random", prev); }}]);
    }
    function rematch(g) {
      var who = opponent(g);
      if (picks()) send(who, g.players && g.players[0] === me() ? "them" : "me", g.state);   // sides swap
      else send(who, "random", g.state);
    }
    function challengeExtra(g) {
      if (!picks()) return "";
      if (g.first === "me") return " (you'd be " + game.second + ")";
      if (g.first === "them") return " (you'd be " + game.first + ")";
      return "";
    }
    function newChallenge() {
      if (game.words) return setWord();
      var items = players.map(function (p) { return {text: p, fn: function () { challenge(p); }}; });
      items.unshift({text: "Anyone (an open challenge)", fn: function () { challenge(null); }});
      menu(items);
    }
    function resign(g) { if (confirm("Resign this game? " + (opponent(g) || "?") + " wins.")) act({"do": "resign", id: g.id}); }
    function offerDraw(g) { act({"do": "offer_draw", id: g.id}); }
    function answerDraw(g, yes) { act({"do": "answer_draw", id: g.id, accept: !!yes}); }

    // ---- band words (Hangman)
    function cleanWord(text) {
      var w = String(text || "").toUpperCase().replace(/\s+/g, " ").trim();
      if (!w) return [null, "Type a word or short phrase."];
      if (/[^A-Z \-]/.test(w)) return [null, "Letters only, please (spaces and hyphens are fine)."];
      if ((w.match(/[A-Z]/g) || []).length < 3) return [null, "The word needs at least 3 letters."];
      if (w.length > 30 || !/^[A-Z][A-Z \-]*[A-Z]$/.test(w)) return [null, "A word or short phrase, 3 to 30 characters, starting and ending with a letter."];
      return [w, null];
    }
    function setWord() {
      var d = K.dialog('<h2>Hangman: a word for the band to guess</h2>' +
        '<p class="muted">Word or short phrase</p><input class="wr-input" id="sw-word" autocomplete="off" autocapitalize="characters" spellcheck="false" aria-label="Word or short phrase">' +
        '<p class="muted">Hint (optional), e.g. Instrument</p><input class="wr-input text" id="sw-hint" maxlength="60" autocomplete="off" aria-label="Hint">' +
        '<p class="muted" id="sw-msg">Everyone else in the band plays it for the next 24 hours. Fewest wrong letters wins.</p>' +
        '<button class="wr-btn wide go" id="sw-set">Set it for the band</button>' +
        '<button class="wr-btn wide" id="sw-random">Random band word</button>' +
        '<button class="wr-btn wide" data-close>Cancel</button>');
      d.querySelector("[data-close]").onclick = function () { d.remove(); };
      d.querySelector("#sw-random").onclick = function () {
        var r = lc("hang_random");
        d.remove();
        act({"do": "set_word", id: newId("w"), word: r.word, hint: r.hint});
      };
      d.querySelector("#sw-set").onclick = function () {
        var c = cleanWord(d.querySelector("#sw-word").value);
        if (!c[0]) { d.querySelector("#sw-msg").textContent = c[1]; return; }
        var hint = d.querySelector("#sw-hint").value.replace(/\s+/g, " ").trim().slice(0, 60);
        d.remove();
        act({"do": "set_word", id: newId("w"), word: c[0], hint: hint});
      };
      setTimeout(function () { var i = d.querySelector("#sw-word"); if (i) i.focus(); }, 50);
    }
    function closeWord(w) {
      if (confirm("Close your word " + (w.word || "") + " now? Nobody else will be able to play it.")) act({"do": "close_word", id: w.id});
    }
    function canPlayWord(w) {
      return w.status === "open" && !w.setter && !(w.mine && w.mine.done) && !pending && !busy;
    }
    function applyProgress(w, guessed, local) {
      if (!w.mine || typeof w.mine !== "object") { w.mine = {}; w.played = (w.played || 0) + 1; }
      w.mine.guessed = guessed; w.mine.wrong = local.wrong; w.mine.done = local.done || null;
      if (local.done) w.points = local.done === "solved" ? 6 - local.wrong : 0;
    }
    // a letter played on a band word: shown at once, all your letters so far sent (the website scores them)
    function sendProgress(w, guessed, wrong, done) {
      var action = {"do": "progress", id: w.id, guessed: guessed};
      var local = {wrong: wrong, done: done};
      applyProgress(w, guessed, local);
      pending = {me: me(), action: action, local: local};
      K.put("game_pending", pending);
      draw();
      if (net) net.now();
    }
    function openFor(w) {
      var left = w.closes_in || 0;
      if (left >= 3600) return "open for " + Math.floor(left / 3600) + " h more";
      return "open for " + Math.max(1, Math.ceil(left / 60)) + " min more";
    }
    function ordinal(n) {
      var suffix = "th";
      if (n % 100 < 11 || n % 100 > 13) suffix = ({1: "st", 2: "nd", 3: "rd"})[n % 10] || "th";
      return n + suffix;
    }
    function placeText(w) {
      var b = w.board || [], mine = b.filter(function (r) { return r.name === me() && r.place; })[0];
      if (!mine) return "";
      return ordinal(mine.place) + " of " + b.filter(function (r) { return r.place; }).length;
    }
    function wordRows() {
      var out = {to_play: [], playing: [], mine: [], done: []};
      function openView(w, board) { return function () { view = w.id; viewBoard = board; draw(); }; }
      games.forEach(function (w) {
        if (w.kind !== "word") return;
        var hint = w.hint ? " · " + w.hint : "", m = w.mine;
        if (w.setter) {
          var playing = (w.board || []).filter(function (r) { return !r.done; }).length;
          var text = "Your word " + w.word + hint + ": " + (w.played || 0) + " played";
          if (playing > 0) text += ", " + playing + " playing now";
          var b = [{text: "Board", fn: openView(w, true)}];
          if (w.status === "open") b.push({text: "Close", fn: function () { closeWord(w); }});
          out.mine.push({text: text + " · " + (w.status === "open" ? openFor(w) : "closed"), gray: w.status !== "open", buttons: b});
        } else if (m && m.done) {
          var how = m.done === "solved" ? "solved, " + (m.wrong || 0) + " wrong" : "hanged", place = placeText(w);
          out.done.push({text: w.from + "'s word" + hint + ": " + how + (place ? " · " + place : "") + " · " + (w.points || 0) + " points",
            gray: true, buttons: [{text: "Board", fn: openView(w, true)}]});
        } else if (w.status !== "open") {
          out.done.push({text: w.from + "'s word" + hint + ": closed before you finished", gray: true,
            buttons: [{text: "Board", fn: openView(w, true)}]});
        } else if (m) {
          out.playing.push({text: w.from + "'s word" + hint + ": " + (m.wrong || 0) + " wrong so far · " + openFor(w), bold: true,
            buttons: [{text: "Carry on", go: true, fn: openView(w, false)}]});
        } else {
          out.to_play.push({text: w.from + "'s word" + hint + " · " + (w.played || 0) + " played · " + openFor(w), bold: true,
            buttons: [{text: "Play", go: true, fn: openView(w, false)}]});
        }
      });
      return [["Words to play", out.to_play], ["Playing", out.playing], ["Your words", out.mine], ["Finished", out.done]];
    }

    function rows() {
      if (game.words) return sections(wordRows());
      var name = game.name, out = {for_you: [], yours: [], open: [], mine: [], done: []};
      games.forEach(function (g) {
        if (g.type !== game.id || g.kind === "word") return;
        var other = opponent(g), ends = leftText(g);
        if (g.status === "active") {
          var whose = g.turn === me() ? "your turn" : (g.turn || "?") + "'s turn";
          if (game.draws && g.draw_offer === other) whose += " · draw offered";
          out.yours.push({text: name + " with " + (other || "?") + ": " + whose + ends,
            bold: g.turn === me() || (game.draws && g.draw_offer === other),
            buttons: [{text: "Open", fn: function () { view = g.id; lastSquare = null; draw(); }}]});
        } else if (g.status === "challenge" && g.to === me()) {
          out.for_you.push({text: g.from + " challenges you to " + name + challengeExtra(g) + ends, bold: true, buttons: [
            {text: "Accept", go: true, fn: function () { act({"do": "accept", id: g.id}); }},
            {text: "No thanks", fn: function () { act({"do": "decline", id: g.id}); }}]});
        } else if (g.status === "challenge" && g.from !== me()) {
          out.open.push({text: g.from + ": anyone for " + name + "?" + challengeExtra(g) + ends,
            buttons: [{text: "Play", go: true, fn: function () { act({"do": "accept", id: g.id}); }}]});
        } else if (g.status === "challenge") {
          out.mine.push({text: (g.to ? "You challenged " + g.to + " to " + name + ": waiting" : "Your open challenge (" + name + "): waiting for anyone") + ends,
            gray: true, buttons: [{text: "Withdraw", fn: function () { act({"do": "withdraw", id: g.id}); }}]});
        } else {
          var r = g.result || {}, text;
          if (g.status === "expired" && r.reason === "not_taken") text = g.to ? g.to + " didn't take up your challenge (" + name + ")" : "Nobody took up your open challenge (" + name + ")";
          else if (g.status === "expired") text = name + " with " + (other || "?") + ": ended, nobody moved for 7 days";
          else if (r.reason === "agreed") text = name + " with " + (other || "?") + ": draw agreed";
          else if (r.reason === "resigned") text = r.winner === me() ? (other || "?") + " resigned: you win" : "You resigned against " + (other || "?");
          else if (r.winner == null) text = name + " with " + (other || "?") + ": a draw";
          else if (r.winner === me()) text = name + ": you beat " + (other || "?");
          else text = name + ": " + (other || "?") + " won";
          var b = [];
          if (g.players) b.push({text: "See", fn: function () { view = g.id; draw(); }});
          if (other && g.players) b.push({text: "Rematch", fn: function () { rematch(g); }});
          else if (other) b.push({text: "Rematch", fn: function () { challenge(other, g.state); }});
          out.done.push({text: text, gray: true, buttons: b});
        }
      });
      return sections([["Challenges for you", out.for_you], ["Your games", out.yours], ["Open challenges", out.open],
        ["Your challenges", out.mine], ["Finished", out.done]]);
    }
    function sections(list) {
      var all = [];
      list.forEach(function (sec) {
        if (sec[1].length) all.push({heading: sec[0]}), sec[1].forEach(function (r) { all.push(r); });
      });
      return all;
    }
    function linkText() {
      if (pending) return link || (pending.action["do"] === "progress" ? "Sending your letter…" : "Sending your move…");
      if (busy) return "Sending…";
      return link;
    }
    function rowsHtml(all, fns) {
      return all.map(function (r) {
        if (r.heading) return '<div class="wr-head">' + esc(r.heading) + "</div>";
        return '<div class="gm-row' + (r.bold ? " bold" : "") + (r.gray ? " gray" : "") + '"><span class="name">' + esc(r.text) +
          '</span><span class="gm-btns">' + (r.buttons || []).map(function (b) {
            fns.push(b.fn);
            return '<button class="wr-btn' + (b.go ? " go" : "") + '" data-f="' + (fns.length - 1) + '"' + (busy || pending ? " disabled" : "") + ">" + esc(b.text) + "</button>";
          }).join("") + "</span></div>";
      }).join("");
    }
    function bindRows(fns) {
      Array.prototype.forEach.call(document.querySelectorAll("#gm-list [data-f], .gm-foot [data-f]"), function (b) {
        b.onclick = function () { fns[+b.getAttribute("data-f")](); };
      });
    }
    function howOnline() {
      if (game.words) {
        tell("✚ Set a word for the whole band (or a random band word). Everyone plays their own go; fewest wrong " +
          "letters wins. You see a word's leaderboard once you've finished it (the setter sees it all along). Words " +
          "stay open 24 hours. Today's leaderboard adds up the day: 6 points for a word with no wrong letters, one " +
          "less for each wrong letter, nothing if hanged, and 1 point to a setter for each of their words someone " +
          "finished. Kobo and Web Reader players play the same words.");
        return;
      }
      tell("Challenge a band member, or make an open challenge anyone can take up. A challenge nobody takes " +
        "up ends after 15 minutes; a game waits for the next move for up to 7 days. Your moves are sent " +
        "straight away, and with no signal they wait until it's back (while this screen is open). Kobo and " +
        "Web Reader players can play each other. This screen only uses the internet while it's open.");
    }
    function moreMenu(extra) {
      menu((extra || []).concat([{text: "Check now", fn: function () { if (net) net.now(); }},
        {text: "How playing online works", fn: howOnline}]));
    }
    // A list screen (leaderboards): title, a gray line, rows, buttons at the bottom.
    function listScreen(title, sub, lines, buttons) {
      var fns = [];
      var html = lines.map(function (l) {
        return '<div class="gm-row' + (l.bold ? " bold" : "") + (l.gray ? " gray" : "") + '"><span class="name">' + esc(l.text) + "</span></div>";
      }).join("");
      var foot = buttons.map(function (b) {
        fns.push(b.fn);
        return '<button class="wr-btn' + (b.go ? " go" : "") + '" data-f="' + (fns.length - 1) + '"' + (busy || pending ? " disabled" : "") + ">" + esc(b.text) + "</button>";
      }).join("");
      K.screen('<div class="wr-screen">' + bar(esc(title), true) + '<div class="wr-body gm-lobby">' +
        (sub ? '<div class="muted gm-boardsub">' + esc(sub) + "</div>" : "") + '<div class="wr-list" id="gm-list">' + html +
        '</div><div class="gm-foot"><span class="muted">' + esc(linkText()) + '</span><span class="gm-btns">' + foot + "</span></div></div></div>");
      $("gm-back").onclick = function () { view = null; viewBoard = false; draw(); };
      $("gm-more").onclick = function () { moreMenu(); };
      bindRows(fns);
    }
    function drawWordBoard(w) {
      var hint = w.hint ? " (" + w.hint + ")" : "", finished = w.mine && w.mine.done;
      var title = w.setter ? "Your word: " + w.word + hint : w.from + "'s word" + hint;
      if (!w.setter && (finished || w.status !== "open")) title += ": " + w.word;
      var sub = (w.status === "open" ? openFor(w) : "Closed") + " · " + (w.played || 0) + " played" + (w.day_label ? " · set " + w.day_label : "");
      var lines = [];
      if (!w.board) lines.push({text: "You'll see how everyone did once you've finished this word.", gray: true});
      (w.board || []).forEach(function (r) {
        var t = r.done === "solved" ? r.place + ". " + r.name + ": solved, " + r.wrong + " wrong (" + (6 - r.wrong) + " points)" :
          r.done === "hanged" ? r.place + ". " + r.name + ": hanged (0 points)" : r.name + ": playing, " + r.wrong + " wrong so far";
        lines.push({text: t, bold: r.name === me(), gray: !r.done});
      });
      if (w.board && !w.board.length) lines.push({text: "Nobody has played it yet.", gray: true});
      var b = [{text: "◀ Lobby", fn: function () { view = null; viewBoard = false; draw(); }}];
      if (w.setter && w.status === "open") b.push({text: "Close it now", fn: function () { closeWord(w); }});
      b.push({text: "Today's leaderboard", fn: function () { view = "daily"; daily = "today"; draw(); }});
      listScreen(title, sub, lines, b);
    }
    function drawDaily() {
      var which = daily === "yesterday" ? "yesterday" : "today", d = days && days[which];
      var title = (which === "today" ? "Today's leaderboard" : "Yesterday's leaderboard") + (d && d.label ? " (" + d.label + ")" : "");
      var lines = ((d && d.rows) || []).map(function (r) {
        var parts = [r.place + ". " + r.name + ": " + r.points + (r.points === 1 ? " point" : " points")];
        if (r.played) parts.push((r.solved || 0) + " of " + r.played + " solved");
        if (r.set) parts.push(r.set === 1 ? "set 1 word" : "set " + r.set + " words");
        return {text: parts.join(" · "), bold: r.name === me()};
      });
      if (!lines.length) lines.push({text: which === "today" ? "No words finished yet today." : "No words were finished yesterday.", gray: true});
      listScreen(title, "6 points for a word solved with no wrong letters, 1 less for each wrong one, 0 if hanged; +1 to the setter for each of their words someone finished.",
        lines, [{text: "◀ Lobby", fn: function () { view = null; draw(); }},
                {text: which === "today" ? "Yesterday" : "Today", fn: function () { daily = which === "today" ? "yesterday" : "today"; draw(); }}]);
    }

    function draw() {
      if (K.S.view !== "lobby") return;
      if (view === "daily") return drawDaily();
      var g = view && find(view);
      if (view && !g) { view = null; viewBoard = false; }
      if (g && g.kind === "word") {
        if (viewBoard || g.setter || (g.status !== "open" && !g.mine)) return drawWordBoard(g);
        return drawWord(g);
      }
      if (g) return drawGame(g);
      var fns = [];
      var html = rowsHtml(rows(), fns);
      var empty = !checked ? "Connecting to the band website…" : game.words ?
        "No words to play at the moment. Tap ✚ Set a word to give the band one." :
        "No games yet. Challenge someone, or make an open challenge anyone in the band can take up.";
      var off = busy || pending || !checked ? " disabled" : "";
      var foot = game.words ?
        '<button class="wr-btn" id="gm-daily"' + (checked ? "" : " disabled") + '>Today\'s leaderboard</button><button class="wr-btn go" id="gm-new"' + off + ">✚ Set a word</button>" :
        '<button class="wr-btn go" id="gm-new"' + off + ">✚ New challenge</button>";
      K.screen('<div class="wr-screen">' + bar(esc(game.name) + '<small class="sub">' + (game.words ? "Band words" : "Against band members") +
        " · you are " + esc(me()) + "</small>", true) +
        '<div class="wr-body gm-lobby"><div class="wr-list" id="gm-list">' + (html || '<div class="wr-empty">' + esc(empty) + "</div>") +
        '</div><div class="gm-foot"><span class="muted" id="gm-link">' + esc(linkText()) + '</span><span class="gm-btns">' + foot + "</span></div></div></div>");
      $("gm-back").onclick = function () { stop(); showGamesHome(); };
      $("gm-more").onclick = function () { moreMenu(); };
      $("gm-new").onclick = newChallenge;
      if ($("gm-daily")) $("gm-daily").onclick = function () { view = "daily"; daily = "today"; draw(); };
      bindRows(fns);
    }
    function frameFor(g) {
      var busyNow = !!(busy || pending), other = opponent(g);
      var lobby = {text: "◀ Lobby", fn: function () { view = null; draw(); }};
      var btns, more = [];
      if (g.status !== "active") {
        btns = [lobby];
        if (g.players) btns.push({text: "Rematch", go: true, fn: function () { view = null; rematch(g); }});
      } else if (game.draws && g.draw_offer === other) {
        btns = [{text: "Accept draw", go: true, fn: function () { answerDraw(g, true); }},
                {text: "No thanks", fn: function () { answerDraw(g, false); }}, lobby];
      } else if (game.draws) {
        btns = [lobby, {text: g.draw_offer === me() ? "Draw offered" : "Offer draw", off: g.draw_offer === me(), fn: function () { offerDraw(g); }},
                {text: "Resign", fn: function () { resign(g); }}];
      } else {
        btns = [lobby, {text: "Resign", fn: function () { resign(g); }}];
      }
      if (g.status === "active" && g.players) {
        if (game.draws && g.draw_offer !== me()) more.push({text: "Offer a draw", fn: function () { offerDraw(g); }});
        more.push({text: "Resign", fn: function () { resign(g); }});
      }
      var info = [linkText(), g.status === "active" ? leftText(g).replace(/^ \((.*)\)$/, function (_m, x) { return x.charAt(0).toUpperCase() + x.slice(1) + "."; }) : ""]
        .filter(Boolean).join(" ");
      return {info: info, disabled: busyNow, back: function () { stop(); showGamesHome(); },
        buttons: btns.map(function (b) { return {text: b.text, fn: b.fn, go: b.go, disabled: busyNow || b.off}; }),
        more: function (extra) { moreMenu((extra || []).concat(more)); }};
    }
    var host = {me: me, opponent: opponent, canMove: canMove, sendMove: sendMove, endText: endText,
      canPlayWord: canPlayWord, sendProgress: sendProgress,
      lastSquare: function () { return lastSquare; }, setLast: function (i) { lastSquare = i; }};
    function drawGame(g) { game.drawOnline(rulesMod, g, host, frameFor(g)); }
    function drawWord(w) {
      var b = [{text: "◀ Lobby", fn: function () { view = null; draw(); }},
               {text: "Leaderboard", fn: function () { viewBoard = true; draw(); }}];
      game.drawWord(w, host, {info: linkText(), buttons: b, back: function () { stop(); showGamesHome(); },
        more: function () { moreMenu([{text: "This word's leaderboard", fn: function () { viewBoard = true; draw(); }},
          {text: "Today's leaderboard", fn: function () { view = "daily"; daily = "today"; draw(); }}]); }});
    }
    return {open: open, stop: stop, redraw: draw};
  })();
  function stopNet() { Lobby.stop(); }

  // ------------------------------------------------------------------ a game's screen: board beside a panel
  // panel = {status, sub, info, buttons [{text, fn, go}]}; the board is the game's own HTML.
  function playScreen(title, boardHtml, panel, opts) {
    K.S.view = opts.view || "game";
    var fns = [];
    var buttons = (panel.buttons || []).map(function (b) {
      fns.push(b.fn);
      return '<button class="wr-btn' + (b.go ? " go" : "") + '" data-f="' + (fns.length - 1) + '"' + (b.disabled ? " disabled" : "") + ">" + esc(b.text) + "</button>";
    }).join("");
    K.screen('<div class="wr-screen">' + bar(title, !!opts.more) + '<div class="gm-play"><div class="gm-board' + (opts.boardClass ? " " + opts.boardClass : "") + '" id="gm-board">' + boardHtml +
      '</div><div class="gm-panel"><div class="gm-status" role="status">' + esc(panel.status || "") + "</div>" +
      (panel.sub ? '<div class="gm-sub muted">' + esc(panel.sub) + "</div>" : "") +
      (panel.info ? '<div class="gm-sub gm-info">' + esc(panel.info) + "</div>" : "") + (panel.html || "") +
      '<div class="gm-grow"></div><div class="gm-actions">' + buttons + "</div></div></div></div>");
    $("gm-back").onclick = opts.back;
    if (opts.more) $("gm-more").onclick = opts.more;
    Array.prototype.forEach.call(document.querySelectorAll(".gm-actions [data-f]"), function (b) {
      b.onclick = function () { fns[+b.getAttribute("data-f")](); };
    });
  }

  // ------------------------------------------------------------------ Noughts and crosses (btttcore.lua)
  var Ttt = (function () {
    var STRENGTHS = [{id: "easy", name: "Easy"}, {id: "medium", name: "Medium"}, {id: "best", name: "Unbeatable"}];
    function strengthName(id) { return (STRENGTHS.filter(function (s) { return s.id === id; })[0] || {}).name || "?"; }
    function boardHtml(C, b, last, enabledFor) {
      var r = C.result(b), line = r && r.line ? r.line : [];
      var html = '<div class="ttt" role="grid" aria-label="Noughts and crosses board">';
      for (var i = 1; i <= 9; i++) {
        var c = b.charAt(i - 1), free = c === ".";
        html += '<button class="ttt-sq' + (line.indexOf(i) >= 0 ? " win" : "") + (last === i ? " last" : "") + '" data-sq="' + i + '"' +
          (free && enabledFor ? "" : " disabled") + ' aria-label="Square ' + i + (free ? ", empty" : ", " + c) + '">' +
          (free ? "" : (c === "X" ? "✕" : "◯")) + "</button>";
      }
      return html + "</div>";
    }
    function bindBoard(fn) {
      Array.prototype.forEach.call(document.querySelectorAll(".ttt-sq"), function (b) {
        b.onclick = function () { fn(+b.getAttribute("data-sq")); };
      });
    }

    // against the computer / two players on this device (saved here: wr.g_ttt, wr.g_ttt_two, as the Kobo keeps "ttt")
    function open(game, mode) {
      withRules(game, function (C) {
        var two = mode === "two", key = two ? "g_ttt_two" : "g_ttt";
        var s = K.get(key, null) || {};
        if (!C.valid(s.b)) s.b = C.EMPTY;
        if (!two) {
          if (["easy", "medium", "best"].indexOf(s.strength) < 0) s.strength = "medium";
          if (!s.stats || typeof s.stats !== "object") s.stats = {};
          if (s.you !== "X" && s.you !== "O") { s.you = "X"; s.b = C.EMPTY; s.scored = false; }
        }
        var last = null, timer = null;
        function save() { K.put(key, s); }
        function kobo() { return s.you === "X" ? "O" : "X"; }
        function score() {
          var r = C.result(s.b);
          if (!r || s.scored) return;
          s.scored = true;
          var st = s.stats[s.strength] = s.stats[s.strength] || {won: 0, drawn: 0, lost: 0};
          var k = r.winner == null ? "drawn" : r.winner === s.you ? "won" : "lost";
          st[k] = (st[k] || 0) + 1;
        }
        function computerMove() {
          if (two || C.result(s.b) || C.turn(s.b) !== kobo()) return;
          var i = C.computer_move(s.b, s.strength);
          s.b = C.play(s.b, i); last = i; score(); save();
        }
        function tap(i) {
          if (two) {
            if (!C.can_play(s.b, i)) return;
            s.b = C.play(s.b, i); last = i; save(); draw(); return;
          }
          if (C.turn(s.b) !== s.you || !C.can_play(s.b, i)) return;
          s.b = C.play(s.b, i); last = i; score(); save(); draw();
          if (!C.result(s.b)) timer = setTimeout(function () { timer = null; if (K.S.view !== "game") return; computerMove(); draw(); }, 400);
        }
        function newGame() {
          clearTimeout(timer);
          if (two) { s.b = C.EMPTY; last = null; save(); draw(); return; }
          if (!C.result(s.b) && s.b !== C.EMPTY && !s.scored) {     // abandoning a game in play counts as lost
            var st = s.stats[s.strength] = s.stats[s.strength] || {won: 0, drawn: 0, lost: 0};
            st.lost = (st.lost || 0) + 1;
          }
          s.you = s.you === "X" ? "O" : "X";                         // take turns to start
          s.b = C.EMPTY; s.scored = false; last = null;
          computerMove(); save(); draw();
        }
        function status() {
          var r = C.result(s.b);
          if (two) {
            if (r) return r.winner == null ? "A draw." : "Three in a row: " + r.winner + " wins!";
            return C.turn(s.b) + "'s turn.";
          }
          if (r) return r.winner == null ? "A draw." : r.winner === s.you ? "Three in a row: you win!" : "The computer wins this one.";
          return C.turn(s.b) === s.you ? "Your turn: you are " + s.you + "." : "The computer's turn…";
        }
        function more() {
          if (two) { menu([{text: "New game", fn: newGame}, {text: "How to play", fn: rulesText}]); return; }
          menu([{text: "New game", fn: newGame},
            {text: "Computer strength: " + strengthName(s.strength), fn: function () {
              menu(STRENGTHS.map(function (st) {
                return {text: st.name + (st.id === s.strength ? "  ✓" : ""), fn: function () { s.strength = st.id; save(); draw(); }};
              }));
            }},
            {text: "Your scores", fn: function () {
              var lines = STRENGTHS.filter(function (st) { return s.stats[st.id]; }).map(function (st) {
                var x = s.stats[st.id];
                return st.name + ": won " + (x.won || 0) + ", drawn " + (x.drawn || 0) + ", lost " + (x.lost || 0);
              });
              tell(lines.length ? lines.join("\n") : "No games finished yet.");
            }},
            {text: "How to play", fn: rulesText}]);
        }
        function rulesText() {
          tell("Get three in a row (across, down or corner to corner) before the other player. X always goes first. Tap an empty square to play there.");
        }
        function draw() {
          var mine = two ? !C.result(s.b) : (!C.result(s.b) && C.turn(s.b) === s.you);
          var st = s.stats && s.stats[s.strength];
          var sub = two ? "Two players on this device: take turns. X starts." :
            st ? "Against " + strengthName(s.strength) + ": won " + (st.won || 0) + ", drawn " + (st.drawn || 0) + ", lost " + (st.lost || 0) :
            "Computer strength: " + strengthName(s.strength);
          playScreen("Noughts and crosses", boardHtml(C, s.b, last, mine), {status: status(), sub: sub,
            buttons: [{text: "New game", go: !!C.result(s.b), fn: newGame}]},
            {more: more, back: function () { clearTimeout(timer); showGamesHome(); }});
          bindBoard(tap);
        }
        computerMove();
        save();
        draw();
      });
    }

    // online: the state is {b = board}; the first player (decided by luck) is X (btttgame.lua's OnlineView)
    function online(C) { return {b: C.EMPTY}; }
    function drawOnline(C, g, host, frame) {
      var mark = g.players ? (g.players[0] === host.me() ? "X" : "O") : null;
      var b = g.state && C.valid(g.state.b) ? g.state.b : C.EMPTY;
      var other = host.opponent(g) || "?", status;
      if (g.status !== "active") {
        var r = g.result || {};
        status = g.status === "over" && r.reason === "line" ? (r.winner === host.me() ? "Three in a row: you win!" : other + " wins this one.") : host.endText(g);
      } else status = g.turn === host.me() ? "Your turn: you are " + (mark || "?") + "." : other + "'s turn…";
      var can = host.canMove(g) && C.turn(b) === mark;
      playScreen("Noughts and crosses", boardHtml(C, b, host.lastSquare(), can && !frame.disabled), {
        status: status, sub: "You are " + (mark || "?") + ", " + other + " is " + (mark === "X" ? "O" : "X") + ".",
        info: frame.info, buttons: frame.buttons.map(function (x) { return {text: x.text, fn: x.fn, go: x.go, disabled: frame.disabled}; })},
        {view: "lobby", back: frame.back});
      bindBoard(function (i) {
        if (!host.canMove(g) || C.turn(b) !== mark || !C.can_play(b, i)) return;
        var nb = C.play(b, i), r = C.result(nb), result = null;
        if (r) result = {winner: r.winner ? host.me() : null, reason: r.winner ? "line" : "draw"};
        host.setLast(i);
        host.sendMove(g, {b: nb}, result);
      });
    }
    return {open: open, online: online, drawOnline: drawOnline};
  })();
  // ------------------------------------------------------------------ shared by Chess and Draughts
  function bindSquares(fn) {
    Array.prototype.forEach.call(document.querySelectorAll("#gm-board [data-sq]"), function (b) {
      b.onclick = function () { fn(+b.getAttribute("data-sq")); };
    });
  }
  function confirmThen(text, ok) { if (confirm(text)) ok(); }
  function scoreLines(levels, stats) {
    var lines = [];
    levels.forEach(function (name, i) {
      var st = stats[i + 1];
      if (st && (st.won || 0) + (st.drawn || 0) + (st.lost || 0) > 0)
        lines.push(name + ": won " + (st.won || 0) + ", drawn " + (st.drawn || 0) + ", lost " + (st.lost || 0));
    });
    return lines.length ? "Your games against the computer:\n\n" + lines.join("\n") : "No games finished yet.";
  }

  // ------------------------------------------------------------------ Chess (bchesscore.lua, bchessai.lua)
  // The same game as Band Chess on the Kobos: saved here as {start, moves} records like theirs (wr.g_chess,
  // wr.g_chess_two), online games as the record {start, moves} with the first player White.
  var Chess = (function () {
    var GLYPH = {k: "♚", q: "♛", r: "♜", b: "♝", n: "♞", p: "♟"}, VS = "︎";   // text, never emoji
    var NAME = {q: "Queen", r: "Rook", b: "Bishop", n: "Knight"};
    var REASON = {checkmate: "checkmate", stalemate: "stalemate", repetition: "the same position three times",
      fifty: "50 moves without a capture or pawn move", material: "not enough pieces left to win"};
    var levels = null, sel = {key: "", i: null};
    function sqName(i) { return "abcdefgh".charAt(i % 8) + (Math.floor(i / 8) + 1); }
    function white(p) { return p !== "." && p === p.toUpperCase(); }
    function colourName(c) { return c === "w" ? "White" : "Black"; }
    function moverOf(n) { return n % 2 === 1 ? "w" : "b"; }   // (a normal start: White moves first)
    function glyph(p) { return GLYPH[p.toLowerCase()] + VS; }
    function targetsOf(v, i) {
      var out = {}, from = sqName(i);
      v.legal.forEach(function (u) { if (u.slice(0, 2) === from) out[u.slice(2, 4)] = 1; });
      return out;
    }
    // board: o = {flip, sel, hints, enabled, last}
    function boardHtml(v, o) {
      var targets = o.sel != null && o.hints ? targetsOf(v, o.sel) : {};
      var last = v.last ? [v.last.slice(0, 2), v.last.slice(2, 4)] : [];
      var kingCheck = v.check ? (v.side === "w" ? "K" : "k") : "";
      var html = '<div class="cb' + (o.flip ? " flip" : "") + '" role="grid" aria-label="Chess board">';
      for (var row = 0; row < 8; row++) {
        for (var col = 0; col < 8; col++) {
          var rank = o.flip ? row : 7 - row, file = o.flip ? 7 - col : col, i = rank * 8 + file, name = sqName(i);
          var p = v.board.charAt(i), cls = "cb-sq " + ((rank + file) % 2 ? "light" : "dark");
          if (o.sel === i) cls += " sel";
          if (targets[name]) cls += p === "." ? " to" : " to take";
          if (last.indexOf(name) >= 0) cls += " last";
          if (kingCheck && p === kingCheck) cls += " check";
          html += '<button class="' + cls + '" data-sq="' + i + '"' + (o.enabled ? "" : " disabled") + ' aria-label="' + name +
            (p === "." ? "" : ", " + (white(p) ? "white " : "black ") + ({k: "king", q: "queen", r: "rook", b: "bishop", n: "knight", p: "pawn"})[p.toLowerCase()]) + '">' +
            (col === 0 ? '<i class="cb-rank">' + (rank + 1) + "</i>" : "") + (row === 7 ? '<i class="cb-file">' + "abcdefgh".charAt(file) + "</i>" : "") +
            (p === "." ? "" : '<span class="cb-p ' + (white(p) ? "w" : "b") + '">' + glyph(p) + "</span>") + "</button>";
        }
      }
      return html + "</div>";
    }
    // pieces taken so far, by each side (the start position less what's on the board)
    function takenLine(v) {
      var have = {}, start = {};
      for (var i = 0; i < 64; i++) {
        var a = v.board.charAt(i), b = v.start.charAt(i);
        if (a !== ".") have[a] = (have[a] || 0) + 1;
        if (b !== ".") start[b] = (start[b] || 0) + 1;
      }
      function lost(letters) {
        var out = "";
        letters.split("").forEach(function (c) { for (var n = (start[c] || 0) - (have[c] || 0); n > 0; n--) out += glyph(c); });
        return out;
      }
      var byWhite = lost("qrbnp"), byBlack = lost("QRBNP");
      if (!byWhite && !byBlack) return "";
      return "Taken by White: " + (byWhite || "none") + "   ·   by Black: " + (byBlack || "none");
    }
    function movesLine(v) {
      if (!v.sans || !v.sans.length) return "";
      var parts = [];
      for (var i = 0; i < v.sans.length; i += 2) parts.push((i / 2 + 1) + ". " + v.sans[i] + (v.sans[i + 1] ? " " + v.sans[i + 1] : ""));
      return parts.slice(-4).join("  ");
    }
    // A tap on the board: select a piece of the side you're moving, or move the selected one there.
    // Calls play(uci) (asking which piece a pawn becomes, if it can become several).
    function tapSquare(v, mineColour, i, play, redraw) {
      var p = v.board.charAt(i);
      if (sel.i != null) {
        if (i === sel.i) { sel.i = null; return redraw(); }
        var ft = sqName(sel.i) + sqName(i);
        var ms = v.legal.filter(function (u) { return u.slice(0, 4) === ft; });
        if (ms.length === 1) { sel.i = null; return play(ms[0]); }
        if (ms.length > 1) {
          menu(["q", "r", "b", "n"].map(function (k) {
            return {text: NAME[k], fn: function () { sel.i = null; play(ft + k); }};
          }));
          return;
        }
      }
      sel.i = p !== "." && (white(p) ? "w" : "b") === mineColour ? i : null;
      redraw();
    }
    function resultText(st) {
      var why = REASON[st.reason] || st.reason || "";
      return {draw: st.result === "1/2-1/2", white: st.result === "1-0", why: why};
    }
    function ensureLevels() { if (!levels) levels = lc("chess_levels"); return levels; }
    function rulesText() {
      tell("Chess: move a piece by tapping it, then tapping where it goes. With \"Show possible moves\" on, the squares " +
        "it can go to are marked. A pawn reaching the far end becomes the piece you choose. The game ends with " +
        "checkmate, or a draw by stalemate, the same position three times, 50 moves without a capture or pawn move, " +
        "or too few pieces left to win.");
    }

    // against the computer / two players on this device
    function open(game, mode) {
      withRules(game, function () {
        ensureLevels();
        var two = mode === "two", key = two ? "g_chess_two" : "g_chess";
        var s = K.get(key, null) || {};
        var shared = two ? (K.get("g_chess", null) || {}) : s;
        if (!(s.level >= 1 && s.level <= levels.levels.length)) s.level = levels["default"];
        if (typeof s.hints !== "boolean") s.hints = typeof shared.hints === "boolean" ? shared.hints : true;
        if (!s.stats || typeof s.stats !== "object") s.stats = {};
        var cur = s.cur, v = null, thinking = false, err = "";
        sel = {key: "local-" + key, i: null};
        function save() { K.put(key, s); }
        function fresh(you) {
          stopThinking();
          if (you === "random") you = Math.random() < 0.5 ? "w" : "b";
          cur = s.cur = {moves: [], you: two ? "w" : you};
          v = lc("chess_view", cur); sel.i = null; save();
        }
        function load() {
          if (!cur || !(cur.you === "w" || cur.you === "b") || !Array.isArray(cur.moves)) return false;
          var x = lc("chess_view", cur);
          if (x.err) return false;
          v = x;
          return true;
        }
        if (!load()) fresh("w");
        function over() { return !!cur.result; }
        function yourColour() { return two ? v.side : cur.you; }
        function youHaveMoved() { for (var i = 1; i <= cur.moves.length; i++) if (moverOf(i) === cur.you) return true; return false; }
        function score(abandoned) {
          if (two || cur.scored) return;
          cur.scored = true;
          var st = s.stats[s.level] = s.stats[s.level] || {won: 0, drawn: 0, lost: 0};
          var k = abandoned ? "lost" : cur.result === "1/2-1/2" ? "drawn" : (cur.result === "1-0") === (cur.you === "w") ? "won" : "lost";
          st[k] = (st[k] || 0) + 1;
        }
        function apply(uci) {
          cur.moves.push(uci);
          var x = lc("chess_view", cur);
          if (x.err) { cur.moves.pop(); return false; }
          v = x;
          if (v.status) { cur.result = v.status.result; cur.reason = v.status.reason; score(false); }
          save();
          return true;
        }
        function computerMove() {
          if (two || over() || v.side === cur.you || thinking) return;
          thinking = true; draw();
          var at = cur.moves.length, mine = cur;
          think("chess_think", [{start: cur.start, moves: cur.moves}, s.level], lc("chess_think_seconds", s.level)).then(function (r) {
            if (r === null || mine !== cur || cur.moves.length !== at) return;
            thinking = false;
            if (!r || !r.uci || v.legal.indexOf(r.uci) < 0) { if (v.legal.length) apply(v.legal[0]); }   // never leave you stuck
            else apply(r.uci);
            if (K.S.view === "game") draw();
          }).catch(function (e) {
            thinking = false; err = "The computer had a problem: " + (e.message || e);
            if (mine === cur && cur.moves.length === at && v.legal.length) apply(v.legal[0]);
            if (K.S.view === "game") draw();
          });
        }
        function play(uci) {
          if (!apply(uci)) return draw();
          draw();
          computerMove();
        }
        function tap(i) {
          if (over() || thinking || (!two && v.side !== cur.you)) return;
          tapSquare(v, yourColour(), i, play, draw);
        }
        function newGame() {
          if (two) {
            var go = function () { fresh("w"); draw(); };
            if (over() || !cur.moves.length) return go();
            return confirmThen("Stop this game and start a new one?", go);
          }
          var choose = function () {
            menu([{text: "White (you start)", fn: function () { start("w"); }},
                  {text: "Black (the computer starts)", fn: function () { start("b"); }},
                  {text: "Either (random)", fn: function () { start("random"); }}]);
          };
          var start = function (you) {
            if (!over() && youHaveMoved()) score(true);
            fresh(you); draw(); computerMove();
          };
          if (over() || !youHaveMoved()) return choose();
          confirmThen("Give up this game and start a new one?\n\nIt will count as a lost game.", choose);
        }
        function takeBack() {
          var n = cur.moves.length, cut = null;
          if (two) cut = n > 0 ? n : null;
          else for (var i = n; i >= 1; i--) if (moverOf(i) === cur.you) { cut = i; break; }
          if (!cut) return tell(two ? "There are no moves to take back yet." : "There's no move of yours to take back yet.");
          stopThinking(); thinking = false;
          cur.moves.length = cut - 1;
          delete cur.result; delete cur.reason;   // a finished game carries on (it has already been counted)
          v = lc("chess_view", cur); sel.i = null; save(); draw();
        }
        function chooseLevel() {
          menu(levels.levels.map(function (name, i) {
            return {text: (i + 1) + "  " + name + (i + 1 === s.level ? "  ✓" : ""), fn: function () { s.level = i + 1; save(); draw(); }};
          }));
        }
        function hintsItem() {
          return {text: "Show possible moves: " + (s.hints ? "on" : "off"), fn: function () { s.hints = !s.hints; save(); draw(); }};
        }
        function more() {
          if (two) return menu([{text: "New game", fn: newGame}, {text: "Take back the last move", fn: takeBack}, hintsItem(), {text: "How to play", fn: rulesText}]);
          menu([{text: "New game", fn: newGame},
            {text: "Computer strength: " + levels.levels[s.level - 1], fn: chooseLevel},
            {text: "Take back my last move", fn: takeBack}, hintsItem(),
            {text: "Your scores", fn: function () { tell(scoreLines(levels.levels, s.stats)); }},
            {text: "How to play", fn: rulesText}]);
        }
        function status() {
          var check = v.check ? " Check!" : "";
          if (cur.result) {
            var r = resultText({result: cur.result, reason: cur.reason});
            if (r.draw) return "Draw: " + r.why + ".";
            if (two) return (r.white ? "White" : "Black") + " wins by " + r.why + "! Well played.";
            return r.white === (cur.you === "w") ? "You win by " + r.why + "! Well played." : "The computer wins by " + r.why + ".";
          }
          var n = v.sans.length;
          if (two) {
            if (sel.i != null) return colourName(v.side) + ": now tap where it goes." + check;
            return (n ? colourName(moverOf(n)) + " played " + v.sans[n - 1] + ". " : "") + colourName(v.side) + " to move." + check;
          }
          if (v.side === cur.you) {
            if (sel.i != null) return "Your move (" + colourName(cur.you) + "): now tap where it goes." + check;
            return (n && moverOf(n) !== cur.you ? "The computer played " + v.sans[n - 1] + ". " : "") + "Your move (" + colourName(cur.you) + ")." + check;
          }
          return (thinking ? "The computer is thinking…" : "The computer's move.") + check;
        }
        function draw() {
          if (K.S.view !== "game" && K.S.view !== "games") { /* first draw sets the view */ }
          var mine = !over() && !thinking && (two || v.side === cur.you);
          var sub = two ? "Two players on this device: take turns. White starts." :
            "Computer: " + levels.levels[s.level - 1] + " (" + s.level + " of " + levels.levels.length + ")";
          var info = [takenLine(v), movesLine(v), err].filter(Boolean).join("\n");
          playScreen("Chess", boardHtml(v, {flip: !two && cur.you === "b", sel: sel.i, hints: s.hints, enabled: mine}),
            {status: status(), sub: sub, info: info, buttons: [{text: "New game", go: over(), fn: newGame}, {text: "Take back", fn: takeBack}]},
            {more: more, back: function () { stopThinking(); showGamesHome(); }});
          bindSquares(tap);
        }
        save();
        draw();
        computerMove();
      });
    }

    // online: the state is the record {start, moves}; the first player (players[0]) is White
    function online(_m, prev) { return {moves: []}; }
    function drawOnline(_m, g, host, frame) {
      ensureLevels();
      var st = g.state && typeof g.state === "object" ? g.state : {};
      var rec = {moves: Array.isArray(st.moves) ? st.moves.slice() : []};
      if (typeof st.start === "string") rec.start = st.start;
      var v = lc("chess_view", rec), broken = false;
      if (v.err) { broken = true; rec = {moves: []}; v = lc("chess_view", rec); }
      var hints = (K.get("g_chess", null) || {}).hints !== false;
      var you = g.players && g.players[0] === host.me() ? "w" : "b", opp = host.opponent(g) || "?";
      var key = g.id + "|" + g.version;
      if (sel.key !== key) sel = {key: key, i: null};
      var yourTurn = !broken && !v.status && host.canMove(g) && v.side === you && !frame.disabled;
      var check = v.check ? " Check!" : "", status;
      if (broken) status = "This game couldn't be read on this device.";
      else if (v.status) {
        var r = resultText(v.status);
        status = r.draw ? "Draw: " + r.why + "." : r.white === (you === "w") ? "You win by " + r.why + "! Well played." : opp + " wins by " + r.why + ".";
      } else if (g.status !== "active") status = host.endText(g);
      else if (g.draw_offer === opp) status = opp + " offers a draw.";
      else if (yourTurn) {
        var n = v.sans.length;
        status = sel.i != null ? "Your move (" + colourName(you) + "): now tap where it goes." + check :
          (n && moverOf(n) !== you ? opp + " played " + v.sans[n - 1] + ". " : "") + "Your move (" + colourName(you) + ")." + check;
      } else if (v.side === you && g.status === "active") status = "Sending your move…";
      else status = opp + "'s move…" + check + (g.draw_offer === host.me() ? " (You've offered a draw.)" : "");
      var sub = "Playing " + opp + ": you are " + colourName(you) + ".";
      if (g.status === "active" && g.draw_offer === opp) sub += " Accept the draw, or say no thanks (making a move also says no).";
      var info = [takenLine(v), movesLine(v), frame.info].filter(Boolean).join("\n");
      function redraw() { drawOnline(_m, g, host, frame); }
      function play(uci) {
        rec.moves.push(uci);
        var nv = lc("chess_view", rec);
        if (nv.err) { rec.moves.pop(); return redraw(); }
        var result = null;
        if (nv.status) {
          var winner = null;
          if (nv.status.result !== "1/2-1/2") winner = (nv.status.result === "1-0") === (you === "w") ? host.me() : opp;
          result = {winner: winner, reason: nv.status.reason};
        }
        var state = {moves: rec.moves.slice()};
        if (rec.start) state.start = rec.start;
        host.sendMove(g, state, result);
      }
      playScreen("Chess", boardHtml(v, {flip: you === "b", sel: sel.i, hints: hints, enabled: yourTurn}),
        {status: status, sub: sub, info: info, buttons: frame.buttons},
        {view: "lobby", back: frame.back, more: function () {
          frame.more([{text: "Show possible moves: " + (hints ? "on" : "off"), fn: function () {
            var s = K.get("g_chess", null) || {}; s.hints = !hints; K.put("g_chess", s); redraw();
          }}, {text: "How to play", fn: rulesText}]);
        }});
      bindSquares(function (i) { if (yourTurn) tapSquare(v, you, i, play, redraw); });
    }
    return {open: open, online: online, drawOnline: drawOnline};
  })();
  // ------------------------------------------------------------------ Draughts (bdrcore.lua)
  // Band Draughts' game: English rules, Black at the bottom moves first. Saved as {moves, must} records like the
  // Kobo's (wr.g_draughts, wr.g_draughts_two); online the record {moves, must}, the first player Black.
  // A jump of several steps is tapped one landing square at a time, as on the Kobo.
  var Draughts = (function () {
    var REASON = {pieces: "taking every piece", blocked: "leaving no moves"};
    var levels = null, sel = {key: "", from: null, partial: null, cant: false};
    function sideName(c) { return c === "b" ? "Black" : "White"; }
    function owner(p) { return p === "b" || p === "B" ? "b" : p === "w" || p === "W" ? "w" : null; }
    function row(sq) { return Math.floor((sq - 1) / 8); }
    function col(sq) { return (sq - 1) % 8; }
    function ensureLevels() { if (!levels) levels = lc("dr_levels"); return levels; }
    function prefix() { return sel.partial || (sel.from != null ? [sel.from] : null); }
    function matching(v) {
      var pre = prefix();
      if (!pre) return [];
      return v.legal.filter(function (m) {
        if (m.path.length <= pre.length) return false;
        for (var i = 0; i < pre.length; i++) if (m.path[i] !== pre[i]) return false;
        return true;
      });
    }
    function shownBoard(v) {
      var b = v.board.split("");
      if (!sel.partial || sel.partial.length < 2) return b;
      var from = sel.partial[0], p = b[from - 1];
      b[from - 1] = ".";
      for (var i = 1; i < sel.partial.length; i++) {
        var a = sel.partial[i - 1], c = sel.partial[i];
        b[((row(a) + row(c)) / 2) * 8 + (col(a) + col(c)) / 2] = ".";
      }
      b[sel.partial[sel.partial.length - 1] - 1] = p;
      return b;
    }
    function boardHtml(v, o) {   // o = {flip, hints, enabled, mineSide}
      var b = shownBoard(v), targets = {}, must = {}, last = {};
      if (o.hints || sel.partial) {
        var n = (prefix() || []).length;
        matching(v).forEach(function (m) { targets[m.path[n]] = 1; });
      }
      if (o.hints && o.enabled && !sel.from && !sel.partial && v.must) v.jumps.forEach(function (sq) { must[sq] = 1; });
      if (v.last && !sel.partial) { last[v.last[0]] = 1; last[v.last[v.last.length - 1]] = 1; }
      var cur = sel.partial ? sel.partial[sel.partial.length - 1] : sel.from;
      var html = '<div class="db" role="grid" aria-label="Draughts board">';
      for (var r = 0; r < 8; r++) {
        for (var c = 0; c < 8; c++) {
          var rr = o.flip ? 7 - r : r, cc = o.flip ? 7 - c : c, sq = rr * 8 + cc + 1, dark = (rr + cc) % 2 === 1;
          if (!dark) { html += '<span class="db-sq light"></span>'; continue; }
          var p = b[sq - 1], cls = "db-sq dark";
          if (cur === sq) cls += " sel";
          if (targets[sq]) cls += " to";
          if (must[sq]) cls += " must";
          if (last[sq]) cls += " last";
          html += '<button class="' + cls + '" data-sq="' + sq + '"' + (o.enabled ? "" : " disabled") + ' aria-label="Square ' + sq +
            (p === "." ? ", empty" : ", " + sideName(owner(p)).toLowerCase() + (p === p.toUpperCase() ? " king" : " piece")) + '">' +
            (p === "." ? "" : '<span class="db-p ' + owner(p) + (p === p.toUpperCase() ? " king" : "") + '">' + (p === p.toUpperCase() ? "♛︎" : "") + "</span>") +
            "</button>";
        }
      }
      return html + "</div>";
    }
    function countText(v) {
      function part(side, a) { var t = sideName(side) + ": " + (a[0] + a[1]); if (a[1]) t += a[1] === 1 ? " (1 king)" : " (" + a[1] + " kings)"; return t; }
      return part("b", v.count.b) + "   " + part("w", v.count.w);
    }
    // A tap: pick a piece, then its landing squares one at a time; play(text) when a whole move is tapped.
    function tapSquare(v, mineSide, sq, play, redraw) {
      if (sel.partial) {
        var n = sel.partial.length, next = matching(v).filter(function (m) { return m.path[n] === sq; });
        if (!next.length) { if (sq === sel.partial[0] && n === 1) { sel.partial = null; sel.from = null; } return redraw(); }
        return advance(sq, next, play, redraw);
      }
      if (sel.from != null) {
        if (sq === sel.from) { sel.from = null; sel.cant = false; return redraw(); }
        var nx = matching(v).filter(function (m) { return m.path[1] === sq; });
        if (nx.length) { sel.partial = [sel.from]; return advance(sq, nx, play, redraw); }
      }
      var p = shownBoard(v)[sq - 1];
      if (owner(p) === mineSide) {
        sel.from = sq;
        sel.cant = !v.legal.some(function (m) { return m.path[0] === sq; });
      } else { sel.from = null; sel.cant = false; }
      redraw();
    }
    function advance(sq, next, play, redraw) {
      sel.partial.push(sq);
      for (var i = 0; i < next.length; i++) {
        if (next[i].path.length === sel.partial.length) {
          var text = next[i].path.join("-");
          sel.partial = null; sel.from = null; sel.cant = false;
          return play(text);
        }
      }
      redraw();   // more to jump: show where it's got to
    }
    function turnHint(v, mustTake) {
      if (sel.partial) return "Keep jumping: tap the next square.";
      if (sel.from != null && sel.cant) {
        if (v.must && v.jumps.length) return "You must take a piece: use one of the ringed pieces.";
        return "That piece can't move. Try another one.";
      }
      if (sel.from != null) return "Now tap where it goes.";
      return null;
    }
    function rulesText() {
      tell("Draughts (English rules): pieces move one square diagonally forwards onto dark squares. Take a piece by " +
        "jumping over it onto the empty square behind; if the same piece can jump again it must carry on (tap each " +
        "landing square in turn). With \"Must take\" on, if you can take you have to. A piece reaching the far row " +
        "becomes a king and can move backwards too. You win by taking every piece or leaving the other side no moves; " +
        "40 moves each with only kings moving and nothing taken is a draw. Black moves first.");
    }

    function open(game, mode) {
      withRules(game, function () {
        ensureLevels();
        var two = mode === "two", key = two ? "g_draughts_two" : "g_draughts";
        var s = K.get(key, null) || {}, shared = two ? (K.get("g_draughts", null) || {}) : s;
        if (!(s.level >= 1 && s.level <= levels.levels.length)) s.level = levels["default"];
        if (typeof s.hints !== "boolean") s.hints = typeof shared.hints === "boolean" ? shared.hints : true;
        if (typeof s.must !== "boolean") s.must = typeof shared.must === "boolean" ? shared.must : true;
        if (!s.stats || typeof s.stats !== "object") s.stats = {};
        var cur = s.cur, v = null, thinking = false;
        sel = {key: "local-" + key, from: null, partial: null, cant: false};
        function save() { K.put(key, s); }
        function fresh(you) {
          stopThinking(); thinking = false;
          cur = s.cur = {moves: [], must: s.must, you: two ? "b" : you};
          v = lc("dr_view", cur); sel.from = sel.partial = null; save();
        }
        function load() {
          if (!cur || !(cur.you === "b" || cur.you === "w") || !Array.isArray(cur.moves)) return false;
          var x = lc("dr_view", cur);
          if (x.err) return false;
          v = x; return true;
        }
        if (!load()) fresh("b");
        function over() { return !!cur.result; }
        function moverOf(i) { return i % 2 === 1 ? "b" : "w"; }
        function youHaveMoved() { for (var i = 1; i <= cur.moves.length; i++) if (moverOf(i) === cur.you) return true; return false; }
        function score(abandoned) {
          if (two || cur.scored) return;
          cur.scored = true;
          var st = s.stats[s.level] = s.stats[s.level] || {won: 0, drawn: 0, lost: 0};
          var k = abandoned ? "lost" : cur.result === "draw" ? "drawn" : cur.result === cur.you ? "won" : "lost";
          st[k] = (st[k] || 0) + 1;
        }
        function apply(text) {
          cur.moves.push(text);
          var x = lc("dr_view", cur);
          if (x.err) { cur.moves.pop(); return false; }
          v = x;
          if (v.status) { cur.result = v.status.winner || "draw"; cur.reason = v.status.reason; score(false); }
          save();
          return true;
        }
        function computerMove() {
          if (two || over() || v.side === cur.you || thinking) return;
          thinking = true; draw();
          var at = cur.moves.length, mine = cur;
          think("dr_think", [{moves: cur.moves, must: cur.must}, s.level], lc("dr_think_seconds", s.level)).then(function (r) {
            if (r === null || mine !== cur || cur.moves.length !== at) return;
            thinking = false;
            var ok = r && r.move && v.legal.some(function (m) { return m.path.join("-") === r.move; });
            if (ok) apply(r.move); else if (v.legal.length) apply(v.legal[0].path.join("-"));
            if (K.S.view === "game") draw();
          }).catch(function () {
            thinking = false;
            if (mine === cur && cur.moves.length === at && v.legal.length) apply(v.legal[0].path.join("-"));
            if (K.S.view === "game") draw();
          });
        }
        function play(text) {
          if (!apply(text)) return draw();
          draw();
          computerMove();
        }
        function tap(sq) {
          if (over() || thinking || (!two && v.side !== cur.you)) return;
          tapSquare(v, two ? v.side : cur.you, sq, play, draw);
        }
        function newGame() {
          if (two) {
            var go = function () { fresh("b"); draw(); };
            if (over() || !cur.moves.length) return go();
            return confirmThen("Stop this game and start a new one?", go);
          }
          var start = function (you) { if (!over() && youHaveMoved()) score(true); fresh(you); draw(); computerMove(); };
          var choose = function () {
            menu([{text: "Me against the computer: I'm Black (I start)", fn: function () { start("b"); }},
                  {text: "Me against the computer: I'm White", fn: function () { start("w"); }}]);
          };
          if (over() || !cur.moves.length) return choose();
          if (!youHaveMoved()) return confirmThen("Stop this game and start a new one?", choose);
          confirmThen("Give up this game and start a new one?\n\nIt will count as a lost game.", choose);
        }
        function takeBack() {
          var n = cur.moves.length, cut = null;
          if (two) cut = n > 0 ? n : null;
          else for (var i = n; i >= 1; i--) if (moverOf(i) === cur.you) { cut = i; break; }
          if (!cut) return tell(two ? "There are no moves to take back yet." : "There's no move of yours to take back yet.");
          stopThinking(); thinking = false;
          cur.moves.length = cut - 1;
          delete cur.result; delete cur.reason;
          v = lc("dr_view", cur); sel.from = sel.partial = null; save(); draw();
        }
        function hintsItem() { return {text: "Show possible moves: " + (s.hints ? "on" : "off"), fn: function () { s.hints = !s.hints; save(); draw(); }}; }
        function mustItem() {
          return {text: "Must take: " + (s.must ? "on" : "off") + " (from the next game)", fn: function () {
            s.must = !s.must; save();
            tell(s.must ? "Must take is on: if you can take a piece, you have to. This starts with the next new game."
              : "Must take is off: you can choose not to take. This starts with the next new game.");
          }};
        }
        function more() {
          if (two) return menu([{text: "New game", fn: newGame}, {text: "Take back the last move", fn: takeBack}, hintsItem(), mustItem(), {text: "How to play", fn: rulesText}]);
          menu([{text: "New game", fn: newGame},
            {text: "Computer strength: " + levels.levels[s.level - 1], fn: function () {
              menu(levels.levels.map(function (name, i) {
                return {text: (i + 1) + "  " + name + (i + 1 === s.level ? "  ✓" : ""), fn: function () { s.level = i + 1; save(); draw(); }};
              }));
            }},
            {text: "Take back my last move", fn: takeBack}, hintsItem(), mustItem(),
            {text: "Your scores", fn: function () { tell(scoreLines(levels.levels, s.stats)); }},
            {text: "How to play", fn: rulesText}]);
        }
        function status() {
          if (cur.result) {
            if (cur.result === "draw") return "A draw: 40 moves each with nothing taken.";
            var why = REASON[cur.reason] || "";
            if (two) return sideName(cur.result) + " wins by " + why + "! Well played.";
            return cur.result === cur.you ? "You win by " + why + "! Well played." : "The computer wins by " + why + ".";
          }
          var h = turnHint(v);
          if (h) return h;
          if (two || v.side === cur.you) {
            var t = two ? sideName(v.side) + "'s turn." : "Your turn (" + sideName(v.side) + ").";
            return t + (v.must && v.jumps.length ? " You must take!" : "");
          }
          return thinking ? "The computer is thinking…" : "The computer's move.";
        }
        function draw() {
          var mine = !over() && !thinking && (two || v.side === cur.you);
          var sub = two ? "Two players on this device: take turns. Black starts." :
            "Computer: " + levels.levels[s.level - 1] + " (" + s.level + " of " + levels.levels.length + ")";
          if (cur.must === false) sub += " Must take is off in this game.";
          playScreen("Draughts", boardHtml(v, {flip: !two && cur.you === "w", hints: s.hints, enabled: mine}),
            {status: status(), sub: sub, info: countText(v),
             buttons: [{text: "New game", go: over(), fn: newGame}, {text: "Take back", fn: takeBack}]},
            {more: more, back: function () { stopThinking(); showGamesHome(); }});
          bindSquares(tap);
        }
        save();
        draw();
        computerMove();
      });
    }

    // online: {moves, must}; the first player (players[0]) is Black. A rematch keeps the last game's "Must take".
    function online(_m, prev) {
      if (prev && typeof prev === "object") return {moves: [], must: prev.must !== false};
      return {moves: [], must: (K.get("g_draughts", null) || {}).must !== false};
    }
    function drawOnline(_m, g, host, frame) {
      ensureLevels();
      var st = g.state && typeof g.state === "object" ? g.state : {};
      var rec = {moves: Array.isArray(st.moves) ? st.moves.slice() : [], must: st.must !== false};
      var v = lc("dr_view", rec), broken = false;
      if (v.err) { broken = true; rec.moves = []; v = lc("dr_view", rec); }
      var hints = (K.get("g_draughts", null) || {}).hints !== false;
      var you = g.players && g.players[0] === host.me() ? "b" : "w", opp = host.opponent(g) || "?";
      var key = g.id + "|" + g.version;
      if (sel.key !== key) sel = {key: key, from: null, partial: null, cant: false};
      var yourTurn = !broken && !v.status && host.canMove(g) && v.side === you && !frame.disabled, status;
      if (broken) status = "This game couldn't be read on this device.";
      else if (v.status) {
        if (!v.status.winner) status = "A draw: 40 moves each with nothing taken.";
        else status = v.status.winner === you ? "You win by " + REASON[v.status.reason] + "! Well played." : opp + " wins by " + REASON[v.status.reason] + ".";
      } else if (g.status !== "active") status = host.endText(g);
      else if (g.draw_offer === opp) status = opp + " offers a draw.";
      else if (yourTurn) status = turnHint(v) || ("Your turn (" + sideName(you) + ")." + (v.must && v.jumps.length ? " You must take!" : ""));
      else if (v.side === you && g.status === "active") status = "Sending your move…";
      else status = opp + "'s move…" + (g.draw_offer === host.me() ? " (You've offered a draw.)" : "");
      var sub = "Playing " + opp + ": you are " + sideName(you) + ".";
      if (!rec.must) sub += " Must take is off in this game.";
      if (g.status === "active" && g.draw_offer === opp) sub += " Accept the draw, or say no thanks (making a move also says no).";
      function redraw() { drawOnline(_m, g, host, frame); }
      function play(text) {
        rec.moves.push(text);
        var nv = lc("dr_view", rec);
        if (nv.err) { rec.moves.pop(); return redraw(); }
        var result = null;
        if (nv.status) result = {winner: nv.status.winner ? (nv.status.winner === you ? host.me() : opp) : null, reason: nv.status.reason};
        host.sendMove(g, {moves: rec.moves.slice(), must: rec.must}, result);
      }
      playScreen("Draughts", boardHtml(v, {flip: you === "w", hints: hints, enabled: yourTurn}),
        {status: status, sub: sub, info: [countText(v), frame.info].filter(Boolean).join("\n"), buttons: frame.buttons},
        {view: "lobby", back: frame.back, more: function () {
          frame.more([{text: "Show possible moves: " + (hints ? "on" : "off"), fn: function () {
            var s = K.get("g_draughts", null) || {}; s.hints = !hints; K.put("g_draughts", s); redraw();
          }}, {text: "How to play", fn: rulesText}]);
        }});
      bindSquares(function (sq) { if (yourTurn) tapSquare(v, you, sq, play, redraw); });
    }
    return {open: open, online: online, drawOnline: drawOnline};
  })();
  // ------------------------------------------------------------------ Hangman (bhangcore.lua, bhangwords.lua)
  // On your own: words from Band Hangman's band word list (wr.g_hang, as the Kobo's "hangman" save). Online: band
  // words set for the whole band (the lobby's "words"); the website scores your letters.
  var Hangman = (function () {
    var ROWS = ["ABCDEFGHIJKLM", "NOPQRSTUVWXYZ"];
    function gallows(wrong) {
      var parts = [
        '<circle cx="88" cy="42" r="10"/>', '<line x1="88" y1="52" x2="88" y2="88"/>',
        '<line x1="88" y1="60" x2="74" y2="74"/>', '<line x1="88" y1="60" x2="102" y2="74"/>',
        '<line x1="88" y1="88" x2="76" y2="108"/>', '<line x1="88" y1="88" x2="100" y2="108"/>'];
      return '<svg class="hg" viewBox="0 0 130 130" role="img" aria-label="' + wrong + ' of 6 wrong">' +
        '<g class="hg-frame"><line x1="12" y1="122" x2="70" y2="122"/><line x1="30" y1="122" x2="30" y2="10"/>' +
        '<line x1="30" y1="10" x2="88" y2="10"/><line x1="30" y1="30" x2="50" y2="10"/><line x1="88" y1="10" x2="88" y2="32"/></g>' +
        '<g class="hg-man">' + parts.slice(0, wrong).join("") + "</g></svg>";
    }
    function wordHtml(masked) {
      // "_ O U _ A" with three spaces between words: each word kept whole, letters spaced
      return '<div class="hg-word" aria-label="The word">' + masked.split("   ").map(function (w) {
        return '<span class="hg-w">' + w.split(" ").map(function (c) { return "<b>" + esc(c === "_" ? " " : c) + "</b>"; }).join("") + "</span>";
      }).join("") + "</div>";
    }
    function keysHtml(guessed, enabled) {
      return '<div class="hg-keys">' + ROWS.join("").split("").map(function (c) {
        var done = guessed.indexOf(c) >= 0;
        return '<button class="wr-btn hg-key" data-key="' + c + '"' + (done || !enabled ? " disabled" : "") + ">" + c + "</button>";
      }).join("") + "</div>";
    }
    function bindKeys(fn) {
      Array.prototype.forEach.call(document.querySelectorAll(".hg-key"), function (b) {
        b.onclick = function () { fn(b.getAttribute("data-key")); };
      });
    }
    function wrongLine(v) {
      if (!v.wrong.length) return "Wrong letters: none yet (" + v.max + " allowed)";
      return "Wrong letters: " + v.wrong.join(" ") + "  (" + v.wrong.length + " of " + v.max + ")";
    }
    function screen(v, panel, opts) {
      var html = (v.hint ? '<div class="gm-sub muted">Hint: ' + esc(v.hint) + "</div>" : "") +
        wordHtml(v.over && !v.won ? v.shown : v.masked) + (panel.keys || "");
      playScreen("Hangman", gallows(Math.min(v.wrong.length, v.max)), {status: panel.status, sub: panel.sub, info: panel.info,
        html: html, buttons: panel.buttons}, Object.assign({boardClass: "hg-board"}, opts));
    }
    function rulesText() {
      tell("Guess the word one letter at a time. The hint says what kind of word it is: an instrument, a musical term " +
        "or something from band life. Every wrong letter adds to the drawing. Six wrong letters and the word is lost. " +
        "Your game is kept on this device after every letter.");
    }

    function open(game) {
      withRules(game, function () {
        var s = K.get("g_hang", null) || {};
        ["played", "won", "streak", "best_streak"].forEach(function (k) { s[k] = +s[k] || 0; });
        var v = null;
        function save() { K.put("g_hang", s); }
        function newWord() {
          var r = lc("hang_new", s.recent || []);
          s.recent = r.recent; s.cur = r.game; v = lc("hang_view", s.cur); save();
        }
        if (!s.cur || (v = lc("hang_view", s.cur)).err) newWord();
        function score(won) {
          if (s.cur.scored) return;
          s.cur.scored = true;
          s.played++;
          if (won) { s.won++; s.streak++; s.best_streak = Math.max(s.best_streak, s.streak); } else s.streak = 0;
        }
        function guess(letter) {
          var r = lc("hang_guess", s.cur, letter);
          if (r.result === "already" || r.result === "over") return;
          s.cur.guessed = r.game.guessed; v = r.view;
          if (v.over) score(v.won);
          save(); draw();
        }
        function askNew() {
          var go = function () { if (!v.over) score(false); newWord(); draw(); };
          if (v.over || !s.cur.guessed) return go();
          confirmThen("Give up on this word and start a new one?\n\nIt will count as a lost game.", go);
        }
        function draw() {
          var status = v.won ? "Well done! You got it with " + v.wrong.length + " wrong." :
            v.lost ? "Out of guesses. Better luck with the next one!" : wrongLine(v);
          var sub = s.played ? "Words guessed: " + s.won + " of " + s.played + (s.streak > 1 ? "  ·  run of " + s.streak : "") : "";
          screen(v, {status: status, sub: sub, keys: v.over ? "" : keysHtml(s.cur.guessed, true),
            buttons: [{text: "New word", go: v.over, fn: askNew}]},
            {more: function () {
              menu([{text: "New word", fn: askNew},
                {text: "Your scores", fn: function () {
                  tell("Words played: " + s.played + "\nWords guessed: " + s.won + "\nCurrent run: " + s.streak + "\nBest run: " + s.best_streak);
                }}, {text: "How to play", fn: rulesText}]);
            }, back: function () { showGamesHome(); }});
          bindKeys(guess);
        }
        save();
        draw();
      });
    }

    // A band word: you play your own copy; each letter goes to the website (host.sendProgress), which scores it.
    function drawWord(w, host, frame) {
      var cur = {word: w.word, hint: w.hint, guessed: (w.mine && w.mine.guessed) || ""};
      var v = lc("hang_view", cur), broken = !!v.err;
      if (broken) v = {word: "?", hint: "", guessed: "", masked: "?", shown: "?", wrong: [], won: false, lost: false, over: false, max: 6};
      var playing = !broken && !w.setter && w.status === "open" && !v.over;
      var status;
      if (broken) status = "This word couldn't be read on this device.";
      else if (v.won) status = "You got it with " + v.wrong.length + " wrong! " + (6 - v.wrong.length) + " points.";
      else if (v.lost) status = "Out of guesses. The word was " + v.word + ". No points this time.";
      else if (w.status !== "open") status = "This word has closed. It was " + v.word + ".";
      else status = wrongLine(v);
      var others = (w.played || 0) - (w.mine ? 1 : 0);
      var sub = "A word from " + (w.from || "?") + "." + (others > 0 ? " " + (others === 1 ? "1 other has played it." : others + " others have played it.") : "");
      function guess(letter) {
        if (!host.canPlayWord(w)) return;
        var r = lc("hang_guess", cur, letter);
        if (r.result === "already" || r.result === "over") return;
        host.sendProgress(w, r.game.guessed, r.view.wrong.length, r.view.won ? "solved" : r.view.lost ? "hanged" : null);
      }
      screen(v, {status: status, sub: sub, info: frame.info, keys: playing ? keysHtml(cur.guessed, host.canPlayWord(w)) : "",
        buttons: frame.buttons}, {view: "lobby", back: frame.back, more: frame.more});
      bindKeys(guess);
    }
    return {open: open, drawWord: drawWord};
  })();
  // ------------------------------------------------------------------ Mouthpiece Showdown (bmpscards, bmpscore, bmpsdraw)
  // Against the computer (wr.g_showdown, as the Kobo's "showdown" save: {g, level, short, deck, stats}) or a band
  // member online (bmpsonline.lua's protocol: the state is the bmpscore game, side "you" = players[0], who picks first;
  // one move = one round; the turn stays with the chooser only after a win). Rounds already seen online are kept in
  // wr.sd_seen {game id: rounds}, so each player sees every round face up once.
  var Showdown = (function () {
    var PAUSE = 1200;                     // ms the computer "reads its card" before choosing (bmpsgame's COMPUTER_PAUSE)
    var meta = null, cardCache = {}, run = 0;
    function M() { if (!meta) meta = lc("sd_meta"); return meta; }
    function card(id) { if (!cardCache[id]) cardCache[id] = lc("sd_card", id); return cardCache[id]; }
    function deckName(id) { return (M().decks.filter(function (d) { return d.id === id; })[0] || {}).name || "?"; }
    function catName(key) { return (M().cats.filter(function (c) { return c.key === key; })[0] || {}).name || key; }
    function title(c) { return c.model + (c.nick ? " “" + c.nick + "”" : ""); }
    function value(c, key) { return c.rows.filter(function (r) { return r.key === key; })[0]; }

    // The cross-section (bmpsdraw.profile, sampled by the glue): every card at one scale, rim at the left.
    function drawing(c) {
      var W = M().max_length, H = M().max_width, x0 = (W - c.length) / 2, cy = H / 2;
      var top = [], bot = [];
      c.draw.forEach(function (p) { top.push((x0 + p[0]).toFixed(2) + "," + (cy - p[2]).toFixed(2)); bot.push((x0 + p[0]).toFixed(2) + "," + (cy + p[1]).toFixed(2)); });
      var topIn = [], botOut = [];
      for (var i = c.draw.length - 1; i >= 0; i--) {
        var p = c.draw[i];
        topIn.push((x0 + p[0]).toFixed(2) + "," + (cy - p[1]).toFixed(2));
        botOut.push((x0 + p[0]).toFixed(2) + "," + (cy + p[2]).toFixed(2));
      }
      return '<svg class="sd-draw" viewBox="0 0 ' + W + " " + H + '" role="img" aria-label="' + esc(title(c)) + ' cut in half lengthways">' +
        '<polygon points="' + top.concat(topIn).join(" ") + '"/><polygon points="' + bot.concat(botOut).join(" ") + '"/>' +
        '<line x1="' + (x0 - 2) + '" y1="' + cy + '" x2="' + (x0 + c.length + 2) + '" y2="' + cy + '"/></svg>';
    }
    // One card face up. opts: choose (rows are buttons), cat (the chosen category, shown inverted), tag (a word on the card)
    function faceUp(id, opts) {
      var c = card(id);
      opts = opts || {};
      var rows = c.rows.map(function (r) {
        var cls = "sd-row" + (opts.cat === r.key ? " on" : "") + (r.missing ? " miss" : "");
        var label = esc(r.name) + (r.low ? ' <small>(lowest wins)</small>' : "");
        var inner = '<span class="sd-l">' + label + '</span><span class="sd-v">' + esc(r.value) + "</span>";
        return opts.choose ? '<button class="' + cls + '" data-cat="' + r.key + '">' + inner + "</button>" :
          '<div class="' + cls + '">' + inner + "</div>";
      }).join("");
      return '<div class="sd-card' + (opts.choose ? " can" : "") + '">' + (opts.tag ? '<div class="sd-tag">' + esc(opts.tag) + "</div>" : "") +
        '<div class="sd-title">' + esc(title(c)) + '</div><div class="sd-maker">' + esc(c.maker + " · " + c.inst) + "</div>" +
        drawing(c) + '<div class="sd-rows">' + rows + "</div></div>";
    }
    function faceDown(label, pile) {
      return '<div class="sd-card down"><div class="sd-title">' + esc(label) + '</div><div class="sd-q">?</div><div class="sd-maker">' + esc(pile) + "</div></div>";
    }
    function cardsHtml(left, right) { return '<div class="sd-cards">' + left + right + "</div>"; }
    function bindRows(fn) {
      Array.prototype.forEach.call(document.querySelectorAll("#gm-board [data-cat]"), function (b) {
        b.onclick = function () { fn(b.getAttribute("data-cat")); };
      });
    }
    function say(id, key) { var r = value(card(id), key); return r.missing ? "unpublished one" : r.value; }
    // What happened in the last round. names: {me, them, themYour} as bmpsgame / bmpsonline word it.
    function roundText(last, mine, theirs, them) {
      var cat = catName(last.cat), vm = say(last[mine], last.cat), vt = say(last[theirs], last.cat);
      if (last.result === "tie") {
        if (value(card(last[mine]), last.cat).missing) return cat + ": neither is published, a tie. Both cards go in the middle.";
        return cat + ": " + vm + " each, a tie. Both cards go in the middle.";
      }
      if (last.result === mine) return cat + ": your " + vm + " beats " + them.poss + " " + vt + ". You win both cards!";
      return cat + ": " + them.poss + " " + vt + " beats your " + vm + ". " + them.wins + " both cards.";
    }
    function counts(g, mine, theirs, themName, sep) {
      var parts = ["You: " + g[mine].length + " cards", themName + ": " + g[theirs].length + " cards", "Deck: " + deckName(g.deck)];
      if (g.pot.length) parts.push("In the middle: " + g.pot.length);
      var n = g.rounds + (g.phase === "choose" ? 1 : 0);
      parts.push(g.max_rounds ? "Round " + Math.min(n, g.max_rounds) + " of " + g.max_rounds : "Round " + n);
      return parts.join(sep);
    }
    function rulesText() {
      tell("Mouthpiece Showdown: brass band mouthpieces from Denis Wick, Mercer & Barker, Vincent Bach, Alliance, Warburton and Randefalk.\n\n" +
        "Each round you both play your top card. Whoever's turn it is picks a category from their own card:\n" +
        "• Cup diameter, Throat, Rim width: the bigger number wins.\n• Price: the cheapest wins.\n" +
        "• Cup depth: the deeper cup wins (Shallow, Medium-shallow, Medium, Medium-deep, Deep).\n\n" +
        "The winner takes both cards (and any in the middle) and picks next. A tie puts both cards in the middle and the other player picks next; the next winner takes the middle cards too.\n\n" +
        "A figure the maker doesn't publish (Bach rim widths, Warburton throats) loses to any number.\n\n" +
        "A short game (the usual one) ends after " + M().short + " rounds: most cards wins. A long game goes on until one side has every card.\n\n" +
        "⋯ menu: New game, Deck, Computer (Clever or Easy), Game length, Your scores, Where the numbers come from. Online games use the deck chosen there and are always short.");
    }
    function settings() {
      var s = K.get("g_showdown", null) || {};
      if (s.level !== "easy") s.level = "clever";
      if (typeof s.short !== "boolean") s.short = true;
      if (!M().decks.some(function (d) { return d.id === s.deck; })) s.deck = M().default_deck;
      if (!s.stats || typeof s.stats !== "object") s.stats = {};
      return s;
    }

    function open(game) {
      withRules(game, function () {
        var s = settings(), me = ++run;
        function save() { K.put("g_showdown", s); }
        function fresh() { s.g = lc("sd_new", s.short, s.deck); }
        if (!s.g || !lc("sd_valid", s.g)) fresh();
        function here() { return me === run && K.S.view === "game" && $("sd-here"); }
        function score() {
          var g = s.g;
          if (g.phase !== "over" || g.scored) return;
          g.scored = true;
          var k = g.winner === "you" ? "won" : g.winner === "kobo" ? "lost" : "drawn";
          s.stats[k] = (s.stats[k] || 0) + 1;
        }
        function play(key) {
          s.g = lc("sd_play", s.g, key).game;
          score(); save(); draw();
        }
        function choose(key) { if (s.g.phase === "choose" && s.g.turn === "you") play(key); }
        function computerTurn() {
          var g = s.g;
          if (g.phase !== "choose" || g.turn !== "kobo") return;
          setTimeout(function () {
            if (!here() || g !== s.g || g.phase !== "choose" || g.turn !== "kobo") return;
            play(lc("sd_computer", g, s.level).key);
          }, PAUSE);
        }
        function nextCard() {
          if (s.g.phase !== "reveal") return;
          s.g = lc("sd_next", s.g).game; save(); draw(); computerTurn();
        }
        function newGame() { fresh(); save(); draw(); computerTurn(); }
        function askNew(text) {
          var g = s.g;
          if (g.phase === "over" || g.rounds === 0) return newGame();
          confirmThen(text || "Start a new game? This one will be lost.", newGame);
        }
        function more() {
          menu([{text: "New game", fn: function () { askNew(); }},
            {text: "Deck: " + deckName(s.deck), fn: function () {
              menu(M().decks.map(function (d) {
                return {text: (d.id === s.deck ? "✓ " : "") + d.name + " (" + d.count + " cards)", fn: function () {
                  if (d.id === s.deck) return;
                  s.deck = d.id; save();
                  askNew("Deal a new game with the " + d.name + " deck? This one will be lost.");
                }};
              }));
            }},
            {text: "Computer: " + (s.level === "easy" ? "Easy" : "Clever"), fn: function () {
              menu([{text: (s.level === "clever" ? "✓ " : "") + "Clever: picks its card's best category", fn: function () { s.level = "clever"; save(); draw(); }},
                {text: (s.level === "easy" ? "✓ " : "") + "Easy: picks any category", fn: function () { s.level = "easy"; save(); draw(); }}]);
            }},
            {text: s.short ? "Game length: short (" + M().short + " rounds)" : "Game length: until one side has every card", fn: function () {
              function set(v) { s.short = v; save(); tell("This is used from your next new game."); }
              menu([{text: (!s.short ? "✓ " : "") + "Until one side has every card", fn: function () { set(false); }},
                {text: (s.short ? "✓ " : "") + "Short: most cards after " + M().short + " rounds", fn: function () { set(true); }}]);
            }},
            {text: "Your scores", fn: function () {
              tell("Games won: " + (s.stats.won || 0) + "\nGames lost: " + (s.stats.lost || 0) + "\nDrawn: " + (s.stats.drawn || 0));
            }},
            {text: "Where the numbers come from", fn: function () { tell(M().sources); }},
            {text: "How to play", fn: rulesText}]);
        }
        function draw() {
          var g = s.g, them = {poss: "the computer's", wins: "It wins"}, left, right, status, lines = [];
          if (g.phase === "choose") {
            var mineId = g.you[0];
            left = mineId ? faceUp(mineId, {choose: g.turn === "you", tag: "Your card"}) : faceDown("Your card", "");
            right = faceDown("Computer's card", g.kobo.length + " cards in its pile");
            status = g.turn === "you" ? "Your turn: tap a category on your card." : "The computer is choosing…";
          } else {
            left = faceUp(g.last.you, {cat: g.last.cat, tag: g.last.result === "you" ? "Wins" : g.last.result === "tie" ? "Tie" : "Your card"});
            right = faceUp(g.last.kobo, {cat: g.last.cat, tag: g.last.result === "kobo" ? "Wins" : g.last.result === "tie" ? "Tie" : "Computer's card"});
            if (g.phase === "over") {
              status = g.winner === "you" ? "You win the game!" : g.winner === "kobo" ? "The computer wins the game." : "A draw: you have the same number of cards.";
              lines.push("Last round: " + roundText(g.last, "you", "kobo", them));
              lines.push("Your games: won " + (s.stats.won || 0) + ", lost " + (s.stats.lost || 0));
            } else {
              status = roundText(g.last, "you", "kobo", them);
              lines.push(g.last.result === "tie" ? (g.turn === "you" ? "A draw: you choose next." : "A draw: the computer chooses next.") :
                g.last.result === "you" ? "You choose next." : "The computer chooses next.");
            }
          }
          var buttons = [];
          if (g.phase === "reveal") buttons.push({text: "Next card", go: true, fn: nextCard});
          else if (g.phase === "over") buttons.push({text: "New game", go: true, fn: newGame});
          playScreen("Mouthpiece Showdown", '<span id="sd-here"></span>' + cardsHtml(left, right), {status: status,
            sub: counts(g, "you", "kobo", "Computer", " · "), info: lines.join("\n"), buttons: buttons},
            {boardClass: "sd-board", more: more, back: function () { run++; showGamesHome(); }});
          bindRows(choose);
        }
        save();
        draw();
        computerTurn();
      });
    }

    // online: a new game's state (a rematch keeps its deck; a challenge uses the deck chosen in ⋯)
    function online(_m, prev) {
      var deck = prev && prev.deck;
      if (!M().decks.some(function (d) { return d.id === deck; })) deck = settings().deck;
      return lc("sd_new", true, deck);
    }
    function seenAll() { var o = K.get("sd_seen", null); return o && typeof o === "object" ? o : {}; }
    function markSeen(id, rounds) {
      var o = seenAll();
      if (Object.keys(o).length > 40) o = {};
      o[id] = rounds; K.put("sd_seen", o);
    }
    function drawOnline(_m, g, host, frame) {
      var st = g.state, me = g.players ? (g.players[0] === host.me() ? "you" : "kobo") : null;
      var other = me === "you" ? "kobo" : "you", them = host.opponent(g) || "?";
      var ok = false;
      try { ok = !!(st && me && lc("sd_valid", st)); } catch (e) { ok = false; }
      var redraw = function () { drawOnline(_m, g, host, frame); };
      var back = {view: "lobby", back: frame.back, more: function () { frame.more([{text: "How to play", fn: rulesText}]); }, boardClass: "sd-board"};
      var fb = frame.buttons.map(function (x) { return {text: x.text, fn: x.fn, go: x.go, disabled: x.disabled}; });
      if (!ok) {
        playScreen("Mouthpiece Showdown", cardsHtml(faceDown("?", ""), faceDown("?", "")), {status: "This game was dealt by another version of Mouthpiece Showdown, so it can't be shown here.",
          sub: "Both players need the same version: on a Kobo, update your games (More games); the Web Reader gets the newest at its next sync. Then start a new game.",
          info: frame.info, buttons: fb}, back);
        return;
      }
      var reveal = st.last && (g.status !== "active" || st.rounds > (+seenAll()[g.id] || 0));
      var left, right, status, lines = [], possThem = {poss: them + "'s", wins: them + " wins"};
      if (reveal) {
        left = faceUp(st.last[me], {cat: st.last.cat, tag: st.last.result === me ? "Wins" : st.last.result === "tie" ? "Tie" : "Your card"});
        right = faceUp(st.last[other], {cat: st.last.cat, tag: st.last.result === other ? "Wins" : st.last.result === "tie" ? "Tie" : them + "'s card"});
      } else {
        var can = g.status === "active" && st.phase === "choose" && st.turn === me && host.canMove(g) && !frame.disabled;
        left = st[me][0] ? faceUp(st[me][0], {choose: can, tag: "Your card"}) : faceDown("Your card", "");
        right = faceDown(them + "'s card", st[other].length + " cards in " + them + "'s pile");
      }
      if (st.phase === "over") {
        status = st.winner === me ? "You win the game!" : (st.winner === "you" || st.winner === "kobo") ? them + " wins the game." :
          "A draw: you have the same number of cards.";
      } else if (g.status !== "active") status = host.endText(g);
      else if (reveal) status = roundText(st.last, me, other, possThem);
      else if (st.turn === me) status = frame.disabled ? "Sending…" : "Your turn: tap a category on your card.";
      else status = "Waiting for " + them + " to choose…";
      if (reveal && st.phase !== "over" && g.status === "active") lines.push(st.turn === me ? "You choose next." : them + " chooses next.");
      if (st.phase === "over" && st.last) lines.push("Last round: " + roundText(st.last, me, other, possThem));
      if (frame.info) lines.push(frame.info);
      var buttons = fb;
      if (reveal && g.status === "active") buttons = [{text: "Next card", go: true, fn: function () { markSeen(g.id, st.rounds); redraw(); }}].concat(fb);
      playScreen("Mouthpiece Showdown", cardsHtml(left, right), {status: status, sub: counts(st, me, other, them, " · "),
        info: lines.join("\n"), buttons: buttons}, back);
      bindRows(function (key) {
        if (!host.canMove(g) || st.phase !== "choose" || st.turn !== me) return;
        var ns = lc("sd_play", st, key).game;
        if (ns.phase !== "over") ns = lc("sd_next", ns).game;
        var result = null;
        if (ns.phase === "over") result = {winner: ns.winner === "you" || ns.winner === "kobo" ? g.players[ns.winner === "you" ? 0 : 1] : null, reason: "cards"};
        host.sendMove(g, ns, result, ns.phase !== "over" && ns.turn === me);
      });
    }
    return {open: open, online: online, drawOnline: drawOnline};
  })();
  WR_GAMES.chess.online = Chess.online;
  WR_GAMES.chess.drawOnline = Chess.drawOnline;
  WR_GAMES.draughts.online = Draughts.online;
  WR_GAMES.draughts.drawOnline = Draughts.drawOnline;
  WR_GAMES.hangman.drawWord = Hangman.drawWord;
  WR_GAMES.ttt.online = Ttt.online;
  WR_GAMES.ttt.drawOnline = Ttt.drawOnline;
  WR_GAMES.showdown.online = Showdown.online;
  WR_GAMES.showdown.drawOnline = Showdown.drawOnline;

  // The lobby asks the game (by id) for these: put the WR_GAMES entry's online helpers onto the website's game.
  var openLobby = Lobby.open;
  Lobby.open = function (game) {
    var w = WR_GAMES[game.id];
    openLobby(Object.assign({}, w, game));   // the game's screens and flags (first/second, draws, words)
  };

  window.WRGames = {init: init, afterSync: afterSync, tile: tile, bindTile: bindTile, shown: shown, open: showGamesHome,
    stop: function () { stopThinking(); stopNet(); Chat.stop(); }, _rules: rules, _lc: function () { return lc.apply(null, arguments); }};
})();
