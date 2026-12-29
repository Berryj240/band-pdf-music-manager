/* One piece's edit page (admin): replace a file with another PDF, add a file to a part, delete
   a file. The PDF goes from the browser straight to Dropbox (a temporary upload link), under a
   temporary name; the website then swaps it in (library.finish_edit), so a failed upload never
   loses the old music. */
(function () {
  "use strict";
  var P = window.PIECE;
  var $ = function (id) { return document.getElementById(id); };

  function api(what, body) {
    return fetch(P.api + what, { method: "POST", credentials: "same-origin",
      headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) })
      .then(function (r) {
        return r.json().catch(function () { return { ok: false, error: "The website answered " + r.status }; })
          .then(function (d) { if (!r.ok || d.ok === false) throw new Error(d.error || ("Error " + r.status)); return d; });
      });
  }

  function upload(link, path, storage, bytes) {
    return fetch(link, { method: "POST", headers: { "Content-Type": "application/octet-stream" }, body: bytes,
                        credentials: link.indexOf("/") === 0 ? "same-origin" : "omit" })
      .then(function (r) { if (!r.ok) throw new Error("Dropbox answered " + r.status); })
      .catch(function () {
        // the browser couldn't use Dropbox's link: send it through the website instead
        return fetch(P.api + "upload?storage=" + storage + "&path=" + encodeURIComponent(path), {
          method: "POST", credentials: "same-origin", headers: { "Content-Type": "application/octet-stream" }, body: bytes
        }).then(function (r) { return r.json().then(function (d) {
          if (!r.ok || d.ok === false) {
            if (/already there/.test(d.error || "")) return;
            throw new Error(d.error || ("Error " + r.status));
          }
        }); });
      });
  }

  function done(said) {
    location.href = P.page + "?title=" + encodeURIComponent(P.title) + "&said=" + encodeURIComponent(said);
  }

  // Save one PDF as a file of this piece: replacing `path`, or added to `folder` as `label`.
  function send(job, bytes) {
    $("status").textContent = "Saving…";
    var body = { title: P.title, files: [{ folder: job.folder, part: job.label, size: bytes.length }],
                 replace: job.path ? [job.path] : [] };
    return api("prepare-edit", body).then(function (plan) {
      var f = plan.files[0];
      return upload(f.url, f.upload_path, plan.storage, bytes).then(function () {
        return api("finish-edit", { title: P.title, storage: plan.storage, replace: plan.replace,
                                    files: [{ path: f.path }] });
      }).then(function (r) {
        if (r.kept.length) throw new Error("the new file didn't arrive, so nothing was changed. Try again.");
        done(job.path ? "Replaced " + job.name + "." : "Added " + r.saved.join(", ") + ".");
        return new Promise(function () {});   // the page is reloading: keep the pop-up up
      });
    });
  }

  var dlg = $("file-dialog"), current = null;
  function fileName(label) { return P.title + " - " + current.folder + " - " + (label.trim() || "Part") + ".pdf"; }
  function ask(job, file, bytes) {
    current = job;
    $("fd-problem").textContent = "";
    var kb = Math.round(bytes.length / 1024) + " KB";
    if (job.path) {
      $("fd-title").textContent = "Replace " + job.name;
      $("fd-text").textContent = "With " + file.name + " (" + kb + "), as it is. It keeps the name " + job.name +
        ", so players' annotations stay with it; if the pages are laid out differently, the annotations may need moving.";
      $("fd-label-box").classList.add("hidden");
    } else {
      $("fd-title").textContent = "Add to folder " + job.folder;
      $("fd-text").textContent = "Adds " + file.name + " (" + kb + "), as it is, to this part's music for " + P.title + ".";
      $("fd-label-box").classList.remove("hidden");
      $("fd-label").value = job.labels.length ? "" : job.part;
      var show = function () { $("fd-name").textContent = "Saved as " + fileName($("fd-label").value); };
      $("fd-label").oninput = show; show();
    }
    $("fd-ok").disabled = false;
    $("fd-ok").onclick = function () {
      if (!job.path) {
        var l = $("fd-label").value.trim();
        if (!l) { $("fd-problem").textContent = "Give the part a name for the file name."; return; }
        if (job.labels.some(function (x) { return x.toLowerCase() === l.toLowerCase(); })) {
          $("fd-problem").textContent = "This part already has a file called that: give it a different name (e.g. Bass Drum), or use Replace."; return;
        }
        job.label = l;
      }
      $("fd-ok").disabled = true;
      dlg.close();          // the "working" pop-up can't show above an open dialog
      window.bmmBusy(send(job, bytes)).catch(function (e) {
        $("fd-ok").disabled = false;
        $("fd-problem").textContent = "Not saved: " + e.message;
        $("status").textContent = "";
        dlg.showModal();
      });
    };
    $("fd-cancel").onclick = function () { dlg.close(); };
    dlg.showModal();
    if (!job.path) $("fd-label").focus();
  }

  // ---------------------------------------------------------------- crop screen
  // Boxes are fractions of the page as shown (0..1, from the top-left); up to PAD past each edge
  // = a white margin. Saving makes a new file whose pages are those boxes (the music drawn from
  // the original, vector, nothing re-rendered), same name, and moves players' annotations to match.
  // A sheet holding two pages side by side can be split: a line between them (found from the
  // gap, draggable) and a box for each half; saving puts the two cropped halves side by side
  // again on one sheet, top-aligned, at the same size (so annotations only move, never scale).
  // Each page's setting: K.cfg[i] = {box} or {split: true, at, L, R} (at = the line, a fraction).
  var PAD = 0.08, MIN = 0.05;
  var K = { doc: null, bytes: null, n: 0, at: 0, cfg: [], sizes: [], ink: {}, job: null };
  if (window.pdfjsLib) pdfjsLib.GlobalWorkerOptions.workerSrc = P.worker;
  function whole() { return { l: 0, t: 0, r: 1, b: 1 }; }
  function halves(at) { return { split: true, at: at, L: { l: 0, t: 0, r: at, b: 1 }, R: { l: at, t: 0, r: 1, b: 1 } }; }
  function copy(c) { return JSON.parse(JSON.stringify(c)); }
  function sameSizes() {
    return K.sizes.every(function (z) { return Math.abs(z.w - K.sizes[0].w) < 2 && Math.abs(z.h - K.sizes[0].h) < 2; });
  }
  function wide(i) { var z = K.sizes[i]; return z.w > z.h * 1.15; }
  function openCrop(folder, path, name, part) {
    if (!window.pdfjsLib || !window.PDFLib) { alert("The crop tools didn't load: check the internet connection and reload the page."); return; }
    K.job = { folder: folder, path: path, name: name, label: part };
    $("crop-title").textContent = "Crop " + name;
    $("crop-problem").textContent = "";
    $("status").textContent = "";
    window.bmmBusy(fetch(P.api + "file?title=" + encodeURIComponent(P.title) + "&path=" + encodeURIComponent(path), { credentials: "same-origin" })
      .then(function (r) { if (!r.ok) throw new Error("the website answered " + r.status); return r.arrayBuffer(); })
      .then(function (buf) {
        K.bytes = new Uint8Array(buf);
        return pdfjsLib.getDocument({ data: K.bytes.slice(), isEvalSupported: false }).promise;
      })
      .then(function (doc) {
        K.doc = doc; K.n = doc.numPages; K.at = 0; K.cfg = []; K.sizes = []; K.ink = {};
        var chain = Promise.resolve();
        for (var i = 1; i <= K.n; i++) (function (i) {
          chain = chain.then(function () { return doc.getPage(i).then(function (pg) {
            var vp = pg.getViewport({ scale: 1 }); K.sizes.push({ w: vp.width, h: vp.height }); K.cfg.push({ box: whole() });
          }); });
        })(i);
        return chain;
      }), "Opening the music…", "Reading " + name + ".")
      .then(function () {
        $("crop-pages").classList.toggle("hidden", K.n < 2);
        $("crop-all-box").classList.toggle("hidden", K.n < 2);
        $("crop-all").checked = sameSizes();
        $("crop-dialog").showModal();
        return showCropPage(0);
      })
      .catch(function (e) { $("status").textContent = "Couldn't open " + name + ": " + e.message; });
  }
  function showCropPage(i) {
    K.at = i;
    $("crop-page-no").textContent = "Page " + (i + 1) + " of " + K.n;
    $("crop-prev").disabled = i === 0; $("crop-next").disabled = i === K.n - 1;
    $("crop-split-box").classList.toggle("hidden", !wide(i));
    $("crop-split-on").checked = !!K.cfg[i].split;
    return K.doc.getPage(i + 1).then(function (pg) {
      var z = K.sizes[i];
      var maxW = Math.min(window.innerWidth - 90, 1100) / (1 + 2 * PAD), maxH = (window.innerHeight - 360) / (1 + 2 * PAD);
      var w = Math.max(160, Math.min(maxW, maxH * z.w / z.h)), h = w * z.h / z.w;
      var dpr = window.devicePixelRatio || 1;
      var vp = pg.getViewport({ scale: w * dpr / z.w });
      var cv = $("crop-canvas"); cv.width = Math.round(vp.width); cv.height = Math.round(vp.height);
      cv.style.width = w + "px"; cv.style.height = h + "px";
      cv.style.left = (w * PAD) + "px"; cv.style.top = (h * PAD) + "px";
      var st = $("crop-stage").style; st.width = (w * (1 + 2 * PAD)) + "px"; st.height = (h * (1 + 2 * PAD)) + "px";
      K.view = { w: w, h: h };
      drawCropBox();
      return pg.render({ canvasContext: cv.getContext("2d"), viewport: vp }).promise;
    });
  }
  // the boxes, the split line and the shading outside the boxes (one shape with holes, so two
  // boxes don't darken each other)
  function place(el, b) {
    var v = K.view, st = el.style;
    st.left = (v.w * (PAD + b.l)) + "px"; st.top = (v.h * (PAD + b.t)) + "px";
    st.width = (v.w * (b.r - b.l)) + "px"; st.height = (v.h * (b.b - b.t)) + "px";
  }
  function drawCropBox() {
    var c = K.cfg[K.at], v = K.view, W = v.w * (1 + 2 * PAD), H = v.h * (1 + 2 * PAD);
    var boxes = c.split ? [c.L, c.R] : [c.box];
    place($("crop-box"), boxes[0]);
    $("crop-box2").classList.toggle("hidden", !c.split);
    $("crop-split").classList.toggle("hidden", !c.split);
    if (c.split) {
      place($("crop-box2"), c.R);
      $("crop-split").style.left = (v.w * (PAD + c.at)) + "px";
      // The grip sits in the strip above the page, clear of both boxes' handles.
      var strip = v.h * PAD, gh = Math.max(14, Math.min(24, strip - 8)), g = $("crop-split").querySelector(".grip");
      g.style.height = gh + "px"; g.style.lineHeight = gh + "px"; g.style.top = Math.max(0, (strip - gh) / 2 - 3) + "px";
    }
    var d = "M0 0H" + W + "V" + H + "H0Z";
    boxes.forEach(function (b) {
      var x = v.w * (PAD + b.l), y = v.h * (PAD + b.t), w = v.w * (b.r - b.l), h = v.h * (b.b - b.t);
      d += "M" + x + " " + y + "h" + w + "v" + h + "h" + (-w) + "Z";
    });
    var svg = $("crop-shade"); svg.setAttribute("viewBox", "0 0 " + W + " " + H);
    svg.style.width = W + "px"; svg.style.height = H + "px";
    $("crop-shade-path").setAttribute("d", d);
  }
  function setCfg(c) {
    if ($("crop-all").checked) K.cfg = K.cfg.map(function () { return copy(c); });
    else K.cfg[K.at] = copy(c);
    drawCropBox();
  }
  // keeps a split's boxes on their own side of the line
  function fitSplit(c) {
    c.at = Math.min(0.85, Math.max(0.15, c.at));
    if (c.L.r > c.at) c.L.r = c.at;
    if (c.L.l > c.L.r - MIN) c.L.l = c.L.r - MIN;
    if (c.R.l < c.at) c.R.l = c.at;
    if (c.R.r < c.R.l + MIN) c.R.r = c.R.l + MIN;
    return c;
  }
  (function cropDrag() {
    var stage = $("crop-stage"), drag = null;
    function at(e) {
      var r = stage.getBoundingClientRect();
      return { x: (e.clientX - r.left) / K.view.w - PAD, y: (e.clientY - r.top) / K.view.h - PAD };
    }
    // which box (and which edge) a press is on
    function grab(p, target) {
      var c = K.cfg[K.at], near = 0.03;
      if (target && target.closest && target.closest("#crop-split .grip")) return { which: "split" };
      var list = c.split ? [["L", c.L], ["R", c.R]] : [["box", c.box]];
      var el = target && target.closest && target.closest(".crop-box");
      var h = target && target.getAttribute && target.getAttribute("data-h");
      if (el && h) return { which: el.id === "crop-box2" ? "R" : list[0][0], h: h };
      for (var k = 0; k < list.length; k++) {
        var b = list[k][1], hh = null;
        var inY = p.y > b.t - near && p.y < b.b + near, inX = p.x > b.l - near && p.x < b.r + near;
        if (inY && Math.abs(p.x - b.l) < near) hh = "w"; else if (inY && Math.abs(p.x - b.r) < near) hh = "e";
        else if (inX && Math.abs(p.y - b.t) < near) hh = "n"; else if (inX && Math.abs(p.y - b.b) < near) hh = "s";
        if (hh) return { which: list[k][0], h: hh };
      }
      return null;
    }
    stage.addEventListener("pointerdown", function (e) {
      var p = at(e), g = grab(p, e.target);
      if (!g) return;
      drag = { which: g.which, h: g.h, p: p, start: copy(K.cfg[K.at]) };
      stage.setPointerCapture(e.pointerId); e.preventDefault();
    });
    stage.addEventListener("pointermove", function (e) {
      if (!drag) return;
      var p = at(e), c = copy(K.cfg[K.at]), s = drag.start;
      if (drag.which === "split") { c.at = p.x; setCfg(fitSplit(c)); return; }
      var lo = -PAD, hi = 1 + PAD;
      if (drag.which === "L") hi = c.at;
      if (drag.which === "R") lo = c.at;
      var key = drag.which === "box" ? "box" : drag.which;
      var x = Math.min(hi, Math.max(lo, p.x)), y = Math.min(1 + PAD, Math.max(-PAD, p.y));
      var b = c[key], sb = s[key];
      if (drag.h === "n") b.t = Math.min(y, b.b - MIN);
      if (drag.h === "s") b.b = Math.max(y, b.t + MIN);
      if (drag.h === "w") b.l = Math.min(x, b.r - MIN);
      if (drag.h === "e") b.r = Math.max(x, b.l + MIN);
      if (drag.h === "move") {
        var dx = Math.min(hi - sb.r, Math.max(lo - sb.l, p.x - drag.p.x)), dy = Math.min(1 + PAD - sb.b, Math.max(-PAD - sb.t, p.y - drag.p.y));
        c[key] = { l: sb.l + dx, r: sb.r + dx, t: sb.t + dy, b: sb.b + dy };
      }
      setCfg(c);
    });
    stage.addEventListener("pointerup", function () { drag = null; });
  })();
  // The page's ink, read once at 400 px wide: which pixels are dark.
  function pageInk(i) {
    if (K.ink[i]) return K.ink[i];
    K.ink[i] = K.doc.getPage(i + 1).then(function (pg) {
      var z = K.sizes[i], vp = pg.getViewport({ scale: 400 / z.w });
      var c = document.createElement("canvas"); c.width = Math.round(vp.width); c.height = Math.round(vp.height);
      var ctx = c.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
      return pg.render({ canvasContext: ctx, viewport: vp }).promise.then(function () {
        var d = ctx.getImageData(0, 0, c.width, c.height).data, W = c.width, H = c.height, dark = new Uint8Array(W * H);
        for (var k = 0; k < W * H; k++) dark[k] = d[k * 4] + d[k * 4 + 1] + d[k * 4 + 2] < 450 ? 1 : 0;
        return { W: W, H: H, dark: dark };
      });
    });
    return K.ink[i];
  }
  // Auto-crop: the box round the dark pixels between x0 and x1 (fractions), plus a small margin,
  // kept within [lo, hi] across.
  function inkBox(ink, x0, x1, lo, hi) {
    var W = ink.W, H = ink.H, a = Math.max(0, Math.floor(x0 * W)), z = Math.min(W, Math.ceil(x1 * W));
    var rows = new Array(H).fill(0), cols = new Array(W).fill(0);
    for (var y = 0; y < H; y++) for (var x = a; x < z; x++) if (ink.dark[y * W + x]) { rows[y]++; cols[x]++; }
    var t = rows.findIndex(function (n) { return n > 1; }), b = H - 1 - rows.slice().reverse().findIndex(function (n) { return n > 1; });
    var l = cols.findIndex(function (n) { return n > 1; }), r = W - 1 - cols.slice().reverse().findIndex(function (n) { return n > 1; });
    if (t < 0 || l < 0) return { l: Math.max(lo, x0), t: 0, r: Math.min(hi, x1), b: 1 };
    var m = 0.02;
    return { l: Math.max(lo, l / W - m), t: Math.max(-PAD, t / H - m), r: Math.min(hi, (r + 1) / W + m), b: Math.min(1 + PAD, (b + 1) / H + m) };
  }
  function autoFor(i, c) {
    return pageInk(i).then(function (ink) {
      if (!c.split) return { box: inkBox(ink, 0, 1, -PAD, 1 + PAD) };
      return fitSplit({ split: true, at: c.at, L: inkBox(ink, 0, c.at, -PAD, c.at), R: inkBox(ink, c.at, 1, c.at, 1 + PAD) });
    });
  }
  // Where two side-by-side pages meet: the middle of the widest run of nearly empty columns
  // between 35% and 65% across (else the middle).
  function findGap(ink) {
    var W = ink.W, H = ink.H, a = Math.floor(W * 0.35), z = Math.ceil(W * 0.65), counts = [];
    for (var x = a; x < z; x++) { var n = 0; for (var y = 0; y < H; y++) n += ink.dark[y * W + x]; counts.push(n); }
    var least = Math.min.apply(null, counts), limit = least + Math.max(1, H * 0.005);
    var best = null, run = null;
    counts.forEach(function (n, k) {
      if (n <= limit) { run = run || { s: k, e: k }; run.e = k; if (!best || run.e - run.s > best.e - best.s) best = { s: run.s, e: run.e }; }
      else run = null;
    });
    return best ? (a + (best.s + best.e) / 2 + 0.5) / W : 0.5;
  }
  $("crop-split-on").addEventListener("change", function () {
    var on = this.checked;
    if (!on) { setCfg({ box: whole() }); return; }
    pageInk(K.at).then(function (ink) { setCfg(halves(findGap(ink))); });
  });
  $("crop-prev").addEventListener("click", function () { if (K.at > 0) showCropPage(K.at - 1); });
  $("crop-next").addEventListener("click", function () { if (K.at < K.n - 1) showCropPage(K.at + 1); });
  $("crop-whole").addEventListener("click", function () {
    var c = K.cfg[K.at];
    setCfg(c.split ? halves(c.at) : { box: whole() });
  });
  $("crop-auto").addEventListener("click", function () {
    var c = K.cfg[K.at];
    if (!$("crop-all").checked) { autoFor(K.at, c).then(setCfg); return; }
    // every page its own auto boxes, then one set that fits every page, so the pages stay alike
    var all = [], chain = Promise.resolve();
    for (var i = 0; i < K.n; i++) (function (i) { chain = chain.then(function () { return autoFor(i, c).then(function (r) { all[i] = r; }); }); })(i);
    chain.then(function () {
      var u = function (a, b) { return { l: Math.min(a.l, b.l), t: Math.min(a.t, b.t), r: Math.max(a.r, b.r), b: Math.max(a.b, b.b) }; };
      setCfg(all.reduce(function (a, b) {
        return a.split ? { split: true, at: a.at, L: u(a.L, b.L), R: u(a.R, b.R) } : { box: u(a.box, b.box) };
      }));
    });
  });
  $("crop-cancel").addEventListener("click", function () { $("crop-dialog").close(); });

  // The new file: each page = its box (or its two boxes side by side), the original page drawn
  // into it (turned pages allowed for), clipped to each box.
  function makeCropped() {
    var P2 = PDFLib;
    return P2.PDFDocument.load(K.bytes, { ignoreEncryption: true }).then(function (src) {
      return P2.PDFDocument.create().then(function (out) {
        var chain = Promise.resolve(), offsets = {};
        src.getPages().forEach(function (page, i) {
          chain = chain.then(function () {
            var cb = page.getCropBox ? page.getCropBox() : page.getMediaBox();
            return out.embedPage(page, { left: cb.x, bottom: cb.y, right: cb.x + cb.width, top: cb.y + cb.height }).then(function (emb) {
              var R = ((page.getRotation().angle || 0) % 360 + 360) % 360;
              var Ws = R % 180 ? cb.height : cb.width, Hs = R % 180 ? cb.width : cb.height;
              // draws the whole shown page with its bottom-left at (X0, Y0), clipped to (cx, cy, cw, ch)
              function draw(pg, X0, Y0, clip) {
                var o = { xScale: 1, yScale: 1 };
                if (R === 0) { o.x = X0; o.y = Y0; }
                if (R === 90) { o.x = X0; o.y = Y0 + Hs; o.rotate = P2.degrees(-90); }
                if (R === 180) { o.x = X0 + Ws; o.y = Y0 + Hs; o.rotate = P2.degrees(180); }
                if (R === 270) { o.x = X0 + Ws; o.y = Y0; o.rotate = P2.degrees(90); }
                if (clip) pg.pushOperators(P2.pushGraphicsState(), P2.rectangle(clip[0], clip[1], clip[2], clip[3]), P2.clip(), P2.endPath());
                pg.drawPage(emb, o);
                if (clip) pg.pushOperators(P2.popGraphicsState());
              }
              var c = K.cfg[i], r2 = function (v) { return Math.round(v * 100) / 100; };
              if (!c.split) {
                var b = c.box, W = (b.r - b.l) * Ws, H = (b.b - b.t) * Hs;
                draw(out.addPage([W, H]), -b.l * Ws, -(1 - b.b) * Hs, null);
                offsets[String(i + 1)] = [r2(b.l * Ws), r2(b.t * Hs)];
                return;
              }
              var L = c.L, Rb = c.R;
              var wL = (L.r - L.l) * Ws, hL = (L.b - L.t) * Hs, wR = (Rb.r - Rb.l) * Ws, hR = (Rb.b - Rb.t) * Hs;
              var Wt = wL + wR, Ht = Math.max(hL, hR), pg = out.addPage([Wt, Ht]);
              draw(pg, -L.l * Ws, Ht - (1 - L.t) * Hs, [0, Ht - hL, wL, hL]);
              draw(pg, wL - Rb.l * Ws, Ht - (1 - Rb.t) * Hs, [wL, Ht - hR, wR, hR]);
              // annotations left of the line move with the left page, the rest with the right one
              offsets[String(i + 1)] = { split: r2(c.at * Ws), parts: [[r2(L.l * Ws), r2(L.t * Hs)], [r2(Rb.l * Ws - wL), r2(Rb.t * Hs)]] };
            });
          });
        });
        return chain.then(function () {
          out.setTitle(K.job.name.replace(/\.pdf$/i, "")); out.setProducer("Band Music Manager");
          return out.save().then(function (bytes) { return { bytes: bytes, offsets: offsets }; });
        });
      });
    });
  }
  function isWhole(b) { return Math.abs(b.l) < 0.002 && Math.abs(b.t) < 0.002 && Math.abs(b.r - 1) < 0.002 && Math.abs(b.b - 1) < 0.002; }
  $("crop-save").addEventListener("click", function () {
    var same = K.cfg.every(function (c) { return !c.split && isWhole(c.box); });
    if (same) { $("crop-problem").textContent = "The crop is the whole page: nothing to change."; return; }
    var job = K.job;
    $("crop-dialog").close();
    window.bmmBusy(makeCropped().then(function (made) {
      var bytes = made.bytes;
      return api("prepare-edit", { title: P.title, files: [{ folder: job.folder, part: job.label, size: bytes.length }], replace: [job.path] })
        .then(function (plan) {
          var f = plan.files[0];
          return upload(f.url, f.upload_path, plan.storage, bytes).then(function () {
            var shift = {}; shift[f.path] = made.offsets;
            return api("finish-edit", { title: P.title, storage: plan.storage, replace: plan.replace, files: [{ path: f.path }], shift: shift });
          });
        }).then(function (r) {
          if (r.kept.length) throw new Error("the new file didn't arrive, so nothing was changed. Try again.");
          done("Cropped " + job.name + "." + (r.annotations ? " Players' annotations moved with it (" + r.annotations + " record" + (r.annotations !== 1 ? "s" : "") + ")." : ""));
          return new Promise(function () {});
        });
    })).catch(function (e) {
      $("crop-problem").textContent = "Not saved: " + e.message;
      $("crop-dialog").showModal();
    });
  });

  // ---------------------------------------------------------------- straighten screen
  // Fine turns (±5°) for pages that aren't quite level (BmmTilt). Saving makes a new file whose
  // pages are the turned pages, each grown to fit (nothing cut off; the music drawn from the
  // original, vector), same name; players' annotations turn with the music.
  function openTilt(folder, path, name, part) {
    if (!window.pdfjsLib || !window.PDFLib || !window.BmmTilt) { alert("The straightening tools didn't load: check the internet connection and reload the page."); return; }
    var job = { folder: folder, path: path, name: name, label: part }, T = {};
    $("status").textContent = "";
    window.bmmBusy(fetch(P.api + "file?title=" + encodeURIComponent(P.title) + "&path=" + encodeURIComponent(path), { credentials: "same-origin" })
      .then(function (r) { if (!r.ok) throw new Error("the website answered " + r.status); return r.arrayBuffer(); })
      .then(function (buf) { T.bytes = new Uint8Array(buf); return pdfjsLib.getDocument({ data: T.bytes.slice(), isEvalSupported: false }).promise; })
      .then(function (doc) { T.doc = doc; }), "Opening the music…", "Reading " + name + ".")
      .then(function () {
        BmmTilt.open({
          title: "Straighten " + name, count: T.doc.numPages, start: 0, same: false,
          saveText: "Save the straightened file",
          note: "Players' annotations on this file are turned with the music, so they stay where they were drawn.",
          render: function (i, px) {
            return T.doc.getPage(i + 1).then(function (pg) {
              var vp1 = pg.getViewport({ scale: 1 }), vp = pg.getViewport({ scale: px / vp1.width });
              var c = document.createElement("canvas"); c.width = Math.round(vp.width); c.height = Math.round(vp.height);
              var ctx = c.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
              return pg.render({ canvasContext: ctx, viewport: vp }).promise.then(function () { return c; });
            });
          },
          closeFirst: true,
          onSave: function (angles) {
            if (angles.every(function (a) { return !a; })) throw new Error("Every page is at 0°: nothing to change.");
            return window.bmmBusy(saveTilted(job, T.bytes, angles), "Saving…", "Straightening " + name + ".");
          }
        });
      })
      .catch(function (e) { $("status").textContent = "Couldn't open " + name + ": " + e.message; });
  }
  function makeTilted(bytes, angles, name) {
    var P2 = PDFLib;
    return P2.PDFDocument.load(bytes, { ignoreEncryption: true }).then(function (src) {
      return P2.PDFDocument.create().then(function (out) {
        var chain = Promise.resolve(), offsets = {};
        src.getPages().forEach(function (page, i) {
          chain = chain.then(function () {
            var cb = page.getCropBox ? page.getCropBox() : page.getMediaBox();
            return out.embedPage(page, { left: cb.x, bottom: cb.y, right: cb.x + cb.width, top: cb.y + cb.height }).then(function (emb) {
              var R = ((page.getRotation().angle || 0) % 360 + 360) % 360, deg = angles[i] || 0;
              var Ws = R % 180 ? cb.height : cb.width, Hs = R % 180 ? cb.width : cb.height;
              var g = BmmTilt.grown(Ws, Hs, deg), at = BmmTilt.place(cb.width, cb.height, R, deg);
              out.addPage([g.w, g.h]).drawPage(emb, { x: at.x, y: at.y, rotate: P2.degrees(at.rotate), xScale: 1, yScale: 1 });
              if (deg) offsets[String(i + 1)] = { rot: deg, w: Ws, h: Hs, W: g.w, H: g.h };
            });
          });
        });
        return chain.then(function () {
          out.setTitle(name.replace(/\.pdf$/i, "")); out.setProducer("Band Music Manager");
          return out.save().then(function (b) { return { bytes: b, offsets: offsets }; });
        });
      });
    });
  }
  function saveTilted(job, bytes, angles) {
    return makeTilted(bytes, angles, job.name).then(function (made) {
      return api("prepare-edit", { title: P.title, files: [{ folder: job.folder, part: job.label, size: made.bytes.length }], replace: [job.path] })
        .then(function (plan) {
          var f = plan.files[0];
          return upload(f.url, f.upload_path, plan.storage, made.bytes).then(function () {
            var shift = {}; shift[f.path] = made.offsets;
            return api("finish-edit", { title: P.title, storage: plan.storage, replace: plan.replace, files: [{ path: f.path }], shift: shift });
          });
        }).then(function (r) {
          if (r.kept.length) throw new Error("the new file didn't arrive, so nothing was changed. Try again.");
          done("Straightened " + job.name + "." + (r.annotations ? " Players' annotations turned with it (" + r.annotations + " record" + (r.annotations !== 1 ? "s" : "") + ")." : ""));
          return new Promise(function () {});
        });
    });
  }

  // ---------------------------------------------------------------- rename one file's part words
  function openRename(b) {
    var name = b.getAttribute("data-name"), part = b.getAttribute("data-part") || "", path = b.getAttribute("data-path");
    var labels = JSON.parse(b.getAttribute("data-labels") || "[]");
    var stem = name.slice(0, name.length - 4), cut = stem.length - part.length;   // "Piece - 05 - " + part
    var head = part && stem.slice(cut) === part ? stem.slice(0, cut) : stem + " - ";
    var dlg = $("rename-dialog");
    $("rn-title").textContent = "Rename " + name;
    $("rn-text").textContent = "Changes the part words after the number. The piece's name and number stay as they are.";
    $("rn-problem").textContent = "";
    $("rn-part").value = part;
    var show = function () { $("rn-name").textContent = "New name: " + head + ($("rn-part").value.trim() || "…") + ".pdf"; };
    $("rn-part").oninput = show; show();
    $("rn-ok").disabled = false;
    $("rn-ok").onclick = function () {
      var l = $("rn-part").value.trim();
      if (!l) { $("rn-problem").textContent = "Type the part name."; return; }
      if (l === part) { $("rn-problem").textContent = "That's its name already."; return; }
      if (labels.some(function (x) { return x !== part && x.toLowerCase() === l.toLowerCase(); })) {
        $("rn-problem").textContent = "This part already has a file called that."; return;
      }
      $("rn-ok").disabled = true;
      dlg.close();
      window.bmmBusy(api("rename-file", { title: P.title, path: path, part: l }).then(function (r) {
        done("Renamed " + r.name + " to " + r.new + "." + (r.annotations ? " Players' annotations went with it (" + r.annotations + " record" + (r.annotations !== 1 ? "s" : "") + ")." : ""));
        return new Promise(function () {});
      }), "Renaming…").catch(function (e) {
        $("rn-ok").disabled = false; $("rn-problem").textContent = "Not renamed: " + e.message; dlg.showModal();
      });
    };
    $("rn-cancel").onclick = function () { dlg.close(); };
    dlg.showModal();
    $("rn-part").focus(); $("rn-part").select();
  }

  // ---------------------------------------------------------------- Pages…: split, join, move, delete
  // The new file is a list of sheets; each sheet is one or two items side by side (top-aligned),
  // an item = a slice across one of the old pages: {src (0-based), l, r} (fractions of its width).
  // A page holding two pages side by side splits into two sheets (its left and right slices);
  // two neighbouring sheets of one item each join into one. Deleted sheets are kept (del) so
  // they can be put back. Players' annotations move with their slice (remap, below).
  var G = null;
  function openPages(folder, path, name, part) {
    if (!window.pdfjsLib || !window.PDFLib) { alert("The page tools didn't load: check the internet connection and reload the page."); return; }
    G = { job: { folder: folder, path: path, name: name, label: part }, src: {}, sizes: [] };
    $("status").textContent = "";
    window.bmmBusy(fetch(P.api + "file?title=" + encodeURIComponent(P.title) + "&path=" + encodeURIComponent(path), { credentials: "same-origin" })
      .then(function (r) { if (!r.ok) throw new Error("the website answered " + r.status); return r.arrayBuffer(); })
      .then(function (buf) { G.bytes = new Uint8Array(buf); return pdfjsLib.getDocument({ data: G.bytes.slice(), isEvalSupported: false }).promise; })
      .then(function (doc) {
        G.doc = doc;
        var chain = Promise.resolve();
        for (var i = 1; i <= doc.numPages; i++) (function (i) {
          chain = chain.then(function () { return doc.getPage(i).then(function (pg) {
            var vp = pg.getViewport({ scale: 1 }); G.sizes.push({ w: vp.width, h: vp.height });
          }); });
        })(i);
        return chain;
      }), "Opening the music…", "Reading " + name + ".")
      .then(function () {
        G.sheets = startSheets(); G.start = sheetKey();
        $("pg-title").textContent = "Pages of " + name;
        $("pg-problem").textContent = "";
        $("pages-dialog").showModal();
        drawPages();
      })
      .catch(function (e) { $("status").textContent = "Couldn't open " + name + ": " + e.message; });
  }
  function startSheets() { return G.sizes.map(function (_, i) { return { items: [{ src: i, l: 0, r: 1 }], del: false }; }); }
  function sheetKey() { return JSON.stringify(G.sheets.filter(function (s) { return !s.del; }).map(function (s) { return s.items; })); }
  function srcCanvas(i) {
    if (!G.src[i]) G.src[i] = G.doc.getPage(i + 1).then(function (pg) {
      var z = G.sizes[i], vp = pg.getViewport({ scale: 420 / z.h });
      var c = document.createElement("canvas"); c.width = Math.round(vp.width); c.height = Math.round(vp.height);
      var ctx = c.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
      return pg.render({ canvasContext: ctx, viewport: vp }).promise.then(function () { return c; });
    });
    return G.src[i];
  }
  // a sheet's size in points: slices side by side, as tall as the tallest
  function sheetSize(s) {
    var w = 0, h = 0;
    s.items.forEach(function (it) { var z = G.sizes[it.src]; w += (it.r - it.l) * z.w; h = Math.max(h, z.h); });
    return { w: w, h: h };
  }
  function sheetPicture(s, tall) {
    var z = sheetSize(s), dpr = window.devicePixelRatio || 1, k = tall * dpr / z.h;
    var c = document.createElement("canvas"); c.width = Math.round(z.w * k); c.height = Math.round(z.h * k);
    c.style.width = (z.w * tall / z.h) + "px"; c.style.height = tall + "px";
    var ctx = c.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
    var x = 0;
    s.items.forEach(function (it) {
      var sz = G.sizes[it.src], w = (it.r - it.l) * sz.w, at = x;
      srcCanvas(it.src).then(function (sc) {
        ctx.drawImage(sc, it.l * sc.width, 0, (it.r - it.l) * sc.width, sc.height, at * k, 0, w * k, sz.h * k);
      });
      x += w;
    });
    return c;
  }
  function wideItem(s) { if (s.items.length !== 1) return false; var it = s.items[0], z = G.sizes[it.src]; return (it.r - it.l) * z.w > z.h * 1.15; }
  // two slices of one page that meet again are one slice (so the page can be split again)
  function tidy(s) {
    if (s.items.length === 2 && s.items[0].src === s.items[1].src && Math.abs(s.items[0].r - s.items[1].l) < 1e-6)
      s.items = [{ src: s.items[0].src, l: s.items[0].l, r: s.items[1].r }];
    return s;
  }
  function el(tag, attrs, kids) {
    var e = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === "text") e.textContent = attrs[k];
      else if (k === "class") e.className = attrs[k];
      else if (k.slice(0, 2) === "on") e.addEventListener(k.slice(2), attrs[k]);
      else if (attrs[k] === true) e.setAttribute(k, "");
      else if (attrs[k] !== false && attrs[k] != null) e.setAttribute(k, attrs[k]);
    });
    (kids || []).forEach(function (c) { if (c) e.appendChild(typeof c === "string" ? document.createTextNode(c) : c); });
    return e;
  }
  function fromText(s) {
    var bits = s.items.map(function (it) {
      var half = it.l > 0.001 || it.r < 0.999 ? (it.l < 0.001 ? " (left)" : it.r > 0.999 ? " (right)" : " (middle)") : "";
      return (it.src + 1) + half;
    });
    return "from page " + bits.join(" + ");
  }
  function drawPages() {
    var list = $("pg-list"), bin = $("pg-bin"), tall = window.innerWidth < 600 ? 130 : 170;
    list.innerHTML = ""; bin.innerHTML = "";
    var live = [];
    G.sheets.forEach(function (s, i) { if (!s.del) live.push(i); });
    live.forEach(function (i, k) {
      var s = G.sheets[i];
      list.appendChild(el("div", { class: "add-page" }, [
        el("div", { class: "add-thumb" }, [sheetPicture(s, tall)]),
        el("span", { class: "small" }, ["Page " + (k + 1) + " ", el("span", { class: "pages-from", text: fromText(s) })]),
        el("div", { class: "add-tools" }, [
          el("button", { type: "button", class: "quiet small", "aria-label": "Move earlier", title: "Move earlier", text: "◀", disabled: k === 0,
                         onclick: function () { swap(i, live[k - 1]); } }),
          el("button", { type: "button", class: "quiet small", "aria-label": "Move later", title: "Move later", text: "▶", disabled: k === live.length - 1,
                         onclick: function () { swap(i, live[k + 1]); } }),
          wideItem(s) ? el("button", { type: "button", class: "quiet small", text: "✂ Split into two pages", onclick: function () { openSplit(i); } }) : null,
          s.items.length === 2 ? el("button", { type: "button", class: "quiet small", text: "Separate", onclick: function () { separate(i); } }) : null,
          el("button", { type: "button", class: "quiet small danger-text", text: "Delete", onclick: function () { s.del = true; drawPages(); } })
        ])
      ]));
      var next = live[k + 1];
      if (next !== undefined && s.items.length === 1 && G.sheets[next].items.length === 1)
        list.appendChild(el("div", { class: "add-gap" }, [
          el("button", { type: "button", class: "quiet small", text: "⇄ Put side by side", title: "Make these two pages one page, side by side",
                         onclick: function () { join(i, next); } })]));
    });
    G.sheets.forEach(function (s, i) {
      if (!s.del) return;
      bin.appendChild(el("div", { class: "add-page pg-del" }, [
        el("div", { class: "add-thumb" }, [sheetPicture(s, 100)]),
        el("span", { class: "small pages-from", text: fromText(s) }),
        el("button", { type: "button", class: "quiet small", text: "Put back", onclick: function () { s.del = false; drawPages(); } })]));
    });
    $("pg-bin-box").classList.toggle("hidden", !bin.children.length);
    var changed = sheetKey() !== G.start;
    $("pg-save").disabled = !changed;
    $("pg-summary").textContent = changed ? G.sizes.length + " page" + (G.sizes.length !== 1 ? "s" : "") + " now → " + live.length + " page" + (live.length !== 1 ? "s" : "") + " when saved." : "";
  }
  function swap(a, b) { var t = G.sheets[a]; G.sheets[a] = G.sheets[b]; G.sheets[b] = t; drawPages(); }
  function join(a, b) {
    G.sheets[a] = tidy({ items: G.sheets[a].items.concat(G.sheets[b].items), del: false });
    G.sheets.splice(b, 1); drawPages();
  }
  function separate(i) {
    var s = G.sheets[i];
    G.sheets.splice(i, 1, { items: [s.items[0]], del: false }, { items: [s.items[1]], del: false });
    drawPages();
  }
  // the split screen: the page with a line at the gap, moved by its grip above the page
  var SP = null;
  function openSplit(i) {
    var it = G.sheets[i].items[0], z = G.sizes[it.src];
    SP = { i: i, at: (it.l + it.r) / 2 };
    G.doc.getPage(it.src + 1).then(function (pg) {
      var maxW = Math.min(window.innerWidth - 90, 1000) / (1 + 2 * PAD), maxH = (window.innerHeight - 300) / (1 + 2 * PAD);
      var w = Math.max(200, Math.min(maxW, maxH * z.w / z.h)), h = w * z.h / z.w, dpr = window.devicePixelRatio || 1;
      var vp = pg.getViewport({ scale: w * dpr / z.w }), cv = $("sp-canvas");
      cv.width = Math.round(vp.width); cv.height = Math.round(vp.height);
      cv.style.width = w + "px"; cv.style.height = h + "px"; cv.style.left = (w * PAD) + "px"; cv.style.top = (h * PAD) + "px";
      var st = $("sp-stage").style; st.width = (w * (1 + 2 * PAD)) + "px"; st.height = (h * (1 + 2 * PAD)) + "px";
      SP.w = w; SP.h = h;
      var ctx = cv.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, cv.width, cv.height);
      return pg.render({ canvasContext: ctx, viewport: vp }).promise.then(function () {
        // the gap: the widest run of nearly empty columns in the middle third of the slice
        var W = cv.width, H = cv.height, d = ctx.getImageData(0, 0, W, H).data;
        var a = Math.floor(W * (it.l + (it.r - it.l) * 0.35)), b = Math.ceil(W * (it.l + (it.r - it.l) * 0.65)), counts = [];
        for (var x = a; x < b; x++) { var n = 0; for (var y = 0; y < H; y += 2) { var q = (y * W + x) * 4; if (d[q] + d[q + 1] + d[q + 2] < 450) n++; } counts.push(n); }
        var least = Math.min.apply(null, counts), limit = least + Math.max(1, H * 0.003), best = null, run = null;
        counts.forEach(function (n, k) {
          if (n <= limit) { run = run || { s: k, e: k }; run.e = k; if (!best || run.e - run.s > best.e - best.s) best = { s: run.s, e: run.e }; }
          else run = null;
        });
        if (best) SP.at = (a + (best.s + best.e) / 2 + 0.5) / W;
        drawSplit();
      });
    }).then(function () { if (!$("split-dialog").open) $("split-dialog").showModal(); });
  }
  function drawSplit() {
    var it = G.sheets[SP.i].items[0];
    SP.at = Math.min(it.l + (it.r - it.l) * 0.85, Math.max(it.l + (it.r - it.l) * 0.15, SP.at));
    $("sp-split").style.left = (SP.w * (PAD + SP.at)) + "px";
    var strip = SP.h * PAD, gh = Math.max(14, Math.min(24, strip - 8)), g = $("sp-split").querySelector(".grip");
    g.style.height = gh + "px"; g.style.lineHeight = gh + "px"; g.style.top = Math.max(0, (strip - gh) / 2 - 3) + "px";
  }
  (function splitDrag() {
    var stage = $("sp-stage"), on = false;
    stage.addEventListener("pointerdown", function (e) {
      if (!(e.target.closest && e.target.closest("#sp-split .grip"))) return;
      on = true; stage.setPointerCapture(e.pointerId); e.preventDefault();
    });
    stage.addEventListener("pointermove", function (e) {
      if (!on) return;
      var r = stage.getBoundingClientRect();
      SP.at = (e.clientX - r.left) / SP.w - PAD; drawSplit();
    });
    stage.addEventListener("pointerup", function () { on = false; });
  })();
  $("sp-cancel").addEventListener("click", function () { $("split-dialog").close(); });
  $("sp-ok").addEventListener("click", function () {
    var it = G.sheets[SP.i].items[0];
    G.sheets.splice(SP.i, 1, { items: [{ src: it.src, l: it.l, r: SP.at }], del: false }, { items: [{ src: it.src, l: SP.at, r: it.r }], del: false });
    $("split-dialog").close(); drawPages();
  });
  $("pg-reset").addEventListener("click", function () { G.sheets = startSheets(); drawPages(); });
  $("pg-cancel").addEventListener("click", function () { $("pages-dialog").close(); });

  // The new file, and where each old page's annotations go: remap = {"old page": [[new page, x from,
  // x to, dx, dy], ...]} in old shown points (a mark whose middle is in [from, to) moves to that page,
  // shifted by (-dx, -dy)); a page with no slices left was deleted.
  function makePages() {
    var P2 = PDFLib;
    return P2.PDFDocument.load(G.bytes, { ignoreEncryption: true }).then(function (src) {
      return P2.PDFDocument.create().then(function (out) {
        var pages = src.getPages(), embs = {}, remap = {}, chain = Promise.resolve(), n = 0;
        function emb(i) {
          if (!embs[i]) {
            var page = pages[i], cb = page.getCropBox ? page.getCropBox() : page.getMediaBox();
            embs[i] = out.embedPage(page, { left: cb.x, bottom: cb.y, right: cb.x + cb.width, top: cb.y + cb.height }).then(function (e) {
              var R = ((page.getRotation().angle || 0) % 360 + 360) % 360;
              return { e: e, R: R, Ws: R % 180 ? cb.height : cb.width, Hs: R % 180 ? cb.width : cb.height, w0: cb.width, h0: cb.height };
            });
          }
          return embs[i];
        }
        G.sheets.forEach(function (s) {
          if (s.del) return;
          chain = chain.then(function () {
            return Promise.all(s.items.map(function (it) { return emb(it.src); })).then(function (es) {
              var W = 0, H = 0;
              s.items.forEach(function (it, k) { W += (it.r - it.l) * es[k].Ws; H = Math.max(H, es[k].Hs); });
              var pg = out.addPage([W, H]), ox = 0, pageNo = ++n;
              s.items.forEach(function (it, k) {
                var e = es[k], w = (it.r - it.l) * e.Ws, X0 = ox - it.l * e.Ws, Y0 = H - e.Hs;
                var at = window.BmmTilt ? BmmTilt.place(e.w0, e.h0, e.R, 0) : { x: 0, y: 0, rotate: 0 };
                pg.pushOperators(P2.pushGraphicsState(), P2.rectangle(ox, Y0, w, e.Hs), P2.clip(), P2.endPath());
                pg.drawPage(e.e, { x: X0 + at.x, y: Y0 + at.y, rotate: P2.degrees(at.rotate), xScale: 1, yScale: 1 });
                pg.pushOperators(P2.popGraphicsState());
                var key = String(it.src + 1), r2 = function (v) { return Math.round(v * 100) / 100; };
                (remap[key] = remap[key] || []).push([pageNo, r2(it.l * e.Ws), r2(it.r * e.Ws), r2(it.l * e.Ws - ox), 0]);
                ox += w;
              });
            });
          });
        });
        return chain.then(function () {
          G.sizes.forEach(function (_, i) { remap[String(i + 1)] = remap[String(i + 1)] || []; });
          out.setTitle(G.job.name.replace(/\.pdf$/i, "")); out.setProducer("Band Music Manager");
          return out.save().then(function (b) { return { bytes: b, remap: remap }; });
        });
      });
    });
  }
  $("pg-save").addEventListener("click", function () {
    if (!G.sheets.some(function (s) { return !s.del; })) { $("pg-problem").textContent = "Every page is deleted: put one back, or delete the whole file instead."; return; }
    var job = G.job;
    $("pages-dialog").close();
    window.bmmBusy(makePages().then(function (made) {
      return api("prepare-edit", { title: P.title, files: [{ folder: job.folder, part: job.label, size: made.bytes.length }], replace: [job.path] })
        .then(function (plan) {
          var f = plan.files[0];
          return upload(f.url, f.upload_path, plan.storage, made.bytes).then(function () {
            var shift = {}; shift[f.path] = { remap: made.remap };
            return api("finish-edit", { title: P.title, storage: plan.storage, replace: plan.replace, files: [{ path: f.path }], shift: shift });
          });
        }).then(function (r) {
          if (r.kept.length) throw new Error("the new file didn't arrive, so nothing was changed. Try again.");
          done("Saved the pages of " + job.name + "." + (r.annotations ? " Players' annotations moved with them (" + r.annotations + " record" + (r.annotations !== 1 ? "s" : "") + ")." : ""));
          return new Promise(function () {});
        });
    }), "Saving…", "Making the new pages of " + job.name + ".").catch(function (e) {
      $("pg-problem").textContent = "Not saved: " + e.message;
      $("pages-dialog").showModal();
    });
  });

  var pending = null;
  $("pick").addEventListener("change", function () {
    var file = this.files[0], job = pending;
    this.value = "";
    if (!file || !job) return;
    file.arrayBuffer().then(function (buf) {
      var bytes = new Uint8Array(buf);
      var head = String.fromCharCode.apply(null, bytes.subarray(0, 5));
      if (head !== "%PDF-") { alert(file.name + " isn't a PDF."); return; }
      ask(job, file, bytes);
    });
  });

  document.addEventListener("click", function (ev) {
    var b = ev.target.closest("button[data-act]");
    if (!b) return;
    var act = b.getAttribute("data-act");
    if (act === "pages") { openPages(b.getAttribute("data-folder"), b.getAttribute("data-path"), b.getAttribute("data-name"), b.getAttribute("data-part")); return; }
    if (act === "rename-file") { openRename(b); return; }
    if (act === "tilt") { openTilt(b.getAttribute("data-folder"), b.getAttribute("data-path"), b.getAttribute("data-name"), b.getAttribute("data-part")); return; }
    if (act === "crop") { openCrop(b.getAttribute("data-folder"), b.getAttribute("data-path"), b.getAttribute("data-name"), b.getAttribute("data-part")); return; }
    if (act === "delete") {
      var name = b.getAttribute("data-name");
      if (!confirm("Delete " + name + "? Setlists stop using it" +
                   " (players' annotations on it stay in Dropbox, in case it comes back with the same name).\n\nDropbox keeps deleted files for a while.")) return;
      $("status").textContent = "Deleting…";
      window.bmmBusy(api("delete-file", { title: P.title, path: b.getAttribute("data-path") })
        .then(function () { done("Deleted " + name + "."); return new Promise(function () {}); }))
        .catch(function (e) { $("status").textContent = "Not deleted: " + e.message; });
      return;
    }
    pending = { folder: b.getAttribute("data-folder"), path: act === "replace" ? b.getAttribute("data-path") : null,
                name: b.getAttribute("data-name"), part: b.getAttribute("data-part") || "",
                labels: JSON.parse(b.getAttribute("data-labels") || "[]"), label: b.getAttribute("data-part") || "" };
    $("pick").click();
  });
})();
