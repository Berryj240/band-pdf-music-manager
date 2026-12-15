/* "Working on it" pop-up: while the website is busy with Dropbox after a click (a form sent,
   a page that takes a moment to open, a page's own background request), a pop-up says so and
   covers the page, so nobody clicks something else meanwhile. It shows only after a short wait
   (quick answers never flash it) and goes by itself when the work is done.

   - Forms: every form, unless it was stopped (a "Cancel" on a confirm) or has data-no-busy.
     A form that downloads a file (data-download) gets a token; the website answers with a
     cookie bmm_dl=<token> beside the file, which tells this page the download has started.
   - Links: links to other pages of this site (not new tabs, downloads or #anchors).
   - Pages' own requests: window.bmmBusy(promise, title, text) shows it until the promise settles.

   While it's up, a self-playing snake (the same game as Band Sync Tool's bssnake.lua on the
   Kobos) moves along under the words, with a score: how far through the wait we probably are,
   from how long the same kind of wait took before in this browser (held at 99 until done).
   People who ask for less motion get the plain spinner instead. */
(function () {
  "use strict";
  var DELAY = 400;
  var box = null, timer = null, pending = 0, pollTimer = null;

  /* ---- The snake: a port of bssnake.lua (same rules, same random numbers) ---- */
  var COLS = 16, ROWS = 6, START_LENGTH = 3, MAX_LENGTH = 18;
  var DIRS = [[1, 0], [0, 1], [-1, 0], [0, -1]];

  function rand(g, n) {
    g.seed = (g.seed * 1103515245 + 12345) % 2147483648;
    return Math.floor(g.seed / 65536) % n;            // 0-based here (Lua's is 1-based)
  }
  function occupied(g, x, y, ignoreTail) {
    var last = g.body.length - ((ignoreTail && g.grow === 0) ? 1 : 0);
    for (var i = 0; i < last; i++) if (g.body[i][0] === x && g.body[i][1] === y) return true;
    return false;
  }
  function placeFood(g) {
    var free = [];
    for (var y = 0; y < ROWS; y++) for (var x = 0; x < COLS; x++) if (!occupied(g, x, y)) free.push([x, y]);
    g.food = free.length ? free[rand(g, free.length)] : null;
  }
  function reset(g) {
    var y = Math.floor(ROWS / 2);
    g.body = []; g.dir = 0; g.grow = 0;
    for (var i = 0; i < START_LENGTH; i++) g.body.push([START_LENGTH - 1 - i, y]);
    placeFood(g);
  }
  function newGame(seed) {
    var g = { seed: seed || 1, eaten: 0, hungry: 0 };
    reset(g);
    return g;
  }
  // Squares still reachable from (x, y) without crossing the snake: so it doesn't turn into a dead end.
  function room(g, x, y, limit) {
    var seen = {}, queue = [[x, y]], n = 0;
    seen[y * COLS + x] = true;
    while (queue.length && n < limit) {
      var c = queue.pop();
      n++;
      for (var i = 0; i < 4; i++) {
        var nx = c[0] + DIRS[i][0], ny = c[1] + DIRS[i][1], k = ny * COLS + nx;
        if (nx >= 0 && ny >= 0 && nx < COLS && ny < ROWS && !seen[k] && !occupied(g, nx, ny, true)) {
          seen[k] = true; queue.push([nx, ny]);
        }
      }
    }
    return n;
  }
  function step(g) {
    var head = g.body[0], best = -1, bestScore = null;
    for (var i = 0; i < 4; i++) {
      var back = ((i - g.dir) % 4 + 4) % 4 === 2;
      var nx = head[0] + DIRS[i][0], ny = head[1] + DIRS[i][1];
      if (back || nx < 0 || ny < 0 || nx >= COLS || ny >= ROWS || occupied(g, nx, ny, true)) continue;
      var score = g.food ? -(Math.abs(nx - g.food[0]) + Math.abs(ny - g.food[1])) : 0;
      if (room(g, nx, ny, g.body.length + 2) < g.body.length + 1) score -= 1000;   // a dead end
      if (i === g.dir) score += 0.5;                                               // straight on
      score += (rand(g, 100) + 1) / 1000;                                          // a little wander
      if (bestScore === null || score > bestScore) { best = i; bestScore = score; }
    }
    if (best < 0) { reset(g); return; }
    g.dir = best;
    var hx = head[0] + DIRS[best][0], hy = head[1] + DIRS[best][1];
    g.body.unshift([hx, hy]);
    if (++g.hungry > 40) { g.hungry = 0; placeFood(g); }     // food it won't risk reaching moves on
    if (g.food && hx === g.food[0] && hy === g.food[1]) {
      g.eaten++; g.hungry = 0;
      if (g.body.length < MAX_LENGTH) g.grow++;
      placeFood(g);
    }
    if (g.grow > 0) g.grow--; else g.body.pop();
  }

  /* ---- How long each kind of wait takes (learnt in this browser, 60/40 like the Kobos) ---- */
  var GUESS = { saving: 6, opening: 3, making: 15, page: 6 };
  var STORE = "bmm_waits";
  function waits() {
    try { return JSON.parse(localStorage.getItem(STORE) || "{}") || {}; } catch (e) { return {}; }
  }
  function expected(kind) {
    var w = waits()[kind];
    return (typeof w === "number" && w > 0) ? w : (GUESS[kind.split(" ")[0]] || 6);
  }
  function learn(kind, seconds) {
    if (!kind || !(seconds > 0.3) || seconds > 900) return;
    try {
      var all = waits(), old = all[kind];
      all[kind] = (typeof old === "number" && old > 0) ? old * 0.6 + seconds * 0.4 : seconds;
      var keys = Object.keys(all);
      if (keys.length > 60) delete all[keys[0]];
      localStorage.setItem(STORE, JSON.stringify(all));
    } catch (e) { /* no storage: the guesses do */ }
  }
  // One kind per page or form address, with long ids and numbers taken out, so every
  // setlist's page counts as the same kind of wait.
  function kindFor(type, url) {
    var path = "";
    try { path = new URL(url || location.href, location.href).pathname; } catch (e) { path = ""; }
    path = path.replace(/\/[^\/]*\d[^\/]*/g, "/#").replace(/\/plans\/[^\/]+/, "/plans/#");
    return type + " " + path;
  }

  function reducedMotion() {
    try { return window.matchMedia("(prefers-reduced-motion: reduce)").matches; } catch (e) { return false; }
  }

  /* ---- The pop-up ---- */
  var game = null, playTimer = null, started = 0, kind = "", canvas = null, scoreEl = null;

  function make() {
    if (box) return box;
    box = document.createElement("div");
    box.className = "busy hidden";
    box.setAttribute("role", "alertdialog");
    box.setAttribute("aria-modal", "true");
    box.setAttribute("aria-labelledby", "busy-title");
    box.innerHTML = '<div class="busy-card"><span class="busy-spin" aria-hidden="true"></span>' +
      '<div class="busy-words"><p class="busy-title" id="busy-title"></p><p class="busy-text"></p>' +
      '<canvas class="busy-snake" aria-hidden="true"></canvas><p class="busy-score" aria-hidden="true"></p></div></div>';
    document.body.appendChild(box);
    canvas = box.querySelector(".busy-snake");
    scoreEl = box.querySelector(".busy-score");
    return box;
  }

  function draw() {
    if (!canvas || !game) return;
    var css = getComputedStyle(box.querySelector(".busy-card"));
    var w = canvas.clientWidth || 320, cell = Math.floor(w / COLS), h = cell * ROWS;
    var ratio = window.devicePixelRatio || 1;
    if (canvas.width !== Math.round(cell * COLS * ratio) || canvas.height !== Math.round(h * ratio)) {
      canvas.width = Math.round(cell * COLS * ratio); canvas.height = Math.round(h * ratio);
      canvas.style.height = h + "px";
    }
    var c = canvas.getContext("2d");
    c.setTransform(ratio, 0, 0, ratio, 0, 0);
    c.clearRect(0, 0, cell * COLS, h);
    c.fillStyle = css.getPropertyValue("--line").trim() || "#dde1de";
    c.fillRect(0, 0, cell * COLS, h);
    var gap = Math.max(1, Math.round(cell / 8));
    if (game.food) {
      c.fillStyle = css.getPropertyValue("--ink").trim() || "#1d2421";
      c.beginPath();
      c.arc(game.food[0] * cell + cell / 2, game.food[1] * cell + cell / 2, cell / 2 - gap * 1.5, 0, Math.PI * 2);
      c.fill();
    }
    c.fillStyle = css.getPropertyValue("--accent").trim() || "#1f5c4f";
    for (var i = 0; i < game.body.length; i++) {
      var p = game.body[i];
      c.fillRect(p[0] * cell + gap, p[1] * cell + gap, cell - gap * 2, cell - gap * 2);
    }
  }

  function showScore(done) {
    if (!scoreEl) return;
    var n = done ? 100 : Math.min(99, Math.floor((Date.now() - started) / 1000 / expected(kind) * 100));
    scoreEl.textContent = "Score: " + n;
  }

  function startPlaying() {
    stopPlaying();
    if (reducedMotion() || !canvas || !canvas.getContext) { box.classList.add("busy-still"); return; }
    box.classList.remove("busy-still");
    try {
      game = newGame(Date.now() % 100000 + 1);
      draw(); showScore();
      playTimer = setInterval(function () {
        try { step(game); draw(); showScore(); } catch (e) { stopPlaying(); box.classList.add("busy-still"); }
      }, 125);   // 8 moves a second (twice the Kobo's 4)
    } catch (e) { box.classList.add("busy-still"); }
  }
  function stopPlaying() { clearInterval(playTimer); playTimer = null; }

  var cur = ["", ""];
  function show(title, text, k) {
    clearTimeout(timer);
    cur = [title, text];
    kind = k || "page";
    started = Date.now();
    timer = setTimeout(function () {
      var b = make();
      b.querySelector(".busy-title").textContent = cur[0];
      b.querySelector(".busy-text").textContent = cur[1];
      b.classList.remove("hidden");
      document.body.setAttribute("aria-busy", "true");
      if (document.activeElement && document.activeElement.blur) document.activeElement.blur();
      startPlaying();
    }, DELAY);
  }
  // finished: the wait really ended (an answer came), so it counts towards the expected time.
  function hide(finished) {
    clearTimeout(timer); clearInterval(pollTimer);
    if (finished === true && started) learn(kind, (Date.now() - started) / 1000);
    started = 0;
    stopPlaying();
    if (box) box.classList.add("hidden");
    document.body.removeAttribute("aria-busy");
  }

  var SAVING = ["Working on it…", "The website is updating Dropbox. This can take a little while: please wait, " +
                "the page carries on by itself when it's done."];
  var OPENING = ["Opening…", "Reading the music from Dropbox. This can take a moment."];
  var MAKING = ["Making the PDF…", "The download starts by itself when it's ready."];

  document.addEventListener("submit", function (e) {
    var f = e.target;
    if (e.defaultPrevented || f.hasAttribute("data-no-busy") || (f.target && f.target !== "_self")) return;
    var action = f.getAttribute("action") || location.href;
    if (f.hasAttribute("data-download")) {
      var token = String(Date.now()) + Math.random().toString(36).slice(2, 8);
      var input = f.querySelector("input[name=dl_token]");
      if (!input) { input = document.createElement("input"); input.type = "hidden"; input.name = "dl_token"; f.appendChild(input); }
      input.value = token;
      show(MAKING[0], MAKING[1], kindFor("making", action));
      var since = Date.now();
      clearInterval(pollTimer);
      pollTimer = setInterval(function () {
        if (document.cookie.indexOf("bmm_dl=" + token) >= 0) hide(true);
        else if (Date.now() - since > 180000) hide();
      }, 400);
      return;
    }
    var post = (f.method || "get").toLowerCase() === "post";
    show(post ? SAVING[0] : OPENING[0], post ? SAVING[1] : OPENING[1], kindFor(post ? "saving" : "opening", action));
  });

  document.addEventListener("click", function (e) {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    var a = e.target.closest && e.target.closest("a[href]");
    if (!a || a.hasAttribute("download") || a.hasAttribute("data-no-busy") || (a.target && a.target !== "_self")) return;
    var href = a.getAttribute("href");
    if (!href || href.charAt(0) === "#" || /^(javascript|mailto|tel):/i.test(href)) return;
    if (a.origin !== location.origin) return;
    if (a.pathname === location.pathname && a.search === location.search && a.hash) return;
    show(OPENING[0], OPENING[1], kindFor("opening", a.href));
  });

  // Leaving for the next page = the website answered: that's how long this kind of wait took.
  window.addEventListener("pagehide", function () { if (started) learn(kind, (Date.now() - started) / 1000); started = 0; });
  // Back to a page kept by the browser: never leave the pop-up showing.
  window.addEventListener("pageshow", function () { hide(); });

  // Change what the pop-up says while it's up (a page's own progress: "Getting the music: 3 of 12").
  window.bmmBusyText = function (title, text) {
    if (!pending) return;
    if (title) cur[0] = title;
    if (text) cur[1] = text;
    if (box) {
      box.querySelector(".busy-title").textContent = cur[0];
      box.querySelector(".busy-text").textContent = cur[1];
    }
  };

  window.bmmBusy = function (promise, title, text) {
    pending++;
    if (pending === 1) show(title || SAVING[0], text || SAVING[1], kindFor("page " + (title || "saving"), location.href));
    else { if (title) cur[0] = title; if (text) cur[1] = text; }
    var done = function () {
      if (--pending > 0) return;
      pending = 0;
      if (box && !box.classList.contains("hidden") && playTimer) {
        // a moment with the full score before it goes
        stopPlaying(); showScore(true);
        learn(kind, (Date.now() - started) / 1000); started = 0;
        setTimeout(function () { if (!pending) hide(); }, 350);
      } else hide(true);
    };
    promise.then(done, done);
    return promise;
  };

  // For tests: the game on its own.
  window.__bmmSnake = { newGame: newGame, step: step, COLS: COLS, ROWS: ROWS, MAX_LENGTH: MAX_LENGTH };
})();
