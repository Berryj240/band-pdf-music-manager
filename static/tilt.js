/* Band Music Manager: straightening a page that isn't quite level (Add a piece and Edit a piece).

window.BmmTilt:
  grown(w, h, deg)          the size of a w x h page turned by deg (the page grows to fit, so nothing is cut)
  place(w0, h0, R, deg)     pdf-lib drawPage options {x, y, rotate} that draw an embedded page (its own
                            unturned size w0 x h0) turned by its rotation R (0/90/180/270) and then deg,
                            filling [0, W] x [0, H] of the grown size exactly
  tiltCanvas(c, deg)        a new canvas: c turned by deg on white, grown to fit
  level(canvas)             the turn (degrees, ±5) that makes the staff lines level, or 0
  open(opts)                the Straighten dialog (below)
Angles are degrees clockwise as seen on the screen. */
(function () {
  "use strict";
  var MAX = 5, RAD = Math.PI / 180;

  function grown(w, h, deg) {
    var a = Math.abs(deg) * RAD, c = Math.cos(a), s = Math.sin(a);
    return { w: w * c + h * s, h: w * s + h * c };
  }
  // The page is drawn turned anticlockwise (PDF's way) by phi = -(R + deg) round its bottom-left
  // corner; moving that corner by minus the turned page's lowest corner puts it all on the sheet.
  function place(w0, h0, R, deg) {
    var phi = -((R || 0) + (deg || 0)) * RAD, c = Math.cos(phi), s = Math.sin(phi);
    var xs = [0, w0 * c, -h0 * s, w0 * c - h0 * s], ys = [0, w0 * s, h0 * c, w0 * s + h0 * c];
    return { x: -Math.min.apply(null, xs), y: -Math.min.apply(null, ys), rotate: phi / RAD };
  }
  function tiltCanvas(src, deg) {
    if (!deg) return src;
    var g = grown(src.width, src.height, deg), c = document.createElement("canvas");
    c.width = Math.round(g.w); c.height = Math.round(g.h);
    var ctx = c.getContext("2d");
    ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
    ctx.translate(c.width / 2, c.height / 2); ctx.rotate(deg * RAD);
    ctx.drawImage(src, -src.width / 2, -src.height / 2);
    return c;
  }

  // Staff lines are long runs of dark pixels: at the angle they run at, the dark pixels pile up
  // into a few rows. Try angles (coarse, then fine) and keep the one with the sharpest rows.
  function level(canvas) {
    var W = canvas.width, H = canvas.height, k = Math.max(1, W / 900);
    var w = Math.round(W / k), h = Math.round(H / k);
    var small = document.createElement("canvas"); small.width = w; small.height = h;
    var ctx = small.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, w, h);
    ctx.drawImage(canvas, 0, 0, w, h);
    var d = ctx.getImageData(0, 0, w, h).data, xs = [], ys = [];
    for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
      var i = (y * w + x) * 4;
      if (d[i] + d[i + 1] + d[i + 2] < 360) { xs.push(x - w / 2); ys.push(y - h / 2); }
    }
    if (xs.length < 200) return 0;
    var step = Math.max(1, Math.floor(xs.length / 80000)), n = Math.ceil(h * 1.2) + 8;
    function score(a) {
      var c = Math.cos(a * RAD), s = Math.sin(a * RAD), bins = new Float64Array(n), off = n / 2, t = 0;
      for (var j = 0; j < xs.length; j += step) {
        var r = Math.round(ys[j] * c - xs[j] * s + off);
        if (r >= 0 && r < n) bins[r]++;
      }
      for (var b = 0; b < n; b++) t += bins[b] * bins[b];
      return t;
    }
    function best(from, to, by) {
      var top = from, most = -1;
      for (var a = from; a <= to + 1e-9; a += by) { var v = score(a); if (v > most) { most = v; top = a; } }
      return top;
    }
    var skew = best(-MAX, MAX, 0.25);
    skew = best(skew - 0.25, skew + 0.25, 0.05);
    // lines running down to the right by `skew` are put level by turning the other way
    var turn = -Math.round(skew * 10) / 10;
    return Math.abs(turn) < 0.05 ? 0 : Math.max(-MAX, Math.min(MAX, turn));
  }

  // ------------------------------------------------------------------ the dialog
  // opts: title, count (pages), start (page index), angles [deg per page], same (tick "the same
  // angle for every page" to start with), render(i, pxWidth) -> Promise<canvas> (the page as shown,
  // not straightened), saveText, note, onSave(angles) -> Promise (an error is shown in the dialog), closeFirst (close the
  // dialog while saving; it opens again if saving fails).
  var D = null;
  function el(tag, attrs, kids) {
    var e = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === "text") e.textContent = attrs[k];
      else if (k === "class") e.className = attrs[k];
      else if (k.slice(0, 2) === "on") e.addEventListener(k.slice(2), attrs[k]);
      else e.setAttribute(k, attrs[k]);
    });
    (kids || []).forEach(function (c) { if (c) e.appendChild(typeof c === "string" ? document.createTextNode(c) : c); });
    return e;
  }
  function build() {
    var q = {};
    var dlg = el("dialog", { class: "crop-dialog tilt-dialog", "aria-labelledby": "tilt-title" }, [
      q.title = el("h2", { id: "tilt-title", text: "Straighten" }),
      el("p", { class: "hint", text: "Turn the page until the staff lines run along the orange lines. Auto-straighten finds the staff lines for you. " +
        "The page grows a little to fit, so nothing is cut off; Crop… can trim it afterwards." }),
      q.pages = el("div", { class: "actions crop-pages" }, [
        q.prev = el("button", { type: "button", class: "quiet small", "aria-label": "Previous page", text: "◀" }),
        q.pageNo = el("span", { class: "small" }),
        q.next = el("button", { type: "button", class: "quiet small", "aria-label": "Next page", text: "▶" })
      ]),
      q.stage = el("div", { class: "tilt-stage" }, [
        q.canvas = el("canvas", { class: "tilt-page" }),
        el("div", { class: "tilt-grid", "aria-hidden": "true" })
      ]),
      el("div", { class: "tilt-controls" }, [
        q.left = el("button", { type: "button", class: "quiet small", title: "Turn left a little", text: "⟲ 0.1°" }),
        q.range = el("input", { type: "range", min: -MAX, max: MAX, step: "0.1", value: "0", "aria-label": "Turn (degrees)" }),
        q.right = el("button", { type: "button", class: "quiet small", title: "Turn right a little", text: "⟳ 0.1°" }),
        q.out = el("output", { class: "tilt-out", text: "0.0°" })
      ]),
      q.sameBox = el("label", { class: "check" }, [q.same = el("input", { type: "checkbox" }), " The same angle for every page"]),
      q.note = el("p", { class: "small" }),
      q.problem = el("p", { class: "small bad-text", role: "alert" }),
      el("div", { class: "actions" }, [
        q.save = el("button", { type: "button", text: "Save" }),
        q.auto = el("button", { type: "button", class: "quiet", text: "Auto-straighten" }),
        q.autoAll = el("button", { type: "button", class: "quiet", text: "Auto-straighten every page" }),
        q.zero = el("button", { type: "button", class: "quiet", text: "Level (0°)" }),
        q.cancel = el("button", { type: "button", class: "quiet", text: "Cancel" })
      ])
    ]);
    document.body.appendChild(dlg);
    q.dlg = dlg;
    q.prev.onclick = function () { show(D.at - 1); };
    q.next.onclick = function () { show(D.at + 1); };
    q.range.oninput = function () { set(+this.value); };
    q.left.onclick = function () { set(cur() - 0.1); };
    q.right.onclick = function () { set(cur() + 0.1); };
    q.zero.onclick = function () { set(0); };
    q.same.onchange = function () { if (this.checked) set(cur()); };
    q.auto.onclick = function () {
      busy(true);
      pageCanvas(D.at, 1400).then(function (c) { set(level(c)); }).then(function () { busy(false); }, fail);
    };
    q.autoAll.onclick = function () {
      busy(true); q.same.checked = false;
      var chain = Promise.resolve();
      D.angles.forEach(function (_, i) {
        chain = chain.then(function () {
          q.note.textContent = "Reading page " + (i + 1) + " of " + D.count + "…";
          return pageCanvas(i, 1400).then(function (c) { D.angles[i] = level(c); });
        });
      });
      chain.then(function () { q.note.textContent = D.opts.note || ""; busy(false); show(D.at); }, fail);
    };
    q.cancel.onclick = function () { dlg.close(); };
    q.save.onclick = function () {
      busy(true); q.problem.textContent = "";
      var angles = D.angles.slice();
      // closeFirst: the page's own "working" pop-up can't show above an open dialog
      if (D.opts.closeFirst) dlg.close();
      new Promise(function (ok) { ok(D.opts.onSave(angles)); })
        .then(function () { busy(false); if (dlg.open) dlg.close(); },
              function (e) { if (!dlg.open) dlg.showModal(); fail(e); });
    };
    return q;
  }
  function fail(e) { busy(false); D.q.problem.textContent = (e && e.message) || String(e); }
  function busy(on) {
    var q = D.q;
    [q.save, q.auto, q.autoAll, q.zero, q.left, q.right, q.range].forEach(function (b) { b.disabled = on; });
  }
  function pageCanvas(i, px) {
    var key = i + "/" + px;
    if (!D.cache[key]) D.cache[key] = Promise.resolve(D.opts.render(i, px));
    return D.cache[key];
  }
  function cur() { return D.angles[D.at] || 0; }
  function set(deg) {
    deg = Math.round(Math.max(-MAX, Math.min(MAX, deg)) * 10) / 10;
    if (D.q.same.checked) D.angles = D.angles.map(function () { return deg; });
    else D.angles[D.at] = deg;
    draw();
  }
  function draw() {
    var q = D.q, deg = cur();
    q.range.value = String(deg);
    q.out.textContent = (deg > 0 ? "+" : "") + deg.toFixed(1) + "°";
    q.canvas.style.transform = "translate(-50%, -50%) rotate(" + deg + "deg)";
  }
  function show(i) {
    var q = D.q;
    D.at = Math.max(0, Math.min(D.count - 1, i));
    q.pageNo.textContent = "Page " + (D.at + 1) + " of " + D.count;
    q.prev.disabled = D.at === 0; q.next.disabled = D.at === D.count - 1;
    var token = ++D.token;
    var maxW = Math.min(window.innerWidth - 90, 1000), maxH = window.innerHeight - 440;
    return pageCanvas(D.at, Math.round(maxW * (window.devicePixelRatio || 1))).then(function (c) {
      if (token !== D.token) return;
      // the stage leaves room for the page at its most turned, so turning never moves the stage
      var g = grown(c.width, c.height, MAX), k = Math.min(maxW / g.w, Math.max(200, maxH) / g.h);
      var w = c.width * k, h = c.height * k;
      q.stage.style.width = Math.round(g.w * k) + "px"; q.stage.style.height = Math.round(g.h * k) + "px";
      q.canvas.width = c.width; q.canvas.height = c.height;
      q.canvas.getContext("2d").drawImage(c, 0, 0);
      q.canvas.style.width = w + "px"; q.canvas.style.height = h + "px";
      draw();
    }).catch(fail);
  }
  function open(opts) {
    if (!D) D = { q: build() };
    var q = D.q;
    D.opts = opts; D.count = opts.count; D.angles = (opts.angles || []).slice(); D.cache = {}; D.token = 0;
    while (D.angles.length < D.count) D.angles.push(0);
    q.title.textContent = opts.title || "Straighten";
    q.save.textContent = opts.saveText || "Save";
    q.note.textContent = opts.note || "";
    q.problem.textContent = "";
    q.pages.classList.toggle("hidden", D.count < 2);
    q.sameBox.classList.toggle("hidden", D.count < 2);
    q.autoAll.classList.toggle("hidden", D.count < 2);
    q.same.checked = !!opts.same && D.count > 1;
    busy(false);
    if (!q.dlg.open) q.dlg.showModal();
    return show(opts.start || 0);
  }

  window.BmmTilt = { grown: grown, place: place, tiltCanvas: tiltCanvas, level: level, open: open, MAX: MAX };
})();
