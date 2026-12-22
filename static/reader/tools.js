/* Speech Timer and 80s Games in the Web Reader (22 Dec 2026, John), loaded after games.js.

   As the other games: the RULES (messages, how Snake, Sky Raiders and Blocks play) are the Kobo plugins'
   own Lua files (btmcore, b80snakecore, b80invcore, b80blockscore), asked through wrglue.lua
   (WR.st_text, WR.b8_*); only the SCREENS are here. Both work with no signal and send nothing.
   Saved on this device: wr.g_speech {start}, wr.g_80s {game, snake, invaders, blocks} (each game's table as the
   Kobo's settings/band80s.lua keeps it). */
(function () {
  "use strict";
  var T = window.WRGames.kit, lc = T.lc, $ = T.$, esc = T.esc;
  function K() { return T.k(); }
  function each(sel, fn) { Array.prototype.forEach.call(document.querySelectorAll(sel), fn); }

  // A tool's screen: calls hidden() when the device sleeps or another app comes up, back() again on return.
  function watch(hidden, shown) {
    function f() { if (document.visibilityState === "hidden") hidden(); else if (shown) shown(); }
    document.addEventListener("visibilitychange", f);
    return function () { document.removeEventListener("visibilitychange", f); };
  }

  // ------------------------------------------------------------------ Speech Timer (btmcore.lua)
  // Only the start time is kept (wr.g_speech), so it carries on if the screen is closed or the device sleeps.
  var Speech = (function () {
    function dial() {
      var h = '<rect x="188" y="8" width="24" height="20" rx="3"/><rect x="195" y="26" width="10" height="26"/>' +
        '<g class="thick"><line x1="304" y1="108" x2="322" y2="88"/><line x1="96" y1="108" x2="78" y2="88"/></g>' +
        '<circle class="case" cx="200" cy="216" r="164"/>';
      for (var i = 0; i < 60; i++) h += '<line class="' + (i % 5 ? "tick" : "tick big") + '" x1="200" y1="66" x2="200" y2="' + (i % 5 ? 75 : 87) + '" transform="rotate(' + i * 6 + ' 200 216)"/>';
      h += '<text x="200" y="110" class="num">60</text><text x="308" y="223" class="num">15</text><text x="92" y="223" class="num">45</text>' +
        '<rect class="win" x="128" y="262" width="144" height="50" rx="5"/><text id="st-time" x="200" y="299" class="read">0:00</text>' +
        '<text id="st-cap" x="200" y="160" class="cap"></text>' +
        '<line id="st-min" class="min" x1="200" y1="216" x2="200" y2="150"/><line id="st-sec" class="sec" x1="200" y1="240" x2="200" y2="86"/>' +
        '<circle cx="200" cy="216" r="10"/><circle class="dot" cx="200" cy="216" r="4"/>';
      return '<svg class="st-dial" viewBox="0 0 400 392" role="img" aria-label="Stopwatch">' + h + "</svg>";
    }
    function open(game) {
      T.withRules(game, function () {
        var kept = K().get("g_speech", null), start = kept && +kept.start || 0, stopped = null, timer = null;
        function now() { return Date.now() / 1000; }
        function show() {
          clearTimeout(timer);
          if (!$("st-time")) return;
          var t = start ? Math.max(0, now() - start) : stopped || 0, r = lc("st_text", t, start || 0);
          $("st-time").textContent = r.time;
          $("st-min").setAttribute("transform", "rotate(" + (t / 60 * 6) % 360 + " 200 216)");
          $("st-sec").setAttribute("transform", "rotate(" + Math.floor(t) % 60 * 6 + " 200 216)");
          $("st-cap").textContent = !start && stopped != null ? "Stopped" : "";
          var msg = start ? r.msg : stopped != null ? "Speech over! Tap RESET for the next one." : "Tap START as soon as the speech begins.";
          if ($("st-msg").textContent !== msg) $("st-msg").textContent = msg;
          $("st-go").textContent = start ? "STOP" : stopped != null ? "RESET" : "START";
          if (start) timer = setTimeout(show, 1000 - (t % 1) * 1000 + 15);
        }
        function press() {
          if (start) { stopped = Math.max(0, now() - start); start = 0; K().put("g_speech", null); K().wakeLock(false); }
          else if (stopped != null) stopped = null;
          else { start = now(); K().put("g_speech", {start: start}); K().wakeLock(true); }
          show();
        }
        K().S.view = "game";
        K().screen('<div class="wr-screen">' + T.bar("Speech Timer", true) + '<div class="st" aria-live="off">' + dial() +
          '<div class="st-side"><div id="st-msg"></div><button class="wr-btn go" id="st-go"></button></div></div></div>');
        $("gm-back").onclick = function () { T.home(); };
        $("gm-more").onclick = function () {
          T.menu([{text: "How it works", fn: function () {
            T.tell("A stopwatch for the speeches at a gig. Tap START when the speech begins and STOP when it ends; RESET puts it back to " +
              "0:00. Guess how long it will be out loud, with your neighbours.\n\nIt needs no signal, and nothing is recorded or sent. " +
              "The stopwatch keeps going if you close this screen or the device sleeps.");
          }}]);
        };
        $("st-go").onclick = press;
        if (start) K().wakeLock(true);
        var unwatch = watch(function () { clearTimeout(timer); }, function () { if (start) K().wakeLock(true); show(); });
        T.onLeave(function () { clearTimeout(timer); unwatch(); K().wakeLock(false); });
        show();
      });
    }
    return {open: open};
  })();

  // ------------------------------------------------------------------ 80s Games (b80console on the Kobos)
  // The same console: arrows, START, A (alto clef), B (bass clef), a list to change game. Also swipes and a tap on
  // the field, and a keyboard's arrows, Enter/Space, A and B. The clock stops whenever the screen is covered or left.
  var Eighties = (function () {
    var SPEEDS = ["slow", "normal", "fast"], SPEED_NAMES = {slow: "Slow", normal: "Normal", fast: "Fast"};
    var DIRS = {up: [0, -1], down: [0, 1], left: [-1, 0], right: [1, 0]};
    var SPRITES = [
      [["...##...", "..####..", ".##..##.", "########", "..#..#..", ".#.##.#."], ["...##...", "..####..", ".##..##.", "########", ".#.##.#.", "#......#"]],
      [[".#....#.", "..####..", ".######.", "##.##.##", "########", "#.#..#.#"], [".#....#.", "#.####.#", "########", "##.##.##", ".######.", ".#....#."]],
      [["..####..", ".######.", "##.##.##", "########", ".##..##.", "##....##"], ["..####..", ".######.", "##.##.##", "########", "..#..#..", ".#.##.#."]]];
    var CANNON = ["....#....", "...###...", ".#######.", "#########", "#########"];
    var UFO = ["...####...", ".########.", "##.#..#.##", ".###..###."];
    var BOOM = ["#..#..#", ".#.#.#.", "..###..", "###.###", "..###..", ".#.#.#.", "#..#..#"];

    function colours() {
      var c = getComputedStyle(document.documentElement);
      function v(n) { return c.getPropertyValue(n).trim(); }
      return {ink: v("--ink"), bg: v("--surface"), accent: v("--accent"), bad: v("--bad"), warn: v("--warn"), muted: v("--muted")};
    }
    function sprite(x, rows, px, py, size, col, fill) {
      var sw = rows[0].length, sh = rows.length, u = size * (fill || 0.8) / sw, ox = px + (size - u * sw) / 2, oy = py + (size - u * sh) / 2;
      x.fillStyle = col;
      rows.forEach(function (line, j) {
        for (var i = 0; i < sw; i++) if (line[i] === "#") x.fillRect(ox + i * u, oy + j * u, u + 0.4, u + 0.4);
      });
    }

    // Each game: what differs from the others. d = its saved table {state, speed, best, played, …}; m = the running screen.
    var GAMES = {
      snake: {
        name: "Snake", secs: {slow: 0.5, normal: 0.33, fast: 0.22}, alias: {a: "start", b: "start"},
        starts: function (w) { return !!DIRS[w]; },
        bestKey: function (d) { return d.speed + "/" + (d.wrap ? "wrap" : "walls"); },
        ended: function (r) { return r === "dead" || r === "won"; },
        hint: function (d, m) {
          var s = d.state;
          if (s.won) return "The snake fills the field: you've won! Tap an arrow to play again.";
          if (s.over) return (m.newBest ? "Game over, and a new best!" : "Game over.") + " Tap an arrow to play again.";
          if (m.running) return SPEED_NAMES[d.speed] + " speed";
          return !m.started && s.score === 0 ? "Tap an arrow or START to begin." : "Paused. Tap an arrow or START to go on.";
        },
        caps: function (d, m) { var w = m.running ? "Pause" : d.state.over ? "Play again" : "Go"; return {a: w, b: w, start: w}; },
        paint: function (x, size, d, col) {
          var s = d.state, n = s.n, edge = d.wrap ? 2 : 5, c = (size - 2 * edge) / n, g = c * 0.08;
          function at(p) { return [edge + (p[0] - 1) * c, edge + (p[1] - 1) * c]; }
          x.strokeStyle = col.ink; x.lineWidth = edge; x.setLineDash(d.wrap ? [6, 6] : []);
          x.strokeRect(edge / 2, edge / 2, size - edge, size - edge); x.setLineDash([]);
          if (s.food) {
            var f = at(s.food);
            x.strokeStyle = x.fillStyle = col.bad; x.lineWidth = c * 0.12;
            x.beginPath(); x.arc(f[0] + c / 2, f[1] + c / 2, c * 0.34, 0, 7); x.stroke();
            x.beginPath(); x.arc(f[0] + c / 2, f[1] + c / 2, c * 0.13, 0, 7); x.fill();
          }
          x.fillStyle = col.accent;
          s.snake.forEach(function (p, i) {
            var a = at(p), q = s.snake[i + 1];
            x.fillRect(a[0] + g, a[1] + g, c - 2 * g, c - 2 * g);
            if (q && Math.abs(q[0] - p[0]) + Math.abs(q[1] - p[1]) === 1) {
              var b = at(q);
              x.fillRect(Math.min(a[0], b[0]) + g, Math.min(a[1], b[1]) + g, Math.abs(a[0] - b[0]) + c - 2 * g, Math.abs(a[1] - b[1]) + c - 2 * g);
            }
          });
          var h = at(s.snake[0]), dir = DIRS[s.dir];
          if (s.over && !s.won) {
            x.strokeStyle = col.bg; x.lineWidth = c * 0.12; x.beginPath();
            x.moveTo(h[0] + 2 * g, h[1] + 2 * g); x.lineTo(h[0] + c - 2 * g, h[1] + c - 2 * g);
            x.moveTo(h[0] + c - 2 * g, h[1] + 2 * g); x.lineTo(h[0] + 2 * g, h[1] + c - 2 * g); x.stroke();
          } else {
            x.fillStyle = col.bg;
            [-1, 1].forEach(function (k) {
              x.beginPath();
              x.arc(h[0] + c * (0.5 + 0.2 * (dir[0] || k)), h[1] + c * (0.5 + 0.2 * (dir[1] || k)), c * 0.09, 0, 7); x.fill();
            });
          }
        },
        rules: "Steer the snake to the round food. Each one eaten makes it a square longer. Don't hit the walls or the snake itself.\n\n" +
          "Steer with the arrows (or swipe on the field). START, A or B (or a tap on the field) pauses the game and starts it again; an arrow starts it too, heading that way.\n\n" +
          "⋯ menu: New game, Speed, Walls or Wrap around (going off one side comes back on the other), Your best scores, Change game.",
      },
      invaders: {
        name: "Sky Raiders", secs: {slow: 0.33, normal: 0.25, fast: 0.18}, alias: {}, repeat: {left: 1, right: 1},
        starts: function (w) { return w === "left" || w === "right" || w === "a" || w === "b"; },
        ended: function (r) { return r === "over"; },
        hint: function (d, m) {
          var s = d.state;
          if (s.over) return (s.invaded ? "The invaders have landed." : "Game over.") + (m.newBest ? " A new best!" : "") + " Tap START to play again.";
          if (m.running) return "Wave " + s.wave + " · cannons left: " + s.lives;
          return s.ticks === 0 ? "Tap START or an arrow to begin." : "Paused (wave " + s.wave + ", cannons left: " + s.lives + "). Tap START to go on.";
        },
        caps: function (d, m) { return {a: "Fire", b: "Fire", start: m.running ? "Pause" : d.state.over ? "Play again" : "Go"}; },
        paint: function (x, size, d, col) {
          var s = d.state, e = 3, c = (size - 2 * e) / s.w, kinds = [col.bad, col.warn, col.accent];
          function px(v) { return e + (v - 1) * c; }
          x.strokeStyle = col.ink; x.lineWidth = e; x.strokeRect(e / 2, e / 2, size - e, size - e);
          s.aliens.forEach(function (a) { sprite(x, SPRITES[a[2] - 1][s.frame], px(a[0]), px(a[1]), c, kinds[a[2] - 1]); });
          Object.keys(s.shields).forEach(function (k) {
            var p = k.split(","), n = s.shields[k], h = c * 0.25;
            x.fillStyle = col.ink;
            for (var i = 0; i < n; i++) x.fillRect(px(+p[0]) + 1, px(+p[1]) + c - (i + 1) * h - c * 0.1, c - 2, h - 1.5);
          });
          if (s.ufo) sprite(x, UFO, px(s.ufo[0]), px(1), c, col.ink, 0.95);
          if (s.shot) { x.fillStyle = col.ink; x.fillRect(px(s.shot[0]) + c * 0.44, px(s.shot[1]) + c * 0.15, c * 0.12, c * 0.7); }
          s.bombs.forEach(function (b) {
            var bx = px(b[0]) + c / 2, by = px(b[1]) + c * 0.12, w = c * 0.12, q = c * 0.25;
            x.fillStyle = col.ink;
            x.fillRect(bx - w, by, w, q); x.fillRect(bx, by + q, w, q); x.fillRect(bx - w, by + 2 * q, w, q);
          });
          if (!(s.respawn > 0 || (s.over && !s.invaded))) sprite(x, CANNON, px(s.cannon), px(s.h), c, col.ink, 0.9);
          s.boom.forEach(function (b) { sprite(x, BOOM, px(b[0]), px(b[1]), c, col.bad); });
          for (var i = 1; i < s.lives; i++) sprite(x, CANNON, e + 3 + (i - 1) * c * 0.6, e + 2, c * 0.55, col.muted, 0.9);
        },
        rules: "Stop the invaders before they land. They march from side to side, stepping down a row at each edge, and get faster as fewer are left.\n\n" +
          "◀ ▶ (hold to keep moving, or swipe on the field) move your cannon at the bottom. A or B fires (one shot at a time). START (or a tap on the field) pauses and goes on.\n\n" +
          "Hide under the four shields: bombs and your own shots wear them away. Top row 30 points, middle rows 20, bottom rows 10; the mystery ship along the top 50 to 300. " +
          "Three cannons; a cleared wave brings the next, a little lower.",
      },
      blocks: {
        name: "Blocks", factor: {slow: 1.35, normal: 1, fast: 0.75}, alias: {}, repeat: {left: 1, right: 1, down: 1},
        starts: function () { return true; },
        ended: function (r) { return r === "over"; },
        hint: function (d, m) {
          var s = d.state;
          if (s.over) return (m.newBest ? "Game over, and a new best!" : "Game over.") + " Tap START to play again.";
          if (m.running) return "Level " + s.level + " · rows " + s.lines;
          return !m.started && s.score === 0 && s.lines === 0 ? "Tap START or any button to begin." : "Paused (level " + s.level + ", rows " + s.lines + "). Tap START to go on.";
        },
        caps: function (d, m) { return {a: "Turn right", b: "Turn left", start: m.running ? "Pause" : d.state.over ? "Play again" : "Go"}; },
        paint: function (x, size, d, col) {
          var s = d.state, e = 3, c = (size - 2 * e) / s.h, w = c * s.w, ox = (size - w) * 0.3, v = lc("b8_blocks", s);
          x.strokeStyle = col.ink; x.lineWidth = e; x.strokeRect(ox - e / 2, e / 2, w + e, size - e);
          function sq(cx, cy, k) { block(x, ox + (cx - 1) * c, e + (cy - 1) * c, c, k, col); }
          s.grid.forEach(function (row, r) { row.forEach(function (k, i) { if (k) sq(i + 1, r + 1, k); }); });
          x.strokeStyle = col.muted; x.lineWidth = 1.5; x.setLineDash([3, 3]);
          v.ghost.forEach(function (q) { if (q[1] >= 1) x.strokeRect(ox + (q[0] - 1) * c + 3, e + (q[1] - 1) * c + 3, c - 6, c - 6); });
          x.setLineDash([]);
          v.piece.forEach(function (q) { if (q[1] >= 1) sq(q[0], q[1], s.piece.k); });
          var nx = ox + w + (size - ox - w - 4 * c) / 2;
          x.fillStyle = col.ink; x.font = "700 " + Math.max(13, c * 0.8) + "px " + getComputedStyle(document.body).fontFamily; x.textAlign = "center";
          x.fillText("Next", nx + 2 * c, c * 1.6);
          v.next.forEach(function (q) { block(x, nx + (q[0] + (4 - v.next_n) / 2) * c, (q[1] + 2.4) * c, c, s.next, col); });
        },
        rules: "Falling blocks: fit the pieces together to fill whole rows across the well. A full row disappears; clear several at once for more points " +
          "(100, 300, 500, 800 times the level). The game ends when the pieces pile up to the top.\n\n" +
          "◀ ▶ move the piece (hold to keep moving), ▼ moves it down a row, ▲ drops it all the way. A (alto clef) turns it clockwise, B (bass clef) anticlockwise. START (or a tap on the field) pauses and goes on. Swipes on the field work like the arrows.\n\n" +
          "A dotted outline shows where the piece will land, and the next piece waits beside the well. Every 10 rows the level goes up and the pieces fall faster. A piece that lands can still be slid for a moment before it settles.",
      },
    };
    // One square: the Kobo's seven patterns (told apart without colour), each with a tint.
    var TINT = ["", "#4f7395", "#9a4f7a", "#2f7d6b", "#b0622a", "#5a62ad", "#7d7420", "#a33f3f"];
    function block(x, px, py, c, k, col) {
      var g = 0.6, n = c - 2 * g, b = Math.max(1.5, c / 9);
      px += g; py += g;
      x.fillStyle = TINT[k]; x.fillRect(px, py, n, n);
      x.fillStyle = "#fff";
      if (k === 2) x.fillRect(px + b, py + b, n - 2 * b, n - 2 * b);
      else if (k === 3) { x.fillRect(px + b, py + b, n - 2 * b, n - 2 * b); x.fillStyle = TINT[k]; x.fillRect(px + n / 3, py + n / 3, n / 3, n / 3); }
      else if (k === 4) for (var i = 1; i < 4; i++) x.fillRect(px + b, py + n * i / 4 - b / 2, n - 2 * b, b);
      else if (k === 5) for (var j = 1; j < 4; j++) x.fillRect(px + n * j / 4 - b / 2, py + b, b, n - 2 * b);
      else if (k === 6) x.fillRect(px + n * 0.3, py + n * 0.3, n * 0.4, n * 0.4);
      else if (k === 7) { x.fillRect(px + n / 2, py + b, n / 2 - b, n / 2 - b); x.fillRect(px + b, py + n / 2, n / 2 - b, n / 2 - b); }
    }

    function open(game) {
      T.withRules(game, function () {
        var all = K().get("g_80s", null) || {}, id = GAMES[all.game] ? all.game : "snake";
        var m = {running: false, newBest: false}, d, P, timer = null, rep = null;

        function load(which) {
          id = which; P = GAMES[id]; d = all[id] && typeof all[id] === "object" ? all[id] : {};
          if (SPEEDS.indexOf(d.speed) < 0) d.speed = "normal";
          if (!d.best || typeof d.best !== "object" || Array.isArray(d.best)) d.best = {};
          d.state = d.state && lc("b8_valid", id, d.state) || fresh();
          all.game = id; all[id] = d; m.newBest = m.started = false;
        }
        function fresh() { return lc("b8_new", id, +d.start_level || 1); }
        function save() { K().put("g_80s", all); }
        function key() { return P.bestKey ? P.bestKey(d) : d.speed; }
        function interval() { return P.secs ? P.secs[d.speed] : lc("b8_blocks", d.state).interval * P.factor[d.speed]; }

        function paint() {
          var cv = $("eg-field");
          if (!cv) return;
          var size = cv.clientWidth, r = Math.min(3, window.devicePixelRatio || 1);
          if (!size) return;
          if (cv.width !== Math.round(size * r)) cv.width = cv.height = Math.round(size * r);
          var x = cv.getContext("2d"), col = colours();
          x.setTransform(r, 0, 0, r, 0, 0);
          x.fillStyle = col.bg; x.fillRect(0, 0, size, size);
          P.paint(x, size, d, col);
        }
        function words() {
          if (!$("eg-score")) return;
          var s = d.state, c = P.caps(d, m);
          $("eg-score").textContent = "Score " + s.score + "   Best " + Math.max(+d.best[key()] || 0, s.score);
          $("eg-hint").textContent = P.hint(d, m);
          $("eg-capa").textContent = c.a; $("eg-capb").textContent = c.b; $("eg-caps").textContent = c.start;
        }
        function show() { paint(); words(); }
        function again() { clearTimeout(timer); if (m.running) timer = setTimeout(step, interval() * 1000); }
        function run() { if (m.running || d.state.over) return; m.running = m.started = true; K().wakeLock(true); words(); again(); }
        function pause() {
          clearTimeout(timer); stopRepeat();
          if (!m.running) return;
          m.running = false; K().wakeLock(false); save(); show();
        }
        function newGame() { pause(); d.state = fresh(); m.newBest = m.started = false; save(); show(); }
        function ended() {
          clearTimeout(timer); stopRepeat(); m.running = false; K().wakeLock(false);
          d.played = (+d.played || 0) + 1;
          if (d.state.score > (+d.best[key()] || 0)) { d.best[key()] = d.state.score; m.newBest = true; }
          save(); show();
        }
        function step() {
          if (!m.running) return;
          if (!$("eg-field")) return pause();
          var r = lc("b8_step", id, d.state, !!d.wrap);
          d.state = r.s;
          if (P.ended(r.res)) return ended();
          show(); again();
        }
        function press(what) {
          what = P.alias[what] || what;
          if (what === "start") {
            if (m.running) pause();
            else { if (d.state.over) newGame(); run(); }
            return;
          }
          if (!m.running && !P.starts(what)) return;
          if (d.state.over) newGame();
          // Blocks: the press that starts the clock only starts it; Snake's heads that way; Sky Raiders' counts
          if (m.running || id !== "blocks") d.state = lc("b8_press", id, d.state, what, !m.running).s;
          if (d.state.over) return ended();
          if (!m.running) run();
          show();
        }
        function stopRepeat() { clearTimeout(rep); rep = null; }
        function hold(what) {
          stopRepeat(); press(what);
          if (!P.repeat || !P.repeat[what]) return;
          rep = setTimeout(function go() { if (!m.running) return; press(what); rep = setTimeout(go, id === "blocks" ? 70 : 110); }, 260);
        }

        function speedMenu() {
          T.menu(SPEEDS.map(function (sp) {
            return {text: (sp === d.speed ? "✓ " : "") + SPEED_NAMES[sp], fn: function () { d.speed = sp; save(); show(); }};
          }));
        }
        function bests() {
          var lines = SPEEDS.map(function (sp) {
            return SPEED_NAMES[sp] + ": " + (id === "snake" ? (+d.best[sp + "/walls"] || 0) + " with walls, " + (+d.best[sp + "/wrap"] || 0) + " wrapping around" : +d.best[sp] || 0);
          });
          T.tell(P.name + ": your best scores\n\n" + lines.join("\n") + "\n\nGames played: " + (+d.played || 0));
        }
        function games() {
          pause();
          T.menu(Object.keys(GAMES).map(function (g) {
            return {text: (g === id ? "✓ " : "") + GAMES[g].name, fn: function () { if (g !== id) { save(); load(g); save(); draw(); } }};
          }));
        }
        function more() {
          pause();
          var items = [{text: "New game", fn: newGame}, {text: "Speed: " + SPEED_NAMES[d.speed], fn: speedMenu}];
          if (id === "snake") items.push({text: d.wrap ? "Edges: wrap around (change to walls)" : "Edges: walls (change to wrap around)",
            fn: function () { d.wrap = !d.wrap; save(); show(); }});
          if (id === "blocks") items.push({text: "Starting level: " + (+d.start_level || 1), fn: function () {
            T.menu([1, 3, 5, 8].map(function (lv) {
              return {text: (lv === (+d.start_level || 1) ? "✓ " : "") + "Level " + lv, fn: function () {
                d.start_level = lv;
                if (d.state.score === 0 && d.state.lines === 0) newGame(); else { save(); T.tell("This is used from your next new game."); }
              }};
            }));
          }});
          items.push({text: "Your best scores", fn: bests}, {text: "Change game…", fn: games}, {text: "How to play", fn: function () { T.tell(P.rules); }});
          T.menu(items);
        }

        function draw() {
          function b(what, inner, cls, name) { return '<button class="' + cls + '" data-k="' + what + '" aria-label="' + name + '">' + inner + "</button>"; }
          function clef(what, icon, name) {
            return '<div class="eg-key">' + b(what, '<i style="-webkit-mask-image:url(/static/reader/icons/' + icon + ".svg);mask-image:url(/static/reader/icons/" + icon + '.svg)"></i>', "eg-round", name) +
              '<span id="eg-cap' + what + '"></span></div>';
          }
          K().S.view = "game";
          K().screen('<div class="wr-screen">' + T.bar("80s Games", true) + '<div class="eg" aria-live="off">' +
            '<button class="wr-btn eg-drop" id="eg-drop">' + esc(P.name) + "  ▼</button>" +
            '<div class="eg-fieldbox"><canvas id="eg-field" role="img" aria-label="' + esc(P.name) + '"></canvas></div>' +
            '<div class="eg-status"><strong id="eg-score"></strong><span id="eg-hint" class="muted"></span></div>' +
            '<div class="eg-pad">' + b("up", "▲", "eg-arrow up", "Up") + b("left", "◀", "eg-arrow left", "Left") + b("right", "▶", "eg-arrow right", "Right") +
            b("down", "▼", "eg-arrow down", "Down") + '</div><div class="eg-keys"><div class="eg-key">' + b("start", "START", "eg-start", "Start or pause") + '<span id="eg-caps"></span></div>' +
            '<div class="eg-ab">' + clef("b", "band80s.bass", "B, the bass clef") + clef("a", "band80s.alto", "A, the alto clef") + "</div></div></div></div>");
          $("gm-back").onclick = function () { T.home(); };
          $("gm-more").onclick = more;
          $("eg-drop").onclick = games;
          each("[data-k]", function (el) {
            var k = el.getAttribute("data-k");
            el.addEventListener("pointerdown", function (ev) { if (ev.button) return; ev.preventDefault(); hold(k); });
            ["pointerup", "pointercancel", "pointerleave"].forEach(function (n) { el.addEventListener(n, stopRepeat); });
            el.addEventListener("click", function (ev) { if (ev.detail === 0) press(k); });      // Enter on a button, a screen reader
            el.addEventListener("contextmenu", function (ev) { ev.preventDefault(); });
          });
          var from = null, f = $("eg-field");
          f.addEventListener("pointerdown", function (ev) { from = [ev.clientX, ev.clientY]; });
          f.addEventListener("pointerup", function (ev) {
            if (!from) return;
            var dx = ev.clientX - from[0], dy = ev.clientY - from[1];
            from = null;
            if (Math.max(Math.abs(dx), Math.abs(dy)) < 20) return press("start");
            press(Math.abs(dx) > Math.abs(dy) ? (dx < 0 ? "left" : "right") : dy < 0 ? "up" : "down");
          });
          show();
        }
        var KEYS = {ArrowUp: "up", ArrowDown: "down", ArrowLeft: "left", ArrowRight: "right", Enter: "start", " ": "start", a: "a", A: "a", b: "b", B: "b"};
        function onKey(ev) {
          var k = KEYS[ev.key];
          if (!k || ev.ctrlKey || ev.metaKey || ev.altKey || document.querySelector(".wr-dialog") || !$("eg-field")) return;
          if ((ev.key === "Enter" || ev.key === " ") && document.activeElement && document.activeElement.tagName === "BUTTON") return;
          ev.preventDefault();
          if (ev.repeat && !(P.repeat && P.repeat[k])) return;
          press(k);
        }
        load(id);
        document.addEventListener("keydown", onKey);
        window.addEventListener("resize", paint);
        var unwatch = watch(pause);
        T.onLeave(function () {
          pause(); save(); unwatch();
          document.removeEventListener("keydown", onKey); window.removeEventListener("resize", paint);
        });
        draw();
      });
    }
    return {open: open};
  })();

  WRGames.add("eighties", {blurb: "Snake, Sky Raiders and Blocks, with arrows, START, A and B.", modes: ["computer"], open: Eighties.open});
  WRGames.add("speech", {blurb: "A stopwatch for the speeches, with something to read while you wait.", modes: ["computer"], tool: true, open: Speech.open});
})();
