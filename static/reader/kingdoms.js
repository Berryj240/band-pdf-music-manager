/* Kingdoms in the Web Reader (22 Dec 2026, John), loaded after games.js.

   Every RULE is Band Kingdoms' own Lua (bkingrules, bkingmap, bkingcore, bkingai, bkingturn, bkingpack), run unchanged;
   the world itself stays inside the Lua engine and wrglue.lua's WR.k_* answers what this screen asks (k_view, k_unit,
   k_city…) and does what the player chooses (k_do, k_attack, k_pass…). This file draws the map and the panel, as
   bkinggame / bkingview / bkingcity / bkingover do on a Kobo, with colour as well as each side's shape.
   On this device: people and computers, saved after every action in wr.g_kingdoms {s, x, y, new_game}. Online: two band
   members through the lobby, one whole turn a move; the state is {s = the packed world}, the same as a Kobo sends. */
(function () {
  "use strict";
  var T = window.WRGames.kit, lc = T.lc, $ = T.$, esc = T.esc;
  function K() { return T.k(); }
  var INK = "#1d2421", SIDE = ["#008060", "#c8641b", "#4a5fc1"], DARK_SIDE = ["#1fa87f", "#d0762f", "#7b8ce0"];
  var GROUND = {w: "#bcd9ea", g: "#d3e6b8", p: "#efe7bd", f: "#a8cb98", h: "#dfcba2", m: "#cbc6c0"};
  var MARK = ["●", "■", "◆"], SQ3 = Math.sqrt(3);
  var meta = null, V = null, MEM = {};      // MEM: an online turn begun but not sent yet {key: {s, begun}}

  function M() { if (!meta) meta = lc("k_meta"); return meta; }
  function seed() { return Math.floor(Date.now() / 1000) % 2147483000 + 1 + Math.floor(Math.random() * 100000); }
  function br(t) { return esc(t).replace(/\n/g, "<br>"); }

  // ---------------------------------------------------------------- pop-ups: resolve to the button's index, or null
  function pop(html, items, cls) {
    return new Promise(function (done) {
      var d = K().dialog(html + '<div class="kg-opts ' + (cls || "") + '">' + items.map(function (it, i) {
        return '<button class="wr-btn' + (it.go ? " go" : "") + '" data-i="' + i + '"' + (it.off ? " disabled" : "") + ">" + (it.html || esc(it.text)) + "</button>";
      }).join("") + "</div>");
      d.addEventListener("click", function (ev) {
        if (ev.target === d) return done(null);           // (the dialog closes itself)
        var b = ev.target.closest && ev.target.closest("[data-i]");
        if (!b) return;
        d.remove(); done(+b.getAttribute("data-i"));
      });
    });
  }
  function say(text) { return pop('<div class="kg-say">' + br(text) + "</div>", [{text: "OK"}]); }

  // ---------------------------------------------------------------- hexes (pointy tops; odd rows half a hex right)
  function centre(i, hw) {
    var c = (i - 1) % M().w, r = Math.floor((i - 1) / M().w);
    return [hw * (c + 0.5 + (r % 2) * 0.5), hw / SQ3 * (1 + 1.5 * r)];
  }
  function mapSize(hw) { return [hw * (M().w + 0.5), hw / SQ3 * (2 + 1.5 * (M().h - 1))]; }
  function tileAt(x, y, hw) {
    var best = 0, bd = hw * hw / 3;
    for (var i = 1; i <= M().w * M().h; i++) {
      var p = centre(i, hw), d = (p[0] - x) * (p[0] - x) + (p[1] - y) * (p[1] - y);
      if (d < bd) { best = i; bd = d; }
    }
    return best;
  }
  function hexPath(x, cx, cy, r) {
    x.beginPath();
    for (var k = 0; k < 6; k++) { var a = Math.PI / 180 * (60 * k - 90); x[k ? "lineTo" : "moveTo"](cx + r * Math.cos(a), cy + r * Math.sin(a)); }
    x.closePath();
  }
  function shape(x, side, cx, cy, r) {
    x.beginPath();
    if (side === 2) x.rect(cx - r * 0.86, cy - r * 0.86, r * 1.72, r * 1.72);
    else if (side === 3) { x.moveTo(cx, cy - r * 1.12); x.lineTo(cx + r * 1.12, cy); x.lineTo(cx, cy + r * 1.12); x.lineTo(cx - r * 1.12, cy); x.closePath(); }
    else x.arc(cx, cy, r, 0, 7);
  }
  function symbol(x, t, cx, cy, s) {
    x.lineWidth = Math.max(1, s / 26); x.lineCap = "round"; x.beginPath();
    if (t === "w") {
      x.strokeStyle = "#7fb0cc";
      [-0.08, 0.08].forEach(function (d) { x.moveTo(cx - s * 0.2, cy + d * s); x.quadraticCurveTo(cx - s * 0.1, cy + (d - 0.09) * s, cx, cy + d * s); x.quadraticCurveTo(cx + s * 0.1, cy + (d + 0.09) * s, cx + s * 0.2, cy + d * s); });
      x.stroke();
    } else if (t === "f") {
      x.fillStyle = "#4d7d48";
      [[-0.16, 0.08], [0.16, 0.08], [0, -0.08]].forEach(function (d) { var a = cx + d[0] * s, b = cy + d[1] * s; x.moveTo(a, b - s * 0.17); x.lineTo(a + s * 0.12, b + s * 0.09); x.lineTo(a - s * 0.12, b + s * 0.09); x.closePath(); });
      x.fill();
    } else if (t === "h") {
      x.strokeStyle = "#8a6f3a"; x.arc(cx - s * 0.1, cy + s * 0.08, s * 0.14, Math.PI, 0); x.moveTo(cx + s * 0.06, cy + s * 0.02); x.arc(cx + s * 0.16, cy + s * 0.08, s * 0.11, Math.PI * 1.15, 0); x.stroke();
    } else if (t === "m") {
      x.fillStyle = "#6d6863"; x.moveTo(cx - s * 0.26, cy + s * 0.17); x.lineTo(cx - s * 0.06, cy - s * 0.2); x.lineTo(cx + s * 0.06, cy + s * 0.02); x.lineTo(cx + s * 0.13, cy - s * 0.08); x.lineTo(cx + s * 0.27, cy + s * 0.17); x.closePath(); x.fill();
    } else if (t === "g") {
      x.strokeStyle = "#8db26c";
      [[-0.2, -0.1], [0.18, -0.16], [0, 0.18]].forEach(function (d) { var a = cx + d[0] * s, b = cy + d[1] * s; x.moveTo(a - s * 0.05, b - s * 0.06); x.lineTo(a - s * 0.02, b + s * 0.03); x.moveTo(a + s * 0.05, b - s * 0.06); x.lineTo(a + s * 0.02, b + s * 0.03); });
      x.stroke();
    }
  }
  function word(x, t, cx, cy, size, col) {
    x.fillStyle = col; x.font = "700 " + size + "px " + getComputedStyle(document.body).fontFamily;
    x.textAlign = "center"; x.textBaseline = "alphabetic"; x.fillText(t, cx, cy + size * 0.36);
  }
  function fitCanvas(cv, w, h) {
    var r = Math.min(3, window.devicePixelRatio || 1);
    if (cv.width !== Math.round(w * r) || cv.height !== Math.round(h * r)) { cv.width = Math.round(w * r); cv.height = Math.round(h * r); }
    var x = cv.getContext("2d");
    x.setTransform(r, 0, 0, r, 0, 0);
    x.fillStyle = "#eceeeb"; x.fillRect(0, 0, w, h);
    return x;
  }

  // The map: v = k_view's answer; ox, oy = how far it's scrolled; small = the whole map (no letters or symbols).
  function paintMap(x, v, hw, ox, oy, w, h, small) {
    var r = hw / SQ3, n = M().w * M().h, road = {}, city = {}, i, p;
    function on(k) { p = centre(k, hw); p[0] -= ox; p[1] -= oy; return p[0] > -hw && p[0] < w + hw && p[1] > -hw && p[1] < h + hw; }
    v.roads.forEach(function (k) { road[k] = 1; });
    v.cities.forEach(function (c) { city[c.i] = c; });
    for (i = 1; i <= n; i++) {
      if (v.seen[i - 1] !== "1" || !on(i)) continue;
      var t = v.terrain[i - 1];
      hexPath(x, p[0], p[1], r); x.fillStyle = GROUND[t]; x.fill();
      x.strokeStyle = "rgba(40,50,45,0.28)"; x.lineWidth = small ? 0.5 : 1; x.stroke();
      if (!small) symbol(x, t, p[0], p[1], hw);
      if (v.vis[i - 1] !== "1") { hexPath(x, p[0], p[1], r); x.fillStyle = "rgba(60,70,65,0.16)"; x.fill(); }   // not in sight now
    }
    if (!small) {
      x.strokeStyle = "#7a5a34"; x.lineWidth = Math.max(2, hw / 14); x.lineCap = "round";
      v.roads.forEach(function (k) {
        if (!on(k)) return;
        var a = p, row = Math.floor((k - 1) / M().w), any = false;
        (row % 2 ? [[-1, 0], [1, 0], [0, -1], [1, -1], [0, 1], [1, 1]] : [[-1, 0], [1, 0], [-1, -1], [0, -1], [-1, 1], [0, 1]]).forEach(function (d) {
          var c = (k - 1) % M().w + d[0], q = row + d[1];
          if (c < 0 || c >= M().w || q < 0 || q >= M().h || !road[q * M().w + c + 1]) return;
          any = true;
          var b = centre(q * M().w + c + 1, hw);
          x.beginPath(); x.moveTo(a[0], a[1]); x.lineTo((a[0] + b[0] - ox) / 2, (a[1] + b[1] - oy) / 2); x.stroke();
        });
        if (!any) { x.beginPath(); x.arc(a[0], a[1], hw / 12, 0, 7); x.fillStyle = "#7a5a34"; x.fill(); }
      });
      v.imps.forEach(function (m) {
        if (!on(m[0]) || city[m[0]]) return;
        var y = p[1] + r * 0.58, a = hw * 0.12;
        x.strokeStyle = x.fillStyle = INK; x.lineWidth = Math.max(1.2, hw / 30); x.beginPath();
        if (m[1] === "farm") { [-0.05, 0, 0.05].forEach(function (d) { x.moveTo(p[0] - a, y + d * hw); x.lineTo(p[0] + a, y + d * hw); }); x.stroke(); }
        else { x.moveTo(p[0] - a, y - a * 0.7); x.lineTo(p[0] + a, y - a * 0.7); x.lineTo(p[0], y + a * 0.8); x.closePath(); x.fill(); }
      });
    }
    v.cities.forEach(function (c) {
      if (!on(c.i)) return;
      var col = SIDE[c.owner - 1];
      if (small) { hexPath(x, p[0], p[1], r); x.fillStyle = col; x.fill(); x.lineWidth = 1.5; x.strokeStyle = INK; x.stroke(); return; }
      var t = Math.max(3, hw / 11);
      hexPath(x, p[0], p[1], r - t / 2 - 1); x.fillStyle = "#fff"; x.fill(); x.lineWidth = t; x.strokeStyle = col; x.lineJoin = "round"; x.stroke();
      word(x, String(c.size), p[0], p[1] - r * 0.08, hw * 0.42, INK);
      shape(x, c.owner, p[0], p[1] + r * 0.55, hw * 0.09); x.fillStyle = col; x.fill();
    });
    var here = {}, shown = {};
    v.units.forEach(function (u) {
      here[u.i] = (here[u.i] || 0) + 1;
      var cur = shown[u.i];
      if (!cur || u.id === v.sel || (cur.id !== v.sel && u.sea && !cur.sea)) shown[u.i] = u;
    });
    if (v.selAt && !small && on(v.selAt)) { hexPath(x, p[0], p[1], r - hw / 20); x.lineWidth = Math.max(3, hw / 10); x.strokeStyle = INK; x.stroke(); }
    Object.keys(shown).forEach(function (k) {
      k = +k;
      if (!on(k)) return;
      var u = shown[k], col = SIDE[u.owner - 1], inCity = !!city[k];
      if (small) { shape(x, u.owner, p[0], p[1], hw * 0.26); x.fillStyle = col; x.fill(); x.lineWidth = 1; x.strokeStyle = "#fff"; x.stroke(); return; }
      var rad = hw * (inCity ? 0.22 : 0.33), ux = p[0] + (inCity ? hw * 0.27 : 0), uy = p[1] - (inCity ? hw * 0.28 : 0), ring = Math.max(2, hw / 20);
      shape(x, u.owner, ux, uy, rad); x.fillStyle = col; x.fill();
      if (!u.busy) {
        shape(x, u.owner, ux, uy, rad - ring); x.fillStyle = "#fff"; x.fill();
        if (u.vet) { shape(x, u.owner, ux, uy, rad - ring * 1.8); x.lineWidth = Math.max(1, ring / 2); x.strokeStyle = col; x.stroke(); }
      }
      var ink = u.busy ? "#fff" : INK;
      if (u.sea) {                                       // an anchor
        var a = rad * 0.55; x.strokeStyle = ink; x.lineWidth = Math.max(1.3, rad / 7); x.beginPath();
        x.arc(ux, uy - a * 0.85, a * 0.22, 0, 7); x.moveTo(ux, uy - a * 0.6); x.lineTo(ux, uy + a); x.moveTo(ux - a * 0.45, uy - a * 0.25); x.lineTo(ux + a * 0.45, uy - a * 0.25);
        x.moveTo(ux + a * 0.85, uy + a * 0.25); x.arc(ux, uy + a * 0.15, a * 0.85, 0.12, Math.PI - 0.12); x.stroke();
      } else word(x, u.letter, ux, uy, rad * 1.2, ink);
      if (here[k] > 1) {
        var bx = p[0] + (inCity ? -hw * 0.27 : hw * 0.33), by = p[1] - hw * 0.3;
        x.beginPath(); x.arc(bx, by, hw * 0.17, 0, 7); x.fillStyle = "#fff"; x.fill();
        x.beginPath(); x.arc(bx, by, hw * 0.15, 0, 7); x.fillStyle = INK; x.fill();
        word(x, String(here[k]), bx, by, hw * 0.23, "#fff");
      }
    });
    if (!small) v.reach.forEach(function (q) {
      if (v.seen[q[0] - 1] !== "1" || !on(q[0])) return;        // (never a hint about ground nobody has seen)
      if (q[1] === "attack" || q[1] === "capture") {
        hexPath(x, p[0], p[1], r - hw / 18); x.lineWidth = Math.max(4, hw / 11); x.strokeStyle = "#a3231f"; x.stroke(); return;
      }
      for (var e = 0; e < (q[1] === "move" ? 6 : 12); e++) {
        var a = Math.PI / 180 * (e < 6 ? 60 * e - 90 : 60 * e - 60), d = (r - hw * 0.07) * (e < 6 ? 1 : 0.87);
        x.beginPath(); x.arc(p[0] + d * Math.cos(a), p[1] + d * Math.sin(a), Math.max(2, hw / 20), 0, 7); x.fillStyle = INK; x.fill();
      }
    });
  }

  // ---------------------------------------------------------------- the screen (V = what's open)
  function startScreen(online) {
    var kept = K().get("g_kingdoms", null) || {};
    V = {online: online, keep: kept, sel: 0, tile: 0, moving: 0, sending: 0, hw: 0, x: 0, y: 0, view: null, handover: false, busy: false};
    if (!online) K().S.view = "game";
  }
  function side() { return V.online ? V.online.side : 0; }
  function me() { return V.view ? V.view.me : side(); }
  function mine() {
    if (!V.online) return !V.handover;
    var o = V.online;
    return !V.view || (!V.view.over && V.view.current === o.side && o.host.canMove(o.g));
  }
  function save() {
    if (V.online) return;
    V.keep.s = lc("k_save"); V.keep.x = Math.round(V.x / V.hw * 100) / 100; V.keep.y = Math.round(V.y / V.hw * 100) / 100;
    K().put("g_kingdoms", V.keep);
  }
  function shell() {
    K().screen('<div class="wr-screen">' + T.bar("Kingdoms", true) + '<div class="kg" id="kg" data-key="' + esc(V.online ? V.online.g.id : "here") + '">' +
      '<div class="kg-map" id="kg-map"><canvas id="kg-cv" role="img" aria-label="The map"></canvas></div><div class="kg-panel" id="kg-panel"></div></div></div>');
    $("gm-back").onclick = function () { if (V.online) V.online.frame.back(); else T.home(); };
    $("gm-more").onclick = more;
    bindMap();
    var box = $("kg-map").getBoundingClientRect();
    V.hw = Math.max(44, Math.min(64, Math.min(box.width, box.height) / 8));
  }
  function clamp() {
    var b = $("kg-map"), s = mapSize(V.hw);
    if (!b) return;
    // smaller than its space: centred
    V.x = s[0] <= b.clientWidth ? (s[0] - b.clientWidth) / 2 : Math.max(0, Math.min(s[0] - b.clientWidth, V.x));
    V.y = s[1] <= b.clientHeight ? (s[1] - b.clientHeight) / 2 : Math.max(0, Math.min(s[1] - b.clientHeight, V.y));
  }
  function centreOn(i) { var b = $("kg-map"), p = centre(i, V.hw); if (b) { V.x = p[0] - b.clientWidth / 2; V.y = p[1] - b.clientHeight / 2; clamp(); } }
  function bring(i) {
    var b = $("kg-map"), p = centre(i, V.hw), m = V.hw * 1.2;
    if (!b) return;
    if (p[0] - m < V.x || p[0] + m > V.x + b.clientWidth) V.x = p[0] - b.clientWidth / 2;
    if (p[1] - m < V.y || p[1] + m > V.y + b.clientHeight) V.y = p[1] - b.clientHeight / 2;
    clamp();
  }
  function paint() {
    var b = $("kg-map"), cv = $("kg-cv");
    if (!V || !b || !V.view || V.handover) return;
    clamp();
    paintMap(fitCanvas(cv, b.clientWidth, b.clientHeight), V.view, V.hw, V.x, V.y, b.clientWidth, b.clientHeight, false);
  }
  function where(id) { var u = V.view.units.filter(function (q) { return q.id === id && q.owner === V.view.me; })[0]; return u ? u.i : 0; }
  function look() {                                      // ask the rules for everything on show
    V.view = lc("k_view", side(), mine() || !V.view ? V.sel : 0);
    V.view.sel = V.sel; V.view.selAt = V.sel ? where(V.sel) : 0;
    if (V.sel && !V.view.selAt) { V.sel = 0; }
  }
  function choose(id) { V.sel = id || 0; V.tile = 0; V.moving = 0; look(); if (V.view.selAt) bring(V.view.selAt); }
  function draw() {
    if (!$("kg")) return;
    look(); panel(); paint();
  }

  // ---------------------------------------------------------------- the panel
  function panel() {
    var el = $("kg-panel"), v = V.view, fns = [], top = "", mid = "", foot = "", list, was = el.querySelector(".kg-scroll"), at = was ? was.scrollTop : 0;
    function btn(text, fn, cls, off) { fns.push(fn); return '<button class="wr-btn ' + (cls || "") + '" data-f="' + (fns.length - 1) + '"' + (off ? " disabled" : "") + ">" + esc(text) + "</button>"; }
    function p(t, cls) { return '<div class="' + (cls || "kg-t") + '">' + br(t) + "</div>"; }
    el.classList.toggle("wide", V.handover);
    $("kg-map").hidden = V.handover;
    if (V.handover) {
      var w = v.sides[v.me - 1];
      el.innerHTML = '<div class="kg-hand">' + p(v.label, "muted") + "<h2>" + esc(w.poss) + " go " + MARK[v.me - 1] + "</h2>" +
        p("Pass the device to " + w.name + ". Everyone else: no peeking at the map!") + btn("I'm " + w.name + ": start my go", beginGo, "go") + "</div>";
      return bind();
    }
    top = '<div class="kg-head">' + esc(v.label) + (!V.online && v.people > 1 ? " · " + esc(v.sides[v.me - 1].poss) + " go " + MARK[v.me - 1] : "") + "</div>";
    var o = V.online, can = mine();
    if (o && !can) {
      if (o.g.status !== "active") mid = p(o.host.endText(o.g), "kg-b");
      else if (v.over) mid = p("The game is over.", "kg-b");
      else if (v.current === o.side) mid = p("Sending your turn…", "kg-b");
      else mid = p("Waiting for " + o.host.opponent(o.g) + "'s go…", "kg-b") + p("You can look round the map and read the scores; your go comes when they've ended theirs.", "muted");
      if (o.frame.info) mid += p(o.frame.info, "muted");
      if (V.tile) mid += tilePart(false);
      mid += v.sides.map(function (s, k) { return p(MARK[k] + " " + s.name + ": " + s.score, k + 1 === o.side ? "kg-b" : ""); }).join("");
      if (v.over) mid += btn("Final results", function () { showEnd(); }, "wide");
      foot = o.frame.buttons.map(function (b) { return btn(b.text, b.fn, b.go ? "go" : "", b.disabled); }).join("");
    } else {
      if (v.over) {
        mid = p(v.over, "kg-b") + btn("Final results", function () { showEnd(); }, "wide");
      } else {
        if (v.my_cities) {
          if (v.research) top += p("Researching " + v.research.name + ": " + v.research.science + " of " + v.research.need + (v.research.turns ? " · " + v.research.turns : ""));
          if (v.can_research) top += btn(v.research ? "Research…" : "Choose research ▸", function () { research().then(done); }, "wide" + (v.research ? "" : " go"));
        } else if (!v.any_city || v.turn === 1) top += p("Found your first city: choose the Settlers and tap Found city.", "muted");
        var u = V.sel ? lc("k_unit", V.sel, v.me) : null;
        if (u) {
          mid = p(u.name, "kg-b") + p(u.text) + p(u.tile, "muted");
          if (V.moving === u.id) mid += p("Tap the hex to move to." + (u.targets ? " Red-framed hexes are enemies you can attack." : ""), "kg-tip");
          else if (V.sending === u.id) mid += p("Tap the hex to send it to: anywhere you've explored.", "kg-tip");
          else if (u.targets) mid += p("Enemy next to it: tap Move…, then a red-framed hex (you'll see your chance first).", "kg-tip");
          list = u.buttons.map(function (b) {
            var text = b.act === "moving" && V.moving === u.id ? "Cancel move" : b.act === "sending" && V.sending === u.id ? "Cancel" : b.text;
            return btn(text, function () { unitButton(b); }, b.go ? "go" : "", b.off);
          });
          mid += '<div class="kg-grid">' + list.join("") + "</div>";
          if (u.city) mid += btn("City: " + u.city.name + "…", function () { city(u.city.id).then(done); }, "wide");
          if (u.here > 1 || u.city) mid += p((u.here > 1 ? u.here + " units here: tap the hex again for the next one" + (u.city ? ", then the city." : ".") : "Tap the hex again for the city."), "muted");
        } else if (V.tile) mid = tilePart(true);
        else mid = p("Nothing left to move: end the turn, or tap a unit or a city.", "muted");
      }
      foot = v.over ? "" : btn("Next unit", function () { choose(lc("k_view", side(), V.sel).next); draw(); }, "", !v.next) +
        btn("End turn ▸", endTurn, v.next ? "" : "go");
    }
    el.innerHTML = '<div class="kg-top">' + top + '</div><div class="kg-scroll">' + mid + '</div><div class="kg-foot">' + foot + "</div>";
    el.querySelector(".kg-scroll").scrollTop = at;
    bind();
    function bind() { Array.prototype.forEach.call(el.querySelectorAll("[data-f]"), function (b) { b.onclick = function () { if (!V.busy) fns[+b.getAttribute("data-f")](); }; }); }
    function tilePart(act) {
      var t = lc("k_tile", V.tile, v.me);
      if (!t.seen) return "";
      if (t.rival) return p(t.rival) + p(t.text, "muted");
      if (!t.city) return p(t.text);
      return p(t.city.text) + (act ? btn("City…", function () { city(t.city.id).then(done); }, "wide") +
        '<div class="kg-grid">' + t.mine.map(function (x) { return btn(x.name, function () { choose(x.id); draw(); }); }).join("") + "</div>" : "");
    }
  }
  function done() { save(); draw(); }

  // ---------------------------------------------------------------- doing things
  function after() {                                     // a unit has acted: move on when it has nothing left to do
    var next = lc("k_after", me(), V.sel), was = V.moving;
    V.sending = 0;
    if (next !== V.sel) choose(next); else V.moving = was;
    done();
  }
  async function unitButton(b) {
    var id = V.sel, r;
    if (b.act === "moving") { V.moving = V.moving === id ? 0 : id; V.sending = 0; return draw(); }
    if (b.act === "sending") { V.sending = V.sending === id ? 0 : id; V.moving = 0; return draw(); }
    r = b.arg ? lc("k_do", b.act, me(), id, b.arg) : lc("k_do", b.act, me(), id);
    if (r.why) return say(r.why);
    if (b.act === "found") {
      V.sel = 0; done();
      await city(r.city);
      if (r.research) await research();
    }
    after();
  }
  async function onTile(i) {
    var v = V.view;
    if (!i || V.busy) return;
    if (!mine() || v.over) { V.sel = 0; V.tile = v.seen[i - 1] === "1" ? i : 0; return draw(); }
    var r;
    if (V.sending) {
      r = lc("k_do", "goto", v.me, V.sending, i);
      V.sending = 0;
      if (r.why) say(r.why);
      return after();
    }
    if (V.moving && V.moving === V.sel) {
      var hit = v.reach.filter(function (q) { return q[0] === i; })[0];
      if (hit && hit[1] === "attack") return attack(V.sel, i);
      if (hit) {
        r = lc("k_do", "move", v.me, V.sel, i);
        if (r.why) say(r.why);
        else if (r.taken) { await say("You have taken " + r.taken + "!"); if (ended()) return; }
        return after();
      }
      V.moving = 0;
    }
    var t = lc("k_tile", i, v.me);
    if (!t.seen) return draw();
    // your units here one after another, then your city
    var at = t.mine.map(function (x) { return x.id; }).indexOf(V.sel), pick = null;
    if (t.mine.length) pick = at < 0 ? t.mine[0] : at === t.mine.length - 1 && t.city ? null : t.mine[(at + 1) % t.mine.length];
    if (pick) { V.sel = pick.id; V.tile = 0; V.moving = 0; return draw(); }
    V.sel = 0; V.tile = i; draw();
    if (t.city) { await city(t.city.id); done(); }
  }
  async function attack(id, i) {
    var text = lc("k_odds", id, i, me());
    if (!text) return;
    if (await pop('<div class="kg-say">' + br(text) + "</div>", [{text: "Attack", go: true}, {text: "Cancel"}], "two") !== 0) return;
    var msg = lc("k_attack", id, i, me());
    if (msg) { save(); draw(); await say(msg); }
    if (!ended()) after();
  }
  function info(i) {
    if (V.view.seen[i - 1] !== "1") return say("Nobody has explored here yet.");
    var t = lc("k_tile", i, V.view.me);
    say((t.city ? t.city.text + "\n\n" : "") + (t.rival ? t.rival + "\n\n" : "") + t.text);
  }

  // The city screen: what it's doing, and a button for each thing it could build.
  async function city(id) {
    for (;;) {
      var c = lc("k_city", id);
      if (!c) return;
      var items = c.options.map(function (o) {
        return {html: "<b>" + (o.on ? "✓ " : "") + esc(o.name) + "</b><small>" + esc(o.turns + (o.says ? " · " + o.says : "")) + "</small>"};
      }), n = items.length;
      items.push({text: "Add to queue…"});
      if (c.queue.length) items.push({text: "Clear queue"});
      items.push({text: "Close"});
      var k = await pop('<div class="kg-say">' + br(c.text) + "</div><p>Choose what to build:</p>", items, "two");
      if (k == null || k === items.length - 1) return;
      if (k < n) { lc("k_do", "build", me(), id, c.options[k].item); return; }
      if (k > n) { lc("k_do", "clear_queue", me(), id); continue; }
      for (;;) {
        c = lc("k_city", id);
        k = await pop("<h2>" + esc(c.name) + "</h2><p>Build after the current one. Queue: " + esc(c.queue.join(", ") || "empty") + "</p>",
          c.options.map(function (o) { return {text: o.name}; }).concat([{text: "Done", go: true}]), "two");
        if (k == null || k === c.options.length) break;
        var r = lc("k_do", "queue", me(), id, c.options[k].item);
        if (r.why) await say(r.why);
      }
    }
  }
  async function research() {
    var r = lc("k_research", me());
    if (!r.options.length) return;
    var k = await pop("<h2>What should your scholars study next?</h2><p>" + r.per + " science a turn; the next discovery needs " + r.cost + " (" + r.saved + " saved).</p>",
      r.options.map(function (o) { return {html: "<b>" + (o.on ? "✓ " : "") + esc(o.name) + "</b><small>" + esc(o.gives + (o.turns ? " · " + o.turns : "")) + "</small>"}; }).concat([{text: "Later"}]), "two");
    if (k != null && k < r.options.length) lc("k_do", "research", me(), 0, r.options[k].id);
  }

  // ---------------------------------------------------------------- goes
  // The start of someone's go, one thing after another: the news, the end, research, cities with nothing to build.
  async function startOfGo() {
    var now = V, go = lc("k_start", me());
    function here() { return V === now && $("kg"); }
    choose(lc("k_view", side(), 0).next); done();
    if (go.events.length) await say(V.view.label + "\n\n• " + go.events.join("\n• "));
    if (here() && go.show_end) await showEnd();
    if (here() && go.research) { await research(); if (here()) draw(); }
    for (var k = 0; here() && k < go.cities.length; k++) { await city(go.cities[k]); if (here()) draw(); }
    if (here()) done();
  }
  function endTurn() {
    if (!mine() || V.view.over) return;
    if (V.online) { lc("k_pass_online"); return send(); }
    V.busy = true;
    var b = document.querySelectorAll(".kg-foot .wr-btn"); if (b[1]) b[1].textContent = "…";
    setTimeout(function () {                              // (the button shows it's been pressed before the computers play)
      V.busy = false;
      lc("k_pass").forEach(function (f) { if (window.console) console.warn(f); });
      V.sel = V.tile = V.moving = V.sending = 0; look();
      if (V.view.left > 1 && !V.view.over) { V.handover = true; save(); return panel(); }
      startOfGo();
    }, 30);
  }
  function beginGo() {
    V.handover = false; look(); draw();
    var u = V.view.next && where(V.view.next), c = V.view.cities.filter(function (q) { return q.owner === V.view.me; })[0];
    if (u || c) centreOn(u || c.i);
    if (V.welcome) { var w = V.welcome; V.welcome = null; say(w).then(startOfGo); } else startOfGo();
  }
  // Online: the world as it now is goes to the website, with the result if that ended the game.
  function send() {
    var o = V.online;
    lc("k_tell_end", o.side);
    delete MEM[o.key];
    V.sel = V.tile = V.moving = V.sending = 0;
    var result = lc("k_result");
    if (result) told(o.g.id);
    o.host.sendMove(o.g, {s: lc("k_save")}, result);       // (the lobby draws the game again: drawOnline)
    if (result) showEnd();
  }
  // Did what was just done end the game (a capture)? Says so once.
  function ended() {
    look();
    if (!V.view.over) return false;
    if (V.online) { send(); return true; }
    if (lc("k_tell_end", V.view.me)) { done(); showEnd(); }
    return false;
  }

  // ---------------------------------------------------------------- the end: results and charts (bkingover)
  function chart(kind, e, keys) {
    var W = 560, H = 250, L = 40, B = 30, dark = matchMedia("(prefers-color-scheme: dark)").matches, col = dark ? DARK_SIDE : SIDE, h = "", max = 1, turns = 0;
    function mark(k, x, y, r, t) {
      var at = 'fill="' + col[k] + '" stroke="var(--surface)" stroke-width="1.5"', s = "<title>" + esc(t) + "</title>";
      return k === 0 ? '<circle cx="' + x + '" cy="' + y + '" r="' + r + '" ' + at + ">" + s + "</circle>" :
        '<rect x="' + (x - r) + '" y="' + (y - r) + '" width="' + 2 * r + '" height="' + 2 * r + '" ' + at + (k === 2 ? ' transform="rotate(45 ' + x + " " + y + ')"' : "") + ">" + s + "</rect>";
    }
    function y(v) { return H - B - (H - B - 22) * v / max; }
    if (kind === "line") {
      e.hist.forEach(function (s) { s[keys].forEach(function (v) { max = Math.max(max, v || 0); }); turns = Math.max(turns, s[keys].length); });
      if (turns < 2) return '<p class="muted">Too few turns to draw yet.</p>';
      var x = function (t) { return L + (W - L - 14) * t / (turns - 1); }, every = Math.max(1, Math.floor(turns / 10));
      [0, Math.round(max / 2), max].forEach(function (v) { h += '<line class="grid" x1="' + L + '" x2="' + W + '" y1="' + y(v) + '" y2="' + y(v) + '"/><text x="' + (L - 6) + '" y="' + (y(v) + 5) + '" text-anchor="end">' + v + "</text>"; });
      h += '<text x="' + L + '" y="' + (H - 6) + '">Turn 1</text><text x="' + W + '" y="' + (H - 6) + '" text-anchor="end">Turn ' + turns + "</text>";
      e.hist.forEach(function (s, k) {
        var d = "", gap = true;
        s[keys].forEach(function (v, t) { if (v === false) { gap = true; return; } d += (gap ? "M" : "L") + x(t).toFixed(1) + " " + y(v).toFixed(1); gap = false; });
        h += '<path d="' + d + '" fill="none" stroke="' + col[k] + '" stroke-width="2.5"' + (k ? ' stroke-dasharray="' + (k === 1 ? "9 5" : "2 5") + '"' : "") + ' stroke-linecap="round"/>';
        s[keys].forEach(function (v, t) { if (v !== false && (t % every === 0 || t === s[keys].length - 1)) h += mark(k, x(t), y(v), 4.5, e.rows[k].name + ", turn " + (t + 1) + ": " + v); });
      });
    } else {
      e.stats.forEach(function (s) { keys.forEach(function (q) { max = Math.max(max, s[q[0]]); }); });
      var gw = (W - 10) / keys.length, bw = Math.min(44, (gw - 30) / e.stats.length);
      h += '<line class="axis" x1="0" x2="' + W + '" y1="' + y(0) + '" y2="' + y(0) + '"/>';
      keys.forEach(function (q, gi) {
        var gx = 5 + gi * gw + (gw - bw * e.stats.length) / 2;
        e.stats.forEach(function (s, k) {
          var v = s[q[0]], bx = gx + k * bw;
          if (v) h += '<rect x="' + (bx + 1) + '" y="' + y(v) + '" width="' + (bw - 2) + '" height="' + (y(0) - y(v)) + '" rx="3" fill="' + col[k] + '"><title>' + esc(e.rows[k].name + ": " + v) + "</title></rect>";
          h += '<text x="' + (bx + bw / 2) + '" y="' + (y(v) - 5) + '" text-anchor="middle">' + v + "</text>";
        });
        h += '<text x="' + (5 + (gi + 0.5) * gw) + '" y="' + (H - 8) + '" text-anchor="middle">' + q[1] + "</text>";
      });
    }
    return '<svg class="kg-chart" viewBox="0 0 ' + W + " " + H + '" role="img">' + h + "</svg>";
  }
  async function showEnd() {
    var e = lc("k_end", me()), page = 0, dark = matchMedia("(prefers-color-scheme: dark)").matches, col = dark ? DARK_SIDE : SIDE;
    var pages = [["Score, turn by turn", "line", "score"], ["Cities, turn by turn", "line", "cities"], ["Units, turn by turn", "line", "units"],
      ["What each kingdom made", "bar", [["built", "Units made"], ["founded", "Cities founded"], ["captured", "Cities captured"]]],
      ["Battles", "bar", [["won", "Battles won"], ["lost", "Battles lost"], ["cityLost", "Cities lost"]]]];
    var rows = e.rows.slice().sort(function (a, b) { return b.score - a.score; }).map(function (r) {
      return '<tr><td><span style="color:' + col[r.side - 1] + '">' + MARK[r.side - 1] + "</span> " + esc(r.name) + (r.out ? " (beaten)" : "") + "</td><td>" + r.score + "</td><td>" + r.cities + "</td><td>" + r.techs + "</td></tr>";
    }).join("");
    for (;;) {
      var q = pages[page], items = [{text: "◀ Chart"}, {text: "Chart ▶"}];
      if (!V.online && e.can_keep) items.push({text: "Keep playing", go: true});
      items.push({text: "Close"});
      var k = await pop('<div class="kg-end"><h2>' + esc(e.text) + '</h2><table><tr><th></th><th>Score</th><th>Cities</th><th>Techs</th></tr>' + rows + "</table><h3>" + q[0] + " (" + (page + 1) + " of " + pages.length + ")</h3>" +
        chart(q[1], e, q[2]) + '<div class="kg-key">' + e.rows.map(function (r) { return '<span><b style="color:' + col[r.side - 1] + '">' + MARK[r.side - 1] + "</b> " + esc(r.name) + "</span>"; }).join("") + "</div></div>", items, "two");
      if (k === 0 || k === 1) { page = (page + (k ? 1 : pages.length - 1)) % pages.length; continue; }
      if (k === 2 && items.length === 4) {
        lc("k_do", "keep", me(), 0);
        choose(lc("k_view", side(), 0).next); done();
        await say("Carry on: there's no turn limit now. When you've had enough, choose ⋯ → Finish the game.");
      }
      return;
    }
  }

  // ---------------------------------------------------------------- ⋯
  function wholeMap() {
    var d = K().dialog('<h2>Whole map: tap a place to go there</h2><canvas class="kg-whole"></canvas><button class="wr-btn wide" data-close>Close</button>');
    d.classList.add("kg-big");
    var cv = d.querySelector("canvas"), w = cv.clientWidth, hw = Math.min(w / (M().w + 0.5), (window.innerHeight * 0.6) / (mapSize(1)[1])), s = mapSize(hw), b = $("kg-map");
    cv.style.width = s[0] + "px"; cv.style.height = s[1] + "px";
    var x = fitCanvas(cv, s[0], s[1]), k = hw / V.hw;
    paintMap(x, V.view, hw, 0, 0, s[0], s[1], true);
    x.strokeStyle = INK; x.lineWidth = 2.5;
    x.strokeRect(Math.max(1, V.x * k), Math.max(1, V.y * k), Math.min(s[0] - 2, b.clientWidth * k), Math.min(s[1] - 2, b.clientHeight * k));
    cv.onclick = function (ev) { var i = tileAt(ev.offsetX, ev.offsetY, hw); d.remove(); if (i) { centreOn(i); paint(); } };
    d.querySelector("[data-close]").onclick = function () { d.remove(); };
  }
  function scores() {
    var v = V.view;
    say(v.label + " · " + v.diff + "\n\n" + v.sides.map(function (s, k) {
      var n = s.name + " " + MARK[k] + (s.human ? (k + 1 === v.me && v.people === 1 ? " (you)" : "") : " (computer)");
      if (s.out) return n + ": beaten";
      if (!s.met) return n + ": not met yet";
      return n + ": " + s.cities + (s.cities === 1 ? " city, " : " cities, ") + s.techs + (s.techs === 1 ? " tech, score " : " techs, score ") + s.score;
    }).join("\n"));
  }
  async function cities() {
    var list = lc("k_cities", me());
    if (!list.length) return say("You have no cities yet.");
    var k = await pop("<h2>Your cities</h2>", list.map(function (c) { return {text: c.name + " · size " + c.size + " · " + c.what}; }).concat([{text: "Close"}]));
    if (k == null || k === list.length) return;
    V.sel = 0; V.tile = list[k].i; centreOn(list[k].i); draw();
    await city(list[k].id); done();
  }
  function rulesText() {
    T.tell("Build the greatest kingdom. Up to three share the world: Northvale (yours, ● discs), Eastmere (■ squares) and Westford (◆ diamonds); each is a person or the computer, chosen in ⋯ → New game. When people share the device, each takes their go in turn, and the map is hidden while it's passed on.\n\n" +
      "• Tap one of your units to choose it. The hexes it can reach get dots on their corners; tap Move…, then the hex. A unit with all its moves can always go one hex.\n" +
      "• Enemies next to the chosen unit get a red frame: after Move…, tap one to see your chance before you attack. The loser is removed; the winner may become a veteran (+50%). Forest, hills, mountains, fortifying, cities and city walls help defenders.\n" +
      "• An enemy city with nobody left in it is taken by moving in.\n" +
      "• Settlers found cities (at least 3 hexes apart) and build roads, farms (grassland, plains) and mines (hills). Auto work lets them choose for themselves.\n" +
      "• Tap a city to choose what it builds and queue up more. If units are in it, each tap goes on to the next, then the city. A Temple lets it grow past size 6.\n" +
      "• New techs bring new units and buildings.\n" +
      "• Boats (after Sailing) carry 2 land units: move a unit onto a boat next to it (or Board in a city), sail, then move it to land next to the boat. Sentry stops a boat asking for orders.\n" +
      "• Explore sends a unit to the nearest unknown, turn after turn. Go to… sends one anywhere you've explored. ⋯ → Wake units stops them when a rival comes near.\n" +
      "• A filled shape is a unit that's busy or fortified; a second outline means a veteran. Darker ground is out of sight just now.\n" +
      "• Drag the map to move it, pinch to zoom, and press and hold a hex to read about it.\n" +
      "• You win by taking every rival city, or with the highest score after the last turn (5 a city, its size, 2 a tech).\n\n" +
      "Online: two kingdoms, one go each, against a Kobo or a Web Reader. End turn sends your go; you can look round the map while you wait.");
  }
  function more() {
    var v = V.view, items = [], o = V.online;
    if (V.handover) return T.menu([{text: "New game…", fn: newGame}]);
    if (v.over) items.push({text: "Final results", fn: function () { showEnd(); }});
    else if (v.free) items.push({text: "Finish the game…", fn: async function () {
      if (await pop("<p>Finish the game now? The scores as they stand decide who has won.</p>", [{text: "Finish", go: true}, {text: "Cancel"}], "two") !== 0) return;
      lc("k_do", "finish", me(), 0); lc("k_tell_end", me()); done(); showEnd();
    }});
    items.push({text: "Whole map", fn: wholeMap}, {text: "Scores", fn: scores});
    if (mine()) items.push({text: "Cities…", fn: cities});
    if (mine()) items.push({text: "Wake units near rivals: " + (v.wake ? "On" : "Off"), fn: function () {
      var r = lc("k_do", "wake", me(), 0); done();
      say(r.on ? "Sentries and explorers will wake when a rival comes near." : "Sentries and explorers will carry on whatever is near.");
    }});
    items.push({text: "How to play", fn: rulesText});
    if (o) return o.frame.more(items.concat(mine() ? [o.frame.buttons[0]] : []));
    items.push({text: "New game…", fn: newGame});
    T.menu(items);
  }

  // New game: who plays each side, names when people share, difficulty and length (kept for next time).
  function options() {
    var o = V && V.keep.new_game || (K().get("g_kingdoms", null) || {}).new_game || {}, sides = ["person", "computer", "computer"];
    [1, 2].forEach(function (k) { if (o.sides && ["person", "computer", "none"].indexOf(o.sides[k]) >= 0) sides[k] = o.sides[k]; });
    return {sides: sides, names: [0, 1, 2].map(function (k) { return o.names && typeof o.names[k] === "string" ? o.names[k] : ""; }),
      difficulty: M().diffs.some(function (d) { return d.id === o.difficulty; }) ? o.difficulty : "normal", turns: [40, 70, 100].indexOf(o.turns) >= 0 ? o.turns : M().max_turns};
  }
  function newGame() {
    var o = options(), v = V.view, S = M().sides;
    function sel(id, list, on) { return '<select class="wr-input text" id="' + id + '">' + list.map(function (x) { return '<option value="' + x[0] + '"' + (String(x[0]) === String(on) ? " selected" : "") + ">" + esc(x[1]) + "</option>"; }).join("") + "</select>"; }
    var h = "<h2>New game" + (!v.over && v.turn > 1 ? " (this one will be lost)" : "") + "</h2>";
    S.forEach(function (s, k) {
      h += '<label class="kg-f"><span>' + MARK[k] + " " + esc(s.name) + "</span>" + (k ? sel("kg-s" + k, [["computer", "the computer"], ["person", "a person"], ["none", "nobody"]], o.sides[k]) : "<span>a person</span>") + "</label>" +
        '<input class="wr-input text kg-n" id="kg-n' + k + '" maxlength="20" autocomplete="off" placeholder="Name (optional)" aria-label="' + esc(s.name) + ': name" value="' + esc(o.names[k]) + '">';
    });
    h += '<label class="kg-f"><span>Difficulty</span>' + sel("kg-diff", M().diffs.map(function (d) { return [d.id, d.name]; }), o.difficulty) + "</label>" +
      '<label class="kg-f"><span>Length</span>' + sel("kg-turns", [[40, "Short (40 turns)"], [70, "Normal (70 turns)"], [100, "Long (100 turns)"]], o.turns) + "</label>" +
      '<div class="actions"><button class="wr-btn" data-close>Cancel</button><button class="wr-btn go" id="kg-start">Start</button></div>';
    var d = K().dialog(h);
    function sides() { return ["person", d.querySelector("#kg-s1").value, d.querySelector("#kg-s2").value]; }
    function fix() {
      var s = sides(), people = s.filter(function (x) { return x === "person"; }).length;
      s.forEach(function (x, k) { d.querySelector("#kg-n" + k).hidden = !(x === "person" && people > 1); });
    }
    d.addEventListener("change", fix); fix();
    d.querySelector("[data-close]").onclick = function () { d.remove(); };
    d.querySelector("#kg-start").onclick = function () {
      o = {sides: sides(), names: [0, 1, 2].map(function (k) { return d.querySelector("#kg-n" + k).value.trim(); }), difficulty: d.querySelector("#kg-diff").value, turns: +d.querySelector("#kg-turns").value};
      d.remove();
      V.keep.new_game = o;
      begin(o);
    };
  }
  function begin(o) {
    lc("k_new", o, seed());
    V.sel = V.tile = V.moving = V.sending = 0; V.handover = false;
    look();
    var v = V.view, others = v.sides.slice(1).map(function (s, k) { return s.name + " (" + M().sides[k + 1].shapes + ")"; });
    var text = "Welcome to Kingdoms." + (v.people === 1 ? " You are " + v.sides[0].name + " (discs)." : "\n\n" + v.people + " people are sharing this device. Each takes their go in turn; between goes the map is hidden while it's passed on.") +
      "\n\nYour settlers are ready: tap Found city to start your first city, then explore with your warriors." + (others.length ? " Also in this world: " + others.join(" and ") + "." : "") +
      "\n\n⋯ → How to play explains the rest.";
    if (v.people > 1) { V.handover = true; V.welcome = text; save(); return panel(); }
    draw(); choose(v.next); centreOn(V.view.selAt); done();
    say(text);
  }

  // ---------------------------------------------------------------- touching the map: tap, hold, drag, pinch, wheel
  function bindMap() {
    var el = $("kg-map"), pts = {}, start = null, held = null, moved = false, pinch = null;
    function at(ev) { var b = el.getBoundingClientRect(); return [ev.clientX - b.left, ev.clientY - b.top]; }
    function zoom(hw, p) {
      hw = Math.max(26, Math.min(96, hw));
      V.x = (V.x + p[0]) * hw / V.hw - p[0]; V.y = (V.y + p[1]) * hw / V.hw - p[1]; V.hw = hw; paint();
    }
    el.addEventListener("pointerdown", function (ev) {
      if (ev.button) return;
      pts[ev.pointerId] = at(ev);
      try { el.setPointerCapture(ev.pointerId); } catch (e) {}
      var ids = Object.keys(pts);
      clearTimeout(held);
      if (ids.length === 2) { pinch = {d: gap(), hw: V.hw}; moved = true; return; }
      if (ids.length > 2) return;
      start = {p: at(ev), x: V.x, y: V.y}; moved = false;
      held = setTimeout(function () { if (!moved && start) { var i = tileAt(start.p[0] + V.x, start.p[1] + V.y, V.hw); moved = true; pts = {}; start = null; if (i) info(i); } }, 550);
    });
    function gap() { var k = Object.keys(pts); return Math.hypot(pts[k[0]][0] - pts[k[1]][0], pts[k[0]][1] - pts[k[1]][1]) || 1; }
    el.addEventListener("pointermove", function (ev) {
      if (!pts[ev.pointerId]) return;
      pts[ev.pointerId] = at(ev);
      var k = Object.keys(pts);
      if (pinch && k.length === 2) return zoom(pinch.hw * gap() / pinch.d, [(pts[k[0]][0] + pts[k[1]][0]) / 2, (pts[k[0]][1] + pts[k[1]][1]) / 2]);
      if (!start || pinch) return;
      var dx = pts[ev.pointerId][0] - start.p[0], dy = pts[ev.pointerId][1] - start.p[1];
      if (!moved && Math.hypot(dx, dy) < 9) return;
      moved = true; clearTimeout(held);
      V.x = start.x - dx; V.y = start.y - dy; paint();
    });
    function up(ev) {
      if (!pts[ev.pointerId]) return;
      clearTimeout(held);
      delete pts[ev.pointerId];
      if (pinch) { if (!Object.keys(pts).length) pinch = null; start = null; return; }
      var s = start; start = null;
      if (ev.type === "pointerup" && s && !moved) onTile(tileAt(s.p[0] + V.x, s.p[1] + V.y, V.hw));
    }
    el.addEventListener("pointerup", up); el.addEventListener("pointercancel", up);
    el.addEventListener("contextmenu", function (ev) { ev.preventDefault(); });
    el.addEventListener("wheel", function (ev) { ev.preventDefault(); zoom(V.hw * (ev.deltaY < 0 ? 1.1 : 0.9), at(ev)); }, {passive: false});
  }
  function leaving() {                                    // the screen is going (or an online game is being left)
    window.removeEventListener("resize", paint);
    if (V && V.online && V.view && V.online.begun && mine()) MEM[V.online.key] = {s: lc("k_save")};
    else if (V && !V.online && V.view) save();
    V = null;
  }

  // ---------------------------------------------------------------- on this device
  function open(game) {
    T.withRules(game, function () {
      startScreen(null);
      var had = V.keep.s && lc("k_load", V.keep.s);
      T.onLeave(leaving);
      window.addEventListener("resize", paint);
      shell();
      if (!had) return begin(options());
      look();
      if (V.view.left > 1 && !V.view.over) { V.handover = true; return panel(); }
      choose(V.view.next);
      if (typeof V.keep.x === "number") { V.x = V.keep.x * V.hw; V.y = V.keep.y * V.hw; clamp(); }
      if (V.view.selAt) bring(V.view.selAt);
      draw();
    });
  }

  // ---------------------------------------------------------------- online (bkingonline's protocol)
  function online() { return {s: lc("k_online_world", options().turns, seed())}; }
  // Called by the lobby on every answer from the website, so it only starts afresh for another game or another move.
  function drawOnline(_m, g, host, frame) {
    var key = g.id + ":" + g.version, el = $("kg"), same = V && V.online && V.online.key === key && el && el.getAttribute("data-key") === g.id;
    if (same) { V.online.g = g; V.online.host = host; V.online.frame = frame; draw(); return; }
    var mySide = g.players && g.players[1] === host.me() ? 2 : 1, had, keep = V && V.online && V.online.g.id === g.id && el ? V : null;
    if (V && !keep) T.onLeave(null);          // (keeps a go begun here and not sent: MEM)
    had = MEM[key];
    if (!lc("k_load", had ? had.s : g.state && g.state.s)) {
      V = null;
      K().screen('<div class="wr-screen">' + T.bar("Kingdoms") + '<div class="wr-body"><p>This game\'s saved world couldn\'t be read.</p><button class="wr-btn" id="kg-lobby">◀ Lobby</button></div></div>');
      $("gm-back").onclick = frame.back; $("kg-lobby").onclick = frame.buttons[0].fn;
      return;
    }
    if (g.players) lc("k_names", g.players[0], g.players[1]);
    startScreen({g: g, host: host, frame: frame, side: mySide, key: key, begun: !!had});
    if (keep) { V.hw = keep.hw; V.x = keep.x; V.y = keep.y; }
    else { shell(); T.onLeave(leaving); window.addEventListener("resize", paint); }
    V.sel = 0; look();
    var first = V.view.next && where(V.view.next) || (V.view.cities.filter(function (c) { return c.owner === mySide; })[0] || {}).i;
    if (!keep && first) centreOn(first);
    if (!mine()) {
      draw();
      if (V.view.over && g.status !== "active" && !(K().get("kg_told", []) || []).some(function (x) { return x === g.id; })) { told(g.id); showEnd(); }
      return;
    }
    if (had) { choose(V.view.next); return draw(); }
    V.online.begun = true;
    draw();
    var welcome = V.view.turn === 1 && !V.view.my_cities ? say("Online game: you are " + V.view.sides[mySide - 1].name + " " + MARK[mySide - 1] + ", against " + host.opponent(g) + " " + MARK[2 - mySide] +
      ".\n\nYour settlers are ready: tap Found city, then explore. When you've finished your go, tap End turn: " + host.opponent(g) + " then takes theirs.") : Promise.resolve();
    var now = V;
    welcome.then(function () { if (V === now) startOfGo(); });
  }
  function told(id) { var t = K().get("kg_told", []) || []; t.push(id); K().put("kg_told", t.slice(-40)); }

  WRGames.add("kingdoms", {
    blurb: "Found cities, explore, research and build the greatest kingdom: against the computer, friends sharing this device, or another band member.",
    modes: ["computer", "online"], mode_names: {computer: "On this device (the computer or friends)"},
    open: open, online: online, drawOnline: drawOnline,
  });
})();
