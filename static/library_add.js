/* Band Music Manager: "Add a piece" (Manage music, its lead or the admin).

Everything happens in this browser: the PDFs (one for the whole band, one per section, one per
part, in any mix) are read with pdf.js (their own text first, OCR with tesseract.js only for
scanned pages), split into parts by the part names found at the top of each page (each PDF starts
a new part; a PDF whose pages don't say which part they are uses its file name), cropped, turned
and (if wanted) put two pages side by side, then each part's file is made with pdf-lib and sent
straight to Dropbox through a one-off upload link from the website (api/prepare). If the browser
can't reach Dropbox's link, the website takes the file instead (api/upload). The music stays as
it is in the PDF (no pictures made of it), so files stay small and sharp. Parts are shown one at
a time (View previous / next part, and a list of every part to jump to).

State:
  files[f]  = { name, bytes, doc (pdf.js), src (pdf-lib, loaded when saving) }
  pages[i]  = { f: which PDF, src: page number in it (0-based), rot: extra turn (0/90/180/270),
                tilt: a fine turn after that (degrees clockwise, ±5, Straighten…; the page grows to fit),
                crop: {l, t, r, b} as fractions of the turned (and straightened) page, text, deleted }
  parts[]   = { id, pages: [page indexes], joins: [bool: page k+1 sits beside page k],
                kind: "part" (goes in folders) | "new" (goes in a new part folder, newFolder) |
                      "download" (built and downloaded, not saved) | "skip",
                folders: ["02", ...], newFolder: "14", label: part name in the file name,
                conf: "sure" | "check" | "file" (from the file name) | "none", read: text the guess
                came from, fromName: the file name it came from, suggest: a name for a new part
                when the page says what it is but no folder matches (e.g. "Full Score") }
  cur       = the part on show
A score is just another part: if the Parts sheet has a score row, score pages match it. Several
parts may go in one folder (percussion) as long as their part names, and so file names, differ.
*/
(function () {
  "use strict";
  pdfjsLib.GlobalWorkerOptions.workerSrc = LIB.worker;
  var $ = function (id) { return document.getElementById(id); };
  var el = function (tag, attrs, kids) {
    var e = document.createElement(tag);
    Object.keys(attrs || {}).forEach(function (k) {
      if (k === "text") e.textContent = attrs[k];
      else if (k === "html") e.innerHTML = attrs[k];
      else if (k.slice(0, 2) === "on") e.addEventListener(k.slice(2), attrs[k]);
      else if (attrs[k] !== undefined && attrs[k] !== null && attrs[k] !== false) e.setAttribute(k, attrs[k] === true ? "" : attrs[k]);
    });
    (kids || []).forEach(function (c) { if (c) e.appendChild(typeof c === "string" ? document.createTextNode(c) : c); });
    return e;
  };

  var S = { info: null, files: [], pages: [], parts: [], cur: 0, dupes: {}, nextId: 1, thumbs: {},
            existing: {} };   // editing a piece (LIB.piece): {folder: [its files there]}
  var EDIT = !!LIB.piece;

  // ---------------------------------------------------------------- website
  function api(what, body) {
    return fetch(LIB.api + what, body === undefined ? { credentials: "same-origin" } : {
      method: "POST", credentials: "same-origin", headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body)
    }).then(function (r) {
      return r.json().catch(function () { return { ok: false, error: "The website answered " + r.status }; })
        .then(function (d) { if (!r.ok || d.ok === false) throw new Error(d.error || ("Error " + r.status)); return d; });
    });
  }

  // ---------------------------------------------------------------- part names
  var ORD = { first: "1st", second: "2nd", third: "3rd", fourth: "4th", one: "1", two: "2", three: "3", four: "4",
              i: "1", ii: "2", iii: "3", iv: "4" };
  var ALIAS = { cnt: "cornet", cor: "cornet", cornets: "cornet", rep: "repiano", ripieno: "repiano",
                flugelhorn: "flugel", flugelhorns: "flugel", flg: "flugel", hn: "horn", horns: "horn",
                bar: "baritone", bari: "baritone", baritones: "baritone", euph: "euphonium",
                euphoniums: "euphonium", tbn: "trombone", trb: "trombone", trbn: "trombone",
                trombones: "trombone", tba: "tuba", tubas: "tuba", basses: "bass", perc: "percussion",
                timps: "timpani", timp: "timpani", drums: "drum", sop: "soprano", tpt: "trumpet",
                trumpets: "trumpet", trompete: "trumpet", glock: "glockenspiel", xylo: "xylophone" };
  var SKIP = { in: 1, and: 1, the: 1, of: 1, for: 1, part: 1, a5: 1, a4: 1, a3: 1 };
  function norm(s) {
    return String(s || "").toLowerCase()
      .replace(/♭/g, "b").replace(/♯/g, "#")
      .replace(/\b([a-g])\s*-?\s*flat\b/g, "$1b").replace(/\b([a-g])\s*b\b/g, "$1b")
      .replace(/[^a-z0-9#&]+/g, " ").replace(/\s+/g, " ").trim();
  }
  function tokens(s) {
    return norm(s).split(" ").filter(Boolean).map(function (w) {
      w = ORD[w] || ALIAS[w] || w;
      return w;
    }).filter(function (w) { return !SKIP[w]; });
  }
  // How well some text names a part: 0..1 (every word of the part name found = 1). Numbers
  // (1st, 2nd, II…) must agree when both have one.
  function matchScore(text, partName) {
    var have = tokens(text), want = tokens(partName);
    if (!want.length || !have.length) return 0;
    var set = {}; have.forEach(function (w) { set[w] = 1; });
    var hit = 0, numClash = false;
    want.forEach(function (w) {
      if (set[w]) hit++;
      else if (/^\d/.test(w)) { if (have.some(function (h) { return /^\d/.test(h); })) numClash = true; }
    });
    if (numClash) return 0;
    return hit / want.length;
  }
  function guessParts(text) {
    // -> { folders: [...], conf, kind, suggest }
    var t = norm(text);
    var best = 0, hits = [];
    S.info.parts.forEach(function (p) {
      var sc = matchScore(text, p.name);
      if (sc > best + 0.001) { best = sc; hits = [p.folder]; }
      else if (sc > 0 && Math.abs(sc - best) <= 0.001) hits.push(p.folder);
    });
    if (best < 0.5) {
      // no part folder matches; a score (or other named page) still starts its own part
      var sc = /\bfull score\b/.test(t) ? "Full Score" : /\bconductor s? score\b/.test(t) ? "Conductor's Score" :
               (/\bscore\b/.test(t) && !/\bpart\b/.test(t)) ? "Score" : "";
      return { kind: "part", folders: [], conf: "none", suggest: sc };
    }
    // a shared part ("2nd & 3rd Cornet") goes in each folder it names, unless a folder already
    // includes another one of them ("Also include in builds" on the Parts sheet)
    if (hits.length > 1 && !/&| and |\//.test(" " + t + " ")) hits = hits.slice(0, 1);
    hits = hits.filter(function (f) {
      var p = partOf(f);
      return !(p.include || []).some(function (inc) { return hits.indexOf(inc) >= 0; });
    });
    return { kind: "part", folders: hits, conf: best >= 0.999 ? "sure" : "check" };
  }
  function partOf(folder) {
    for (var i = 0; i < S.info.parts.length; i++) if (S.info.parts[i].folder === folder) return S.info.parts[i];
    return { folder: folder, name: folder, include: [] };
  }

  // ---------------------------------------------------------------- reading the PDFs
  var ocrWorker = null;
  function loadScript(src) {
    return new Promise(function (ok, fail) {
      var s = document.createElement("script"); s.src = src; s.onload = ok; s.onerror = function () { fail(new Error("Couldn't load " + src)); };
      document.head.appendChild(s);
    });
  }
  function ocr(canvas) {
    var ready = ocrWorker ? Promise.resolve(ocrWorker) : (window.Tesseract ? Promise.resolve() : loadScript(LIB.ocr))
      .then(function () { return ocrWorker || Tesseract.createWorker("eng"); })
      .then(function (w) { ocrWorker = w; return w; });
    return ready.then(function (w) { return w.recognize(canvas); }).then(function (r) { return r.data.text || ""; })
      .catch(function (e) { console.warn("OCR failed", e); return ""; });
  }

  function pageCanvas(f, pg, width, rotExtra, tilt) {
    // Render page pg of PDF f (turned by its own rotation + rotExtra, then straightened by tilt
    // degrees, growing to fit) at about `width` px wide (before straightening).
    return S.files[f].doc.getPage(pg + 1).then(function (page) {
      var rot = (page.rotate + (rotExtra || 0)) % 360;
      var vp1 = page.getViewport({ scale: 1, rotation: rot });
      var vp = page.getViewport({ scale: width / vp1.width, rotation: rot });
      var c = document.createElement("canvas");
      c.width = Math.round(vp.width); c.height = Math.round(vp.height);
      var ctx = c.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
      return page.render({ canvasContext: ctx, viewport: vp }).promise.then(function () {
        return tilt ? BmmTilt.tiltCanvas(c, tilt) : c;
      });
    });
  }

  // The text near the top of a page (where the part name is) and how the text runs.
  function topText(f, pg) {
    return S.files[f].doc.getPage(pg + 1).then(function (page) {
      return page.getTextContent().then(function (tc) {
        var vp = page.getViewport({ scale: 1, rotation: page.rotate });
        var all = "", top = [], angles = {};
        tc.items.forEach(function (it) {
          if (!it.str || !it.str.trim()) return;
          all += it.str + " ";
          var a = Math.round(Math.atan2(it.transform[1], it.transform[0]) * 180 / Math.PI / 90) * 90;
          angles[a] = (angles[a] || 0) + it.str.length;
          var p = vp.convertToViewportPoint(it.transform[4], it.transform[5]);
          top.push({ x: p[0] / vp.width, y: p[1] / vp.height, s: it.str,
                     size: Math.hypot(it.transform[2], it.transform[3]) });
        });
        var mainAngle = 0, most = 0;
        Object.keys(angles).forEach(function (a) { if (angles[a] > most) { most = angles[a]; mainAngle = +a; } });
        // the turn (clockwise) that makes the text read left to right as shown
        var turn = (((mainAngle - page.rotate) % 360) + 360) % 360;
        return { chars: all.replace(/\s/g, "").length, items: top, turn: turn, w: vp.width, h: vp.height };
      });
    });
  }

  function autoCrop(f, pg, rot, tilt) {
    return pageCanvas(f, pg, 360, rot, tilt).then(function (c) {
      var w = c.width, h = c.height, d = c.getContext("2d").getImageData(0, 0, w, h).data;
      var rows = new Array(h).fill(0), cols = new Array(w).fill(0);
      for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) {
        var k = (y * w + x) * 4;
        if (d[k] * 0.3 + d[k + 1] * 0.59 + d[k + 2] * 0.11 < 170) { rows[y]++; cols[x]++; }
      }
      var minR = Math.max(1, w * 0.004), minC = Math.max(1, h * 0.004);
      var t = 0, b = h - 1, l = 0, r = w - 1;
      while (t < h && rows[t] < minR) t++;
      while (b > t && rows[b] < minR) b--;
      while (l < w && cols[l] < minC) l++;
      while (r > l && cols[r] < minC) r--;
      if (t >= b || l >= r) return { l: 0, t: 0, r: 1, b: 1 };
      var m = 0.012;
      return { l: Math.max(0, l / w - m), t: Math.max(0, t / h - m), r: Math.min(1, (r + 1) / w + m), b: Math.min(1, (b + 1) / h + m) };
    });
  }

  // File names: "Abide With Me - 2nd Cornet.pdf" -> stem "Abide With Me - 2nd Cornet"
  function stem(name) { return String(name || "").replace(/\.pdf$/i, "").replace(/[_]+/g, " ").replace(/\s+/g, " ").trim(); }
  // What several file names start with (most likely the piece's name), cut at a word.
  function commonStart(names) {
    if (names.length < 2) return "";
    var a = names[0];
    names.forEach(function (n) { var k = 0; while (k < a.length && k < n.length && a[k].toLowerCase() === n[k].toLowerCase()) k++; a = a.slice(0, k); });
    if (names.some(function (n) { return n.length > a.length && /[a-z0-9]/i.test(n.charAt(a.length)) && /[a-z0-9]$/i.test(a); })) a = a.replace(/[a-z0-9]+$/i, "");
    return a.replace(/[\s\-–—_(,.]+$/, "").trim();
  }
  // The part of a file name that may name the part: without the piece's name at the start.
  function partFromName(name, prefix) {
    var s = stem(name), cut = [prefix, $("title").value.trim()].filter(Boolean);
    for (var i = 0; i < cut.length; i++) {
      if (s.toLowerCase().indexOf(cut[i].toLowerCase()) === 0) { s = s.slice(cut[i].length); break; }
    }
    return s.replace(/^[\s\-–—_(,.]+/, "").replace(/\)$/, "").trim();
  }

  // Read one or more PDFs (in the order chosen) and add their pages as parts. Each PDF starts a
  // new part; within a PDF a page starts a new part when the name at its top changes. A PDF
  // whose pages don't say which part they are uses its file name, if that names a part.
  function readFiles(list) {
    var files = Array.prototype.slice.call(list).filter(function (f) { return /\.pdf$/i.test(f.name) || f.type === "application/pdf"; });
    if (!files.length) { alert("Choose PDF files."); return Promise.resolve(); }
    var first = !S.files.length;
    $("reading").classList.remove("hidden");
    if (!first) { $("more-reading").classList.remove("hidden"); }
    var setP = function (t, frac) {
      ["reading-text", "more-reading-text"].forEach(function (id) { $(id).textContent = t; });
      ["reading-bar", "more-reading-bar"].forEach(function (id) { $(id).style.width = Math.round(frac * 100) + "%"; });
    };
    var batch = [];   // per file: {f, pages: [page indexes], guesses: [...]}
    var chain = Promise.resolve();
    files.forEach(function (file, n) {
      chain = chain.then(function () {
        var tag = files.length > 1 ? " (" + (n + 1) + " of " + files.length + ")" : "";
        setP("Opening " + file.name + tag + "…", n / files.length);
        return file.arrayBuffer().then(function (buf) {
          var bytes = new Uint8Array(buf);
          return pdfjsLib.getDocument({ data: bytes.slice(), isEvalSupported: false }).promise.then(function (doc) {
            var f = S.files.length;
            S.files.push({ name: file.name, bytes: bytes, doc: doc, src: null });
            var item = { f: f, pages: [], texts: [] };
            batch.push(item);
            var pc = Promise.resolve();
            for (var i = 0; i < doc.numPages; i++) (function (i) {
              pc = pc.then(function () {
                var frac = (n + i / doc.numPages) / files.length;
                setP("Reading " + file.name + tag + ": page " + (i + 1) + " of " + doc.numPages + "…", 0.02 + 0.96 * frac);
                return readPage(f, i, setP, frac, file.name + tag).then(function (pi) { item.pages.push(pi); });
              });
            })(i);
            return pc;
          });
        }).catch(function (e) { throw new Error(file.name + ": " + e.message); });
      });
    });
    return chain.then(function () {
      setP("Done", 1);
      var prefix = commonStart(files.map(function (f) { return stem(f.name); }));
      if (first) suggestTitle(prefix, files);
      var added = [];
      batch.forEach(function (item) {
        var fromName = guessParts(partFromName(S.files[item.f].name, prefix));
        if (fromName.conf !== "none") fromName.conf = "file";
        else if (!fromName.suggest) fromName = null;
        added = added.concat(buildParts(item.pages, fromName));
      });
      S.parts = S.parts.concat(added);
      $("more-reading").classList.add("hidden");
      showStep(2);
      if (first || !added.length) render(); else go(S.parts.indexOf(added[0]));
    });
  }

  function readPage(f, i, setP, frac, label) {
    return topText(f, i).then(function (tt) {
      var hasText = tt.chars > 5;
      var rot = hasText ? tt.turn : 0;   // text running sideways: turn it upright
      if (hasText && !S.bigText) {
        // the biggest words on the first page with text: most likely the piece's title
        var big = tt.items.slice().sort(function (a, b) { return b.size - a.size; });
        if (big.length) {
          var size = big[0].size;
          S.bigText = big.filter(function (it) { return it.size > size * 0.9; })
            .sort(function (a, b) { return a.y - b.y || a.x - b.x; }).map(function (it) { return it.s.trim(); }).join(" ").trim();
        }
      }
      var pageInfo = { f: f, src: i, rot: rot, tilt: 0, crop: null, deleted: false, text: "", sz0: { w: tt.w, h: tt.h } };
      var pi = S.pages.push(pageInfo) - 1;
      var getText;
      if (hasText) {
        // the text in the top third of the (upright) page; sideways pages: use all of it
        var top = tt.turn === 0 ? tt.items.filter(function (it) { return it.y < 0.33; }) : tt.items;
        getText = Promise.resolve(top.map(function (it) { return it.s; }).join(" "));
      } else {
        setP("Reading " + label + ": page " + (i + 1) + " (scanned: OCR)…", 0.02 + 0.96 * frac);
        getText = pageCanvas(f, i, 1400, rot).then(function (c) {
          var cut = document.createElement("canvas");
          cut.width = c.width; cut.height = Math.round(c.height * 0.3);
          cut.getContext("2d").drawImage(c, 0, 0);
          return ocr(cut);
        });
      }
      return getText.then(function (text) {
        pageInfo.text = text;
        return autoCrop(f, i, rot).then(function (cr) { pageInfo.crop = cr; return pi; });
      });
    });
  }

  function suggestTitle(prefix, files) {
    if (EDIT) { $("title").value = LIB.piece; return; }
    if ($("title").value.trim()) return;
    var t;
    if (prefix && prefix.length >= 3) t = prefix;
    else if (S.bigText && S.bigText.length <= 80) t = S.bigText.replace(/\s+/g, " ");
    else t = stem(files[0].name).replace(/\b(full set|parts?|complete|all parts|set)\b/ig, "").replace(/\s+-\s*$/, "").replace(/\s+/g, " ").trim();
    $("title").value = t;
    checkTitle();
  }

  // One PDF's pages -> parts: a page whose part guess differs from the one before starts a new
  // part; a page with nothing readable carries on the part before it (or, first in its PDF,
  // takes the part the file name suggests).
  function buildParts(pis, fromName) {
    var out = [], cur = null;
    pis.forEach(function (pi) {
      var g = guessParts(S.pages[pi].text), same;
      if (g.conf === "none" && !g.suggest && fromName && (!cur || cur.conf === "file")) g = fromName;
      if (!cur) same = false;
      else if (g.suggest) same = !cur.folders.length && cur.suggest === g.suggest;   // e.g. score pages
      // a page no part matches carries on the part before, unless it shows the piece's title
      // at the top (first page of a part this ensemble hasn't got, e.g. percussion)
      else if (g.conf === "none") same = !titleOn(S.pages[pi].text);
      else same = cur.kind === "part" && g.folders.join() === cur.folders.join();
      if (!same) {
        cur = newPart(g.kind, g.folders, g.conf, g === fromName ? "" : S.pages[pi].text, g.suggest);
        if (g === fromName) cur.fromName = S.files[S.pages[pi].f].name;
        out.push(cur);
      }
      cur.pages.push(pi);
    });
    out.forEach(function (p) { setMerge(p, p.kind === "part" && p.pages.length > 1); });
    return out;
  }
  function titleOn(text) {
    var t = norm(S.bigText || "");
    return t.length >= 3 && norm(text).indexOf(t) >= 0;
  }
  function newPart(kind, folders, conf, read, suggest) {
    var p = { id: S.nextId++, pages: [], joins: [], kind: kind || "part", folders: (folders || []).slice(),
              label: "", conf: conf || "none", read: (read || "").replace(/\s+/g, " ").trim().slice(0, 90),
              suggest: suggest || "", newFolder: "" };
    p.label = folders && folders.length ? partOf(folders[0]).name : "";
    return p;
  }
  function setMerge(p, on) {
    p.joins = [];
    for (var k = 0; k < p.pages.length - 1; k++) p.joins.push(on && k % 2 === 0);
  }
  // Sheets of a part: [[page], [page, page], ...] (at most two side by side)
  function sheets(p) {
    var out = [], k = 0;
    while (k < p.pages.length) {
      if (p.joins[k] && k + 1 < p.pages.length) { out.push([p.pages[k], p.pages[k + 1]]); k += 2; }
      else { out.push([p.pages[k]]); k += 1; }
    }
    return out;
  }

  // ---------------------------------------------------------------- the screen
  function showStep(n) {
    [1, 2, 3].forEach(function (k) { $("step" + k).classList.toggle("hidden", k !== n); });
    Array.prototype.forEach.call(document.querySelectorAll("#steps li"), function (li) {
      if (+li.getAttribute("data-step") === n) li.setAttribute("aria-current", "step"); else li.removeAttribute("aria-current");
    });
  }

  // ------------------------------------------------ page pictures (sharp at the size they're shown)
  // A page's picture is drawn at the width it's shown at times the screen's pixel ratio, rounded up
  // to a step, and kept (S.thumbs: "f/src/rot/px" -> Promise {url, w, h}); a kept picture at least as
  // wide is used instead of drawing again. Crops don't change the picture: the crop is a box on top.
  function ratio() { return Math.min(window.devicePixelRatio || 1, 2.5); }
  function pageImage(pi, cssW) {
    var pg = S.pages[pi], base = pg.f + "/" + pg.src + "/" + pg.rot + "/" + (pg.tilt || 0) + "/";
    var px = Math.min(2400, Math.ceil(cssW * ratio() / 160) * 160), best = 0;
    Object.keys(S.thumbs).forEach(function (k) {
      if (k.indexOf(base) !== 0) return;
      var w = +k.slice(base.length);
      if (w >= px && (!best || w < best)) best = w;
    });
    var key = base + (best || px);
    if (!S.thumbs[key]) S.thumbs[key] = pageCanvas(pg.f, pg.src, px, pg.rot, pg.tilt).then(function (c) {
      return new Promise(function (ok) {
        c.toBlob(function (b) { ok({ url: URL.createObjectURL(b), w: c.width, h: c.height }); }, "image/png");
      });
    });
    return S.thumbs[key];
  }
  // The page's shown size in points (turned as it will be), known from reading it, so pictures
  // keep their shape before they're drawn and the page doesn't jump about.
  function shownSize(pi) {
    var pg = S.pages[pi], s = pg.sz0 || { w: 595, h: 842 };
    var z = pg.rot % 180 ? { w: s.h, h: s.w } : { w: s.w, h: s.h };
    return pg.tilt ? BmmTilt.grown(z.w, z.h, pg.tilt) : z;
  }
  function pageSize(pi) { return Promise.resolve(shownSize(pi)); }
  // Draw a picture only when it comes near the screen (a band PDF can have 60 pages).
  function whenNear(node, fn) {
    if (!("IntersectionObserver" in window)) { fn(); return; }
    var io = new IntersectionObserver(function (es) {
      if (es.some(function (e) { return e.isIntersecting; })) { io.disconnect(); fn(); }
    }, { rootMargin: "800px 0px" });
    io.observe(node);
  }
  function cropSpan(pg) {
    var one = function (cr, cls) {
      return el("span", { class: "add-crop" + (cls || ""), style: "left:" + cr.l * 100 + "%;top:" + cr.t * 100 + "%;width:" +
        (cr.r - cr.l) * 100 + "%;height:" + (cr.b - cr.t) * 100 + "%" });
    };
    if (pg.split) {
      // two boxes: dashed outlines over a light shade (two box-shadows would each darken the other)
      var f = document.createDocumentFragment();
      f.appendChild(one(pg.split.L, " add-crop-split")); f.appendChild(one(pg.split.R, " add-crop-split"));
      return f;
    }
    return one(pg.crop || { l: 0, t: 0, r: 1, b: 1 });
  }
  // A page picture with its crop box. o.width = shown width (px); o.onclick makes it a button
  // (opens the large view); o.cls extra classes.
  function thumb(pi, o) {
    o = o || {};
    var pg = S.pages[pi];
    var label = "Page " + (pg.src + 1) + (S.files.length > 1 ? " of " + S.files[pg.f].name : "");
    var box = o.onclick ? el("button", { type: "button", class: "add-thumb " + (o.cls || ""), title: "See this page large",
                                         "aria-label": label + ": see it large", onclick: o.onclick })
                        : el("div", { class: "add-thumb " + (o.cls || "") });
    var sz = shownSize(pi);
    if (o.width) box.style.width = o.width + "px";
    box.style.aspectRatio = o.aspect || (sz.w + " / " + sz.h);
    whenNear(box, function () {
      pageImage(pi, o.width || 240).then(function (im) {
        box.appendChild(el("img", { src: im.url, alt: label }));
        box.appendChild(cropSpan(pg));
      });
    });
    return box;
  }
  // The top of a page, enlarged to the full width: where the part name is.
  function topZoom(pi, width, onclick) {
    var pg = S.pages[pi], cr = pg.crop || { l: 0, t: 0, r: 1, b: 1 };
    var outer = el("button", { type: "button", class: "add-zoom", title: "See this page large",
                               "aria-label": "Top of the first page, enlarged: see the whole page large", onclick: onclick });
    var inner = el("div", { class: "add-zoom-page" });
    outer.appendChild(inner);
    var sz = shownSize(pi);
    var frac = sz.w > sz.h ? 0.3 : 0.2;
    var startAt = Math.max(0, Math.min(1 - frac, cr.t - 0.01));
    outer.style.aspectRatio = sz.w + " / " + (sz.h * frac);
    inner.style.top = -(startAt / frac * 100) + "%";
    whenNear(outer, function () {
      pageImage(pi, width).then(function (im) {
        inner.appendChild(el("img", { src: im.url, alt: "" }));
        inner.appendChild(cropSpan(pg));
      });
    });
    return outer;
  }

  function partOptions(selected) {
    var opts = [el("option", { value: "", text: "Choose a part…", selected: !selected })];
    S.info.parts.forEach(function (p) {
      opts.push(el("option", { value: p.folder, text: p.folder + " " + p.name, selected: p.folder === selected }));
    });
    return opts;
  }

  function render() {
    S.parts = S.parts.filter(function (p) { return p.pages.length > 0; });
    S.cur = Math.max(0, Math.min(S.cur || 0, S.parts.length - 1));
    S.dupes = dupNames();
    renderNav();
    var box = $("parts"), y = window.scrollY;
    box.innerHTML = "";
    // every part as its own box; between two boxes, a way to join them
    S.parts.forEach(function (p, k) {
      if (k > 0) box.appendChild(el("div", { class: "add-join" }, [
        el("button", { type: "button", class: "quiet small", text: "⤒ Join part " + (k + 1) + " with part " + k,
          title: "These pages belong to the part above: make them one file", onclick: function () { joinUp(k); } })]));
      box.appendChild(partCard(p, k));
    });
    if (!S.parts.length) box.appendChild(el("p", { class: "panel", text: "Every page has been deleted. Put some back from Deleted pages below, or add another PDF." }));
    window.scrollTo(0, y);
    // deleted pages
    var bin = S.pages.map(function (pg, i) { return pg.deleted ? i : -1; }).filter(function (i) { return i >= 0; });
    $("bin").classList.toggle("hidden", !bin.length);
    var bp = $("bin-pages"); bp.innerHTML = "";
    bin.forEach(function (pi) {
      bp.appendChild(el("div", { class: "add-page" }, [thumb(pi, { width: 90 }), el("span", { class: "small muted", text: pageName(pi) }),
        el("button", { type: "button", class: "quiet small", text: "Put back", onclick: function () { restorePage(pi); } })]));
    });
    updateSummary();
    if ($("view-dialog").open) drawView();
  }

  // ------------------------------------------------ the list of parts: jump to one
  function go(i) {
    S.cur = Math.max(0, Math.min(i, S.parts.length - 1));
    render();
    var card = document.querySelector('.add-part[data-n="' + S.cur + '"]');
    if (card) card.scrollIntoView({ block: "start", behavior: "smooth" });
  }
  function partState(p) {
    if (p.kind === "skip") return "skip";
    if ((p.kind === "part" && !p.folders.filter(Boolean).length) || (p.kind === "new" && newFolderProblem(p)) || S.dupes[p.id]) return "needs";
    if (p.kind === "part" && p.conf === "check") return "check";
    return "ok";
  }
  function shortName(p) {
    if (p.kind === "skip") return "Left out";
    if (p.kind === "download") return "⤓ " + (p.label.trim() || "Download");
    if (p.kind === "new") return "New " + (normFolder(p.newFolder) || "?") + " " + (p.label.trim() || "");
    var fs = p.folders.filter(Boolean);
    if (!fs.length) return p.suggest ? p.suggest + "?" : "Choose a part";
    return fs.join(" + ") + " " + (p.label.trim() || partOf(fs[0]).name);
  }
  function renderNav() {
    var top = $("nav-top"), bottom = $("nav-bottom");
    top.innerHTML = ""; bottom.innerHTML = "";
    if (!S.parts.length) return;
    top.appendChild(el("p", { class: "small add-chips-label", text: S.parts.length + " part" + (S.parts.length !== 1 ? "s" : "") +
      ", each in its own box below (one box = one file). Click a part to go to it; click a page to see it large." }));
    var chips = el("div", { class: "add-chips", role: "list", "aria-label": "Every part" });
    S.parts.forEach(function (p, k) {
      var st = partState(p);
      chips.appendChild(el("button", { type: "button", role: "listitem", class: "add-chip " + st, title: (st === "needs" ? "Needs choosing: " : st === "check" ? "Best guess: " : "") + shortName(p),
        onclick: function () { go(k); } }, [el("span", { class: "n", text: String(k + 1) }), " " + shortName(p) + (st === "needs" ? " ⚠" : "")]));
    });
    top.appendChild(chips);
  }

  // Where a part's pages came from: "Brass.pdf pages 4–6" (several PDFs) or "PDF pages 4–6".
  function pageName(pi) {
    var pg = S.pages[pi];
    if (S.files.length < 2) return "PDF page " + (pg.src + 1);
    var s = stem(S.files[pg.f].name);
    return (s.length > 22 ? s.slice(0, 20) + "…" : s) + " · p. " + (pg.src + 1);
  }
  function pagesFrom(p) {
    var runs = [];
    p.pages.forEach(function (pi) {
      var pg = S.pages[pi], r = runs[runs.length - 1];
      if (r && r.f === pg.f && pg.src === r.b + 1) r.b = pg.src; else runs.push({ f: pg.f, a: pg.src, b: pg.src });
    });
    return runs.map(function (r) {
      var pages = r.a === r.b ? "page " + (r.a + 1) : "pages " + (r.a + 1) + "–" + (r.b + 1);
      return S.files.length > 1 ? S.files[r.f].name + ", " + pages : "PDF " + pages;
    }).join("; ");
  }

  // Two parts that would save a file with the same name in the same folder (two percussion parts
  // both called "Percussion", say): each needs its own part name.
  function dupNames() {
    var seen = {}, out = {};
    S.parts.forEach(function (p) {
      var targets = p.kind === "part" ? p.folders.filter(Boolean) : p.kind === "new" ? [normFolder(p.newFolder)] : [];
      targets.forEach(function (f) {
        var key = f.toLowerCase() + "|" + (p.label.trim() || partOf(f).name).toLowerCase();
        if (seen[key] && seen[key] !== p) {
          var msg = "Part " + (S.parts.indexOf(seen[key]) + 1) + " is also saved as “" + fileName(p, f) + "” in folder " + f +
            ". Two parts can share a folder (percussion, say), but each needs its own part name: change one, e.g. Snare Drum and Bass Drum.";
          out[p.id] = out[p.id] || msg;
          out[seen[key].id] = out[seen[key].id] || "Part " + (S.parts.indexOf(p) + 1) + " would have the same file name in folder " + f + ": give one of them another part name.";
        } else seen[key] = p;
      });
    });
    return out;
  }

  function confTag(p) {
    if (p.kind === "skip") return el("span", { class: "tag", text: "Left out" });
    if (p.kind === "new") return el("span", { class: "tag", text: "New part folder" });
    if (p.kind === "download") return el("span", { class: "tag", text: "Download only" });
    if (p.conf === "sure") return el("span", { class: "tag ok", text: "Read from the page" });
    if (p.conf === "file") return el("span", { class: "tag ok", text: "From the file name" });
    if (p.conf === "checked") return el("span", { class: "tag ok", text: "Checked by you" });
    if (p.conf === "check") return el("span", { class: "tag warn", text: "Best guess: please check" });
    return el("span", { class: "tag warn", text: p.folders.length ? "Chosen by you" : "Couldn't tell: choose a part" });
  }

  function partCard(p, idx) {
    var st = partState(p);
    var id = p.id;
    var card = el("section", { class: "panel add-part" + (st === "needs" ? " needs" : "") + (p.kind === "skip" ? " dim2" : ""),
                               "data-n": String(idx), "aria-label": "Part " + (idx + 1) });
    var top = el("div", { class: "add-part-top" }, [
      el("h2", { class: "add-part-n", text: "Part " + (idx + 1) }), confTag(p),
      el("span", { class: "small muted", text: "From " + pagesFrom(p) })]);
    var right = el("span", { class: "add-part-acts" });
    if (st === "check") {
      // a best guess the person can confirm in one go, then on to the next part to look at
      right.appendChild(el("button", { type: "button", class: "small add-ok", onclick: function () { confirmPart(idx); }, text: "✓ Looks right" }));
    }
    right.appendChild(el("button", { type: "button", class: "quiet small", text: "Preview the file", onclick: function () { preview(p); } }));
    top.appendChild(right);
    card.appendChild(top);
    var set = el("div", { class: "add-part-set" });
    var body = el("div", { class: "add-part-body" }, [set]);
    card.appendChild(body);

    // what it is
    var kindSel = el("select", { id: "kind-" + id, onchange: function () {
      p.kind = kindSel.value;
      if (p.kind !== "part") p.folders = [];
      if (p.kind === "new" && !p.newFolder) p.newFolder = nextFree(p);
      if ((p.kind === "new" || p.kind === "download") && !p.label) p.label = p.suggest || "";
      p.conf = "none"; render();
    } }, [el("option", { value: "part", text: "One of the ensemble's parts", selected: p.kind === "part" }),
          el("option", { value: "new", text: "A new part (makes a new part folder)", selected: p.kind === "new" }),
          el("option", { value: "download", text: "Download it to this computer only", selected: p.kind === "download" }),
          el("option", { value: "skip", text: "Leave these pages out", selected: p.kind === "skip" })]);
    set.appendChild(el("div", { class: "field" }, [el("label", { for: "kind-" + id, text: "These pages are" }), kindSel]));
    if (p.fromName) set.appendChild(el("p", { class: "hint", text: "The pages don't say which part they are; the file name, “" + p.fromName + "”, does." }));

    if (p.kind === "part" && !p.folders.length) {
      set.appendChild(el("p", { class: "hint", text: "Not one of " + S.info.ensemble + "'s parts" +
        (p.suggest ? " (it looks like " + p.suggest + ")" : "") + "? Choose “A new part”, “Download it” or “Leave these pages out” above." }));
    }
    if (p.kind === "new") {
      var num = el("input", { type: "text", id: "newnum-" + id, value: p.newFolder, maxlength: "40", inputmode: "numeric", class: "add-num",
        onchange: function () { p.newFolder = num.value.trim(); render(); } });
      set.appendChild(el("div", { class: "field" }, [el("label", { for: "newnum-" + id, text: "New folder number" }), num]));
    }
    if (p.kind === "new" || p.kind === "download") {
      var nl = el("input", { type: "text", id: "plabel-" + id, value: p.label, maxlength: "80",
        oninput: function () { p.label = nl.value; updateNames(card, p); }, onchange: function () { render(); } });
      set.appendChild(el("div", { class: "field" }, [el("label", { for: "plabel-" + id, text: "Part name" }), nl]));
      set.appendChild(el("p", { class: "small add-names" }));
      updateNames(card, p);
    }
    if (p.kind === "part") {
      var folders = p.folders.length ? p.folders.slice() : [""];
      var fl = el("div", { class: "field add-folders" }, [el("label", { for: "folder-" + id + "-0", text: "Part folder" })]);
      folders.forEach(function (f, k) {
        var sel = el("select", { id: "folder-" + id + "-" + k, "aria-label": k ? "Also in folder" : null, onchange: function () {
          var v = sel.value;
          var list = p.folders.slice(); list[k] = v; p.folders = list.filter(function (x, i2) { return x && list.indexOf(x) === i2; });
          if (k === 0) p.label = v ? partOf(v).name : p.label;
          p.conf = p.conf === "sure" ? "sure" : "none";
          render();
        } }, partOptions(f));
        var row = el("div", { class: "add-folder" }, k ? [el("span", { class: "small", text: "and" }), sel] : [sel]);
        if (k) row.appendChild(el("button", { type: "button", class: "quiet small", "aria-label": "Not in this folder", text: "✕",
          onclick: function () { p.folders.splice(k, 1); render(); } }));
        fl.appendChild(row);
      });
      if (p.folders.length) fl.appendChild(el("button", { type: "button", class: "quiet small", text: "+ Also put this part in another folder",
        onclick: function () { p.folders.push(""); render(); } }));
      set.appendChild(fl);
      var lab = el("input", { type: "text", id: "plabel-" + id, value: p.label, maxlength: "80",
        oninput: function () { p.label = lab.value; updateNames(card, p); }, onchange: function () { render(); } });
      lab.title = "Several parts can share a folder (percussion: Snare Drum, Bass Drum…) when their part names differ.";
      set.appendChild(el("div", { class: "field" }, [el("label", { for: "plabel-" + id, text: "Part name in the file name" }), lab]));
      set.appendChild(el("p", { class: "small add-names" }));
      updateNames(card, p);
      if (EDIT) p.folders.filter(Boolean).forEach(function (f) { set.appendChild(replaceChoice(p, f)); });
    }
    if (S.dupes[p.id]) set.appendChild(el("p", { class: "note bad", text: S.dupes[p.id] }));

    var tools = el("div", { class: "add-part-tools" });
    if (p.pages.length > 1) {
      var mergeBox = el("input", { type: "checkbox", checked: p.joins.some(Boolean),
        onchange: function () { setMerge(p, mergeBox.checked); render(); } });
      tools.appendChild(el("label", { class: "check" }, [mergeBox, " Two pages side by side (1+2, 3+4…)"]));
    }
    var n = sheets(p).length;
    tools.appendChild(el("p", { class: "small muted", text: p.pages.length + " PDF page" + (p.pages.length !== 1 ? "s" : "") +
      " → " + n + " page" + (n !== 1 ? "s" : "") + " in the file" }));
    set.appendChild(tools);

    // pages: the top of the first page enlarged (the part name), then every page of this part;
    // a click on a page opens the large view; ✂ between two pages starts a new part there
    var pagesBox = el("div", { class: "add-part-pages" });
    body.appendChild(pagesBox);
    if (p.pages.length) {
      pagesBox.appendChild(el("p", { class: "small add-zoom-label" }, [el("b", { text: "Top of the first page, enlarged" }),
        " · check the part name"]));
      pagesBox.appendChild(topZoom(p.pages[0], Math.min(900, window.innerWidth), function () { openView(p, 0); }));
    }
    var strip = el("div", { class: "add-pages" });
    var small = window.innerWidth <= 760 ? 130 : 150;
    p.pages.forEach(function (pi, k) {
      strip.appendChild(el("div", { class: "add-page" }, [
        thumb(pi, { width: small, onclick: function () { openView(p, k); } }),
        el("span", { class: "small muted", text: pageName(pi) }), pageTools(p, k)]));
      if (k < p.pages.length - 1) {
        strip.appendChild(el("div", { class: "add-gap" }, [
          el("button", { type: "button", class: "quiet small" + (p.joins[k] ? " on" : ""), "aria-pressed": p.joins[k] ? "true" : "false",
            title: p.joins[k] ? "These two pages share one page in the file: click to keep them apart" : "Separate pages in the file: click to put them side by side",
            text: p.joins[k] ? "⇄ Side by side" : "Separate", onclick: function () { toggleJoin(p, k); } }),
          el("button", { type: "button", class: "quiet small", text: "✂ Split here",
            title: "Page " + (k + 2) + " onwards is a different part (a new box)", onclick: function () { splitAt(idx, k + 1); } })
        ]));
      }
    });
    pagesBox.appendChild(strip);
    return card;
  }

  // Crop… and a ⋯ menu (turn, move, delete) under each page
  function pageTools(p, k) {
    var pi = p.pages[k];
    var menu = el("details", { class: "add-menu" }, [
      el("summary", { class: "small", "aria-label": "More for this page", title: "Turn, straighten, move or delete this page", text: "⋯" }),
      el("div", { class: "add-menu-list" }, [
        el("button", { type: "button", text: "⟲ Turn left", onclick: function () { turn(pi, 270); } }),
        el("button", { type: "button", text: "⟳ Turn right", onclick: function () { turn(pi, 90); } }),
        el("button", { type: "button", text: "Straighten…", onclick: function () { straighten(p, k); } }),
        el("button", { type: "button", text: "◀ Move earlier", disabled: k === 0, onclick: function () { move(p, k, -1); } }),
        el("button", { type: "button", text: "Move later ▶", disabled: k === p.pages.length - 1, onclick: function () { move(p, k, 1); } }),
        el("button", { type: "button", class: "danger-text", text: "Delete this page", onclick: function () { deletePage(p, k); } })
      ])]);
    return el("div", { class: "add-tools" }, [
      el("button", { type: "button", class: "quiet small", text: "Crop…", onclick: function () { openCrop(p, pi); } }), menu]);
  }

  // "Looks right": the guess is confirmed; on to the next part still to look at (or the next one)
  function confirmPart(idx) {
    S.parts[idx].conf = "checked";
    var n = S.parts.length, next = -1;
    for (var j = idx + 1; j < n; j++) { var st = partState(S.parts[j]); if (st === "check" || st === "needs") { next = j; break; } }
    if (next < 0 && idx + 1 < n) next = idx + 1;
    if (next >= 0) go(next);
    else { render(); $("save").scrollIntoView({ block: "center" }); }
  }

  // Editing a piece: a folder that already has this piece's music asks whether the new pages
  // replace it (the default) or go beside it.
  function replaces(p, f) { return !p.beside || !p.beside[f]; }
  function replaceChoice(p, f) {
    var have = S.existing[f] || [];
    if (!have.length) return el("p", { class: "small muted", text: "Folder " + f + " has no music for this piece yet: this is added." });
    var names = have.map(function (x) { return x.name; }).join(", ");
    var name = "rep-" + p.id + "-" + f;
    var a = el("input", { type: "radio", name: name, checked: replaces(p, f), onchange: function () { p.beside = p.beside || {}; p.beside[f] = false; render(); } });
    var b = el("input", { type: "radio", name: name, checked: !replaces(p, f), onchange: function () { p.beside = p.beside || {}; p.beside[f] = true; render(); } });
    return el("fieldset", { class: "add-replace" }, [
      el("legend", { class: "small", text: "Folder " + f + " already has " + names }),
      el("label", { class: "check" }, [a, " Replace " + (have.length === 1 ? "it" : "them") + (have.length === 1 ? " (keeps its name, so players' annotations stay with it)" : "")]),
      el("label", { class: "check" }, [b, " Keep " + (have.length === 1 ? "it" : "them") + " and add this beside " + (have.length === 1 ? "it" : "them")])]);
  }

  function fileName(p, folder) {
    var t = $("title").value.trim() || "Piece";
    if (p.kind === "download") return t + " - " + (p.label.trim() || "Part") + ".pdf";
    return t + " - " + folder + " - " + (p.label.trim() || partOf(folder).name) + ".pdf";
  }
  // Editing: one new file replacing the folder's one file keeps that file's name (the website does
  // the same, library.prepare_edit), so players' annotations stay with it.
  function editName(p, f) {
    if (!EDIT || !replaces(p, f) || (S.existing[f] || []).length !== 1) return null;
    var others = S.parts.filter(function (q) { return q !== p && q.kind === "part" && q.folders.indexOf(f) >= 0; });
    return others.length ? null : S.existing[f][0].name + " (its name is kept)";
  }
  function updateNames(card, p) {
    var out = card.querySelector(".add-names");
    if (!out) return;
    if (p.kind === "download") { out.textContent = "Downloaded as " + fileName(p) + " when you save (not put in the library)."; return; }
    if (p.kind === "new") {
      var problem = newFolderProblem(p);
      out.textContent = problem || ("Saved as " + fileName(p, normFolder(p.newFolder)) + " in a new folder, Music/" + normFolder(p.newFolder) + ".");
      out.classList.toggle("bad-text", !!problem);
      return;
    }
    var fs = p.folders.filter(Boolean);
    out.textContent = fs.length ? "Saved as " + fs.map(function (f) { return editName(p, f) || fileName(p, f); }).join(" and ") : "Choose which part this is.";
  }

  // new part folders: "1" -> "01", as the website reads folder names
  function normFolder(f) {
    f = String(f || "").trim();
    if (!/^\d+$/.test(f)) return f;
    var n = parseInt(f, 10);
    return n < 10 ? "0" + n : String(n);
  }
  function takenFolders() {
    var t = {};
    S.info.parts.forEach(function (p) { t[p.folder.toLowerCase()] = "sheet"; });
    (S.info.music_folders || []).forEach(function (f) { t[normFolder(f).toLowerCase()] = t[normFolder(f).toLowerCase()] || "music"; });
    return t;
  }
  function nextFree(p) {
    var t = takenFolders(), n = parseInt(S.info.next_folder, 10) || 1;
    // another new part on this page may already have that number (a different part)
    var others = S.parts.filter(function (q) { return q !== p && q.kind === "new"; });
    for (;;) {
      var f = normFolder(String(n));
      var clash = others.some(function (q) { return normFolder(q.newFolder) === f && q.label.trim().toLowerCase() !== (p.label || p.suggest || "").trim().toLowerCase(); });
      if (!t[f.toLowerCase()] && !clash) return f;
      n++;
    }
  }
  function newFolderProblem(p) {
    var f = normFolder(p.newFolder), t = takenFolders();
    if (!f) return "Type a number for the new folder.";
    if (/[\\\/:*?"<>|]/.test(f) || f.charAt(0) === ".") return "That can't be a folder name.";
    if (t[f.toLowerCase()] === "sheet") return "Folder " + f + " is already a part (" + partOf(f).name + "): choose “One of the ensemble's parts” instead.";
    if (t[f.toLowerCase()]) return "There's already a folder " + f + " in Music: choose another number.";
    if (!p.label.trim()) return "Give the new part a name.";
    var other = S.parts.filter(function (q) { return q !== p && q.kind === "new" && normFolder(q.newFolder) === f; })[0];
    if (other && other.label.trim().toLowerCase() !== p.label.trim().toLowerCase()) return "Another new part on this page already uses folder " + f + ".";
    return "";
  }

  // edits
  function turn(pi, by) {
    var pg = S.pages[pi]; pg.rot = (pg.rot + by) % 360;
    autoCrop(pg.f, pg.src, pg.rot, pg.tilt).then(function (c) { pg.crop = c; pg.split = null; render(); });
  }
  // Straighten… (BmmTilt): a fine turn for each of the part's pages; changed pages are cropped again.
  function straighten(p, k) {
    if (!window.BmmTilt) { alert("The straightening tools didn't load: reload the page."); return; }
    BmmTilt.open({
      title: "Straighten part " + (S.parts.indexOf(p) + 1) + " (" + shortName(p) + ")",
      count: p.pages.length, start: k, same: false, saveText: "Done",
      angles: p.pages.map(function (pi) { return S.pages[pi].tilt || 0; }),
      render: function (i, px) { var pg = S.pages[p.pages[i]]; return pageCanvas(pg.f, pg.src, px, pg.rot, 0); },
      onSave: function (angles) {
        var changed = [];
        p.pages.forEach(function (pi, i) {
          var pg = S.pages[pi];
          if ((pg.tilt || 0) !== angles[i]) { pg.tilt = angles[i]; changed.push(pg); }
        });
        return Promise.all(changed.map(function (pg) {
          return autoCrop(pg.f, pg.src, pg.rot, pg.tilt).then(function (c) { pg.crop = c; pg.split = null; });
        })).then(function () { render(); if ($("view-dialog").open) drawView(); });
      }
    });
  }
  function move(p, k, d) {
    var j = k + d, t = p.pages[k]; p.pages[k] = p.pages[j]; p.pages[j] = t; render();
  }
  function toggleJoin(p, k) {
    p.joins[k] = !p.joins[k];
    // two at most side by side: joining k undoes its neighbours
    if (p.joins[k]) { if (k > 0) p.joins[k - 1] = false; if (k + 1 < p.joins.length) p.joins[k + 1] = false; }
    render();
  }
  function deletePage(p, k) {
    S.pages[p.pages[k]].deleted = true;
    p.pages.splice(k, 1);
    p.joins.splice(Math.min(k, p.joins.length - 1), 1);
    if (p.joins.length > Math.max(0, p.pages.length - 1)) p.joins.length = Math.max(0, p.pages.length - 1);
    render();
  }
  function restorePage(pi) {
    S.pages[pi].deleted = false;
    // back into the part it sits nearest to in the PDF
    var before = function (a, b) { return S.pages[a].f < S.pages[b].f || (S.pages[a].f === S.pages[b].f && S.pages[a].src < S.pages[b].src); };
    var best = S.parts[0];
    S.parts.forEach(function (p) { if (p.pages.some(function (x) { return before(x, pi); })) best = p; });
    if (!best) { best = newPart("part", [], "none", ""); S.parts.push(best); }
    var at = best.pages.length;
    for (var k = 0; k < best.pages.length; k++) if (before(pi, best.pages[k])) { at = k; break; }
    best.pages.splice(at, 0, pi); best.joins.splice(at, 0, false);
    best.joins.length = Math.max(0, best.pages.length - 1);
    go(S.parts.indexOf(best));
  }
  function splitAt(idx, k) {
    var p = S.parts[idx];
    var q = newPart("part", [], "none", S.pages[p.pages[k]].text);
    var g = guessParts(S.pages[p.pages[k]].text);
    if (g.conf !== "none") { q.kind = g.kind; q.folders = g.folders; q.conf = g.conf; q.label = g.folders.length ? partOf(g.folders[0]).name : ""; }
    q.pages = p.pages.splice(k);
    q.joins = p.joins.splice(k); p.joins.length = Math.max(0, p.pages.length - 1);
    q.joins.length = Math.max(0, q.pages.length - 1);
    S.parts.splice(idx + 1, 0, q);
    render();   // the new part's box is just below this one
  }
  function joinUp(idx) {
    var a = S.parts[idx - 1], b = S.parts[idx];
    a.joins = a.joins.concat([false], b.joins);
    a.pages = a.pages.concat(b.pages);
    S.parts.splice(idx, 1);
    render();
  }

  function updateSummary() {
    var parts = S.parts.filter(function (p) { return p.kind === "part"; });
    var news = S.parts.filter(function (p) { return p.kind === "new"; });
    var downs = S.parts.filter(function (p) { return p.kind === "download"; });
    var files = 0, needs = [];
    S.parts.forEach(function (p, k) {
      if (partState(p) === "needs") needs.push(k);
      else if (p.kind === "part") files += p.folders.filter(Boolean).length;
      else if (p.kind === "new") files++;
    });
    var used = {}; parts.forEach(function (p) { p.folders.forEach(function (f) { used[f] = 1; }); });
    var missing = S.info.parts.filter(function (p) { return !used[p.folder]; }).map(function (p) { return p.folder + " " + p.name; });
    var live = S.pages.filter(function (pg) { return !pg.deleted; }).length;
    $("summary").textContent = live + " page" + (live !== 1 ? "s" : "") + (S.files.length > 1 ? " from " + S.files.length + " PDFs" : "") + ": " +
      (parts.length + news.length) + " part" + (parts.length + news.length !== 1 ? "s" : "") +
      (news.length ? " (" + news.length + " new)" : "") + (downs.length ? ", " + downs.length + " to download" : "") + ". " +
      (EDIT ? "Parts not in these PDFs keep the music they have." :
       missing.length ? "No music yet for: " + missing.join(", ") + " (that's fine: their setlists get a “not in the music yet” page)." : "Every part has music.");
    var jump = $("save-jump");
    jump.classList.toggle("hidden", !needs.length);
    jump.textContent = needs.length ? "Go to part " + (needs[0] + 1) : "";
    jump.onclick = function () { go(needs[0]); };
    $("save-note").textContent = needs.length ? "Part" + (needs.length !== 1 ? "s " : " ") + needs.map(function (k) { return k + 1; }).join(", ") +
      (needs.length !== 1 ? " need" : " needs") + " choosing before saving." :
      files + " file" + (files !== 1 ? "s" : "") + " will be saved" + (downs.length ? ", " + downs.length + " downloaded" : "") + ".";
    $("save").disabled = !!needs.length || (!files && !downs.length);
  }

  var titleTimer = null;
  function checkTitle() {
    if (EDIT) return;
    clearTimeout(titleTimer);
    titleTimer = setTimeout(function () {
      var t = $("title").value;
      Array.prototype.forEach.call(document.querySelectorAll(".add-part"), function (card) {
        var p = S.parts[+card.getAttribute("data-n")];
        if (p) updateNames(card, p);
      });
      if (!t.trim()) { $("title-note").textContent = "Give the piece a name."; return; }
      api("check-name", { title: t }).then(function (d) {
        $("title-note").textContent = d.exists ? "“" + d.existing + "” is already in the library: these files will be added to it (files with the same name are refused)." :
          "A new piece. Files are saved as “" + d.title + " - NN - Part.pdf”.";
      }).catch(function (e) { $("title-note").textContent = e.message; });
    }, 350);
  }

  // ---------------------------------------------------------------- crop dialog
  // A page's crop is one box (pg.crop), or, for two pages side by side on one sheet, a box for each
  // (pg.split = {at, L, R}: the line where the pages meet and the two boxes, fractions of the page as
  // shown; pg.crop is then the box round both, for the pictures' top zoom). A split page is still one
  // page in the file: the two boxes side by side, top-aligned (as Edit a piece's crop).
  var C = { part: null, pi: null, cfg: null };
  var WIDE = 1.15, SPLIT_MIN = 0.15, SPLIT_MAX = 0.85;
  function isWide(pi) { var z = shownSize(pi); return z.w > z.h * WIDE; }
  function unionBox(sp) {
    return { l: Math.min(sp.L.l, sp.R.l), t: Math.min(sp.L.t, sp.R.t), r: Math.max(sp.L.r, sp.R.r), b: Math.max(sp.L.b, sp.R.b) };
  }
  function copyCfg(c) {
    return c.split ? { split: true, at: c.at, L: Object.assign({}, c.L), R: Object.assign({}, c.R) } : { box: Object.assign({}, c.box) };
  }
  function setCrop(pg, cfg) {
    if (cfg.split) { pg.split = { at: cfg.at, L: Object.assign({}, cfg.L), R: Object.assign({}, cfg.R) }; pg.crop = unionBox(pg.split); }
    else { pg.split = null; pg.crop = Object.assign({}, cfg.box); }
  }
  // the dark-pixel box of a canvas, only looking between columns a and b (fractions)
  function inkBox(c, a, b) {
    var w = c.width, h = c.height, d = c.getContext("2d").getImageData(0, 0, w, h).data;
    var x0 = Math.floor(a * w), x1 = Math.ceil(b * w), rows = new Array(h).fill(0), cols = new Array(w).fill(0);
    for (var y = 0; y < h; y++) for (var x = x0; x < x1; x++) {
      var k = (y * w + x) * 4;
      if (d[k] * 0.3 + d[k + 1] * 0.59 + d[k + 2] * 0.11 < 170) { rows[y]++; cols[x]++; }
    }
    var minR = Math.max(1, (x1 - x0) * 0.004), minC = Math.max(1, h * 0.004);
    var t = 0, bb = h - 1, l = x0, r = x1 - 1;
    while (t < h && rows[t] < minR) t++;
    while (bb > t && rows[bb] < minR) bb--;
    while (l < x1 && cols[l] < minC) l++;
    while (r > l && cols[r] < minC) r--;
    if (t >= bb || l >= r) return { l: a, t: 0, r: b, b: 1 };
    var m = 0.012;
    return { l: Math.max(a, l / w - m), t: Math.max(0, t / h - m), r: Math.min(b, (r + 1) / w + m), b: Math.min(1, (bb + 1) / h + m) };
  }
  // where two pages meet: the middle of the widest run of nearly empty columns 35–65% across
  function findGap(c) {
    var w = c.width, h = c.height, d = c.getContext("2d").getImageData(0, 0, w, h).data;
    var a = Math.floor(w * 0.35), b = Math.ceil(w * 0.65), counts = [];
    for (var x = a; x < b; x++) { var n = 0; for (var y = 0; y < h; y += 2) { var q = (y * w + x) * 4; if (d[q] + d[q + 1] + d[q + 2] < 450) n++; } counts.push(n); }
    var least = Math.min.apply(null, counts), limit = least + Math.max(1, h * 0.003), best = null, run = null;
    counts.forEach(function (n, k) {
      if (n <= limit) { run = run || { s: k, e: k }; run.e = k; if (!best || run.e - run.s > best.e - best.s) best = { s: run.s, e: run.e }; }
      else run = null;
    });
    return best ? (a + (best.s + best.e) / 2 + 0.5) / w : 0.5;
  }
  // a wide page split at its gap, each half auto-cropped
  function autoSplit(pg) {
    return pageCanvas(pg.f, pg.src, 600, pg.rot, pg.tilt).then(function (c) {
      var at = Math.min(SPLIT_MAX, Math.max(SPLIT_MIN, findGap(c)));
      return { split: true, at: at, L: inkBox(c, 0, at), R: inkBox(c, at, 1) };
    });
  }
  function openCrop(p, pi) {
    C.part = p; C.pi = pi; var pg = S.pages[pi];
    C.cfg = pg.split ? copyCfg(Object.assign({ split: true }, pg.split)) : { box: Object.assign({}, pg.crop || { l: 0, t: 0, r: 1, b: 1 }) };
    C.wide = isWide(pi);
    $("crop-all").checked = false;
    $("crop-split-box").classList.toggle("hidden", !C.wide);
    $("crop-split-on").checked = !!C.cfg.split;
    var dlg = $("crop-dialog");
    var maxW = Math.min(window.innerWidth - 80, 900), maxH = window.innerHeight - 300;
    Promise.resolve(shownSize(pi)).then(function (vp) {
      var w = Math.min(maxW, maxH * vp.w / vp.h);
      return pageCanvas(pg.f, pg.src, w * (window.devicePixelRatio || 1), pg.rot, pg.tilt).then(function (c) {
        var cv = $("crop-canvas"); cv.width = c.width; cv.height = c.height;
        cv.getContext("2d").drawImage(c, 0, 0);
        cv.style.width = w + "px"; cv.style.height = (w * c.height / c.width) + "px";
        C.canvas = c;
        drawBox();
        if (!dlg.open) dlg.showModal();
      });
    });
  }
  function placeBox(node, b) {
    var st = node.style;
    st.left = b.l * 100 + "%"; st.top = b.t * 100 + "%"; st.width = (b.r - b.l) * 100 + "%"; st.height = (b.b - b.t) * 100 + "%";
  }
  function drawBox() {
    var c = C.cfg, split = !!c.split;
    $("crop-stage").classList.toggle("split-room", split);
    $("crop-box2").classList.toggle("hidden", !split);
    $("crop-split").classList.toggle("hidden", !split);
    $("crop-shade").classList.toggle("hidden", !split);
    $("crop-box").classList.toggle("crop-own-shade", split);
    $("crop-all-text").textContent = split ? "Split every wide page of this part at its own gap, and crop each half"
                                           : "Use this crop for every page of this part";
    if (!split) { placeBox($("crop-box"), c.box); return; }
    placeBox($("crop-box"), c.L); placeBox($("crop-box2"), c.R);
    $("crop-split").style.left = (c.at * 100) + "%";
    // the shading outside both boxes: one path with a hole for each
    var cv = $("crop-canvas"), W = parseFloat(cv.style.width), H = parseFloat(cv.style.height), sv = $("crop-shade");
    sv.setAttribute("width", W); sv.setAttribute("height", H); sv.setAttribute("viewBox", "0 0 " + W + " " + H);
    var rect = function (b) { return "M" + b.l * W + " " + b.t * H + "H" + b.r * W + "V" + b.b * H + "H" + b.l * W + "Z"; };
    $("crop-shade-path").setAttribute("d", "M0 0H" + W + "V" + H + "H0Z" + rect(c.L) + rect(c.R));
  }
  // keep each box on its own side of the line
  function fitSplit(c) {
    c.at = Math.min(SPLIT_MAX, Math.max(SPLIT_MIN, c.at));
    var min = 0.05;
    c.L.r = Math.min(c.L.r, c.at); c.L.l = Math.min(c.L.l, c.L.r - min);
    c.R.l = Math.max(c.R.l, c.at); c.R.r = Math.max(c.R.r, c.R.l + min);
    return c;
  }
  $("crop-split-on").addEventListener("change", function () {
    var pg = S.pages[C.pi];
    if (this.checked) autoSplit(pg).then(function (cfg) { C.cfg = cfg; drawBox(); });
    else { C.cfg = { box: C.cfg.split ? unionBox(C.cfg) : C.cfg.box }; drawBox(); }
  });
  (function cropDrag() {
    var stage = $("crop-stage"), drag = null;
    stage.addEventListener("pointerdown", function (e) {
      var r = $("crop-canvas").getBoundingClientRect(), c = C.cfg;
      var x = (e.clientX - r.left) / r.width, y = (e.clientY - r.top) / r.height;
      if (c.split && e.target.closest && e.target.closest("#crop-split .grip")) {
        drag = { which: "split" };
      } else {
        var h = e.target.getAttribute && e.target.getAttribute("data-h"), node = e.target.closest && e.target.closest(".crop-box");
        var which = c.split ? (node ? (node.id === "crop-box2" ? "R" : "L") : (x < c.at ? "L" : "R")) : "box";
        var b = c[which];
        if (!h) {
          var near = 0.03;
          if (Math.abs(x - b.l) < near) h = "w"; else if (Math.abs(x - b.r) < near) h = "e";
          else if (Math.abs(y - b.t) < near) h = "n"; else if (Math.abs(y - b.b) < near) h = "s";
        }
        if (!h) return;   // edges only: a drag inside the box does nothing
        drag = { which: which, h: h };
      }
      stage.setPointerCapture(e.pointerId); e.preventDefault();
    });
    stage.addEventListener("pointermove", function (e) {
      if (!drag) return;
      var r = $("crop-canvas").getBoundingClientRect(), c = C.cfg;
      var x = Math.min(1, Math.max(0, (e.clientX - r.left) / r.width)), y = Math.min(1, Math.max(0, (e.clientY - r.top) / r.height));
      if (drag.which === "split") { c.at = x; fitSplit(c); drawBox(); return; }
      var b = c[drag.which], min = 0.05;
      var lo = drag.which === "R" ? c.at : 0, hi = drag.which === "L" ? c.at : 1;
      if (drag.h === "n") b.t = Math.min(y, b.b - min);
      if (drag.h === "s") b.b = Math.max(y, b.t + min);
      if (drag.h === "w") b.l = Math.max(lo, Math.min(x, b.r - min));
      if (drag.h === "e") b.r = Math.min(hi, Math.max(x, b.l + min));
      drawBox();
    });
    stage.addEventListener("pointerup", function () { drag = null; });
  })();
  $("crop-done").addEventListener("click", function () {
    var cfg = copyCfg(C.cfg), pi0 = C.pi;
    var others = $("crop-all").checked ? C.part.pages.filter(function (pi) { return pi !== pi0; }) : [];
    setCrop(S.pages[pi0], cfg);
    $("crop-dialog").close();
    if (!cfg.split) { others.forEach(function (pi) { setCrop(S.pages[pi], cfg); }); render(); return; }
    // split: every other wide page of the part at its own gap; narrow pages keep their crop. A split
    // page is already two pages on one sheet, so it isn't put beside another (⇄ can still do it).
    var part = C.part;
    Promise.all(others.filter(isWide).map(function (pi) {
      return autoSplit(S.pages[pi]).then(function (c) { setCrop(S.pages[pi], c); });
    })).then(function () {
      for (var k = 0; k < part.joins.length; k++)
        if (S.pages[part.pages[k]].split || S.pages[part.pages[k + 1]].split) part.joins[k] = false;
      render();
    });
  });
  $("crop-auto").addEventListener("click", function () {
    var pg = S.pages[C.pi];
    if (C.cfg.split) {
      var at = C.cfg.at, cv = C.canvas;
      C.cfg = { split: true, at: at, L: inkBox(cv, 0, at), R: inkBox(cv, at, 1) }; drawBox(); return;
    }
    autoCrop(pg.f, pg.src, pg.rot, pg.tilt).then(function (c) { C.cfg = { box: c }; drawBox(); });
  });
  $("crop-whole").addEventListener("click", function () {
    var c = C.cfg;
    C.cfg = c.split ? { split: true, at: c.at, L: { l: 0, t: 0, r: c.at, b: 1 }, R: { l: c.at, t: 0, r: 1, b: 1 } } : { box: { l: 0, t: 0, r: 1, b: 1 } };
    drawBox();
  });
  $("crop-cancel").addEventListener("click", function () { $("crop-dialog").close(); });

  // ---------------------------------------------------------------- large view of a page
  // The whole page as big as the window allows, with its crop box; ◀ ▶ (or the arrow keys) step
  // through the part's pages; turn, crop and delete from here too.
  var V = { p: null, k: 0, n: 0 };
  function openView(p, k) {
    V.p = p; V.k = k;
    drawView();
    var dlg = $("view-dialog");
    if (!dlg.open) dlg.showModal();
  }
  function drawView() {
    var p = V.p, dlg = $("view-dialog");
    if (!p || S.parts.indexOf(p) < 0 || !p.pages.length) { if (dlg.open) dlg.close(); return; }
    V.k = Math.max(0, Math.min(V.k, p.pages.length - 1));
    var pi = p.pages[V.k], token = ++V.n;
    $("view-title").textContent = "Part " + (S.parts.indexOf(p) + 1) + " (" + shortName(p) + "): page " + (V.k + 1) + " of " + p.pages.length;
    $("view-from").textContent = pageName(pi) + (p.joins[V.k] ? " · side by side with the next page" : V.k > 0 && p.joins[V.k - 1] ? " · side by side with the page before" : "");
    $("view-prev").disabled = V.k === 0;
    $("view-next").disabled = V.k === p.pages.length - 1;
    var stage = $("view-stage");
    pageSize(pi).then(function (sz) {
      if (token !== V.n) return;
      var maxW = Math.min(window.innerWidth - 80, 1100), maxH = window.innerHeight - 220;
      var w = Math.max(160, Math.round(Math.min(maxW, maxH * sz.w / sz.h)));
      stage.innerHTML = "";
      stage.appendChild(thumb(pi, { width: w, aspect: sz.w + " / " + sz.h }));
    });
  }
  function viewStep(d) { if (!V.p) return; V.k += d; drawView(); }
  $("view-prev").addEventListener("click", function () { viewStep(-1); });
  $("view-next").addEventListener("click", function () { viewStep(1); });
  $("view-left").addEventListener("click", function () { turn(V.p.pages[V.k], 270); });
  $("view-right").addEventListener("click", function () { turn(V.p.pages[V.k], 90); });
  $("view-tilt").addEventListener("click", function () { var p = V.p, k = V.k; $("view-dialog").close(); straighten(p, k); });
  $("view-crop").addEventListener("click", function () { var p = V.p, pi = p.pages[V.k]; $("view-dialog").close(); openCrop(p, pi); });
  $("view-delete").addEventListener("click", function () { deletePage(V.p, V.k); });
  $("view-close").addEventListener("click", function () { $("view-dialog").close(); });
  $("view-dialog").addEventListener("keydown", function (e) {
    if (e.key === "ArrowLeft") { viewStep(-1); e.preventDefault(); }
    if (e.key === "ArrowRight") { viewStep(1); e.preventDefault(); }
  });
  // a click on the dark area around the large view closes it
  $("view-dialog").addEventListener("click", function (e) {
    if (e.target !== this) return;
    var r = this.getBoundingClientRect();
    if (e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom) this.close();
  });

  // an open ⋯ menu closes when something else is clicked
  document.addEventListener("click", function (e) {
    Array.prototype.forEach.call(document.querySelectorAll("details.add-menu[open]"), function (d) {
      if (!d.contains(e.target) || (e.target.tagName === "BUTTON" && d.contains(e.target))) d.open = false;
    });
  });

  // ---------------------------------------------------------------- making the files (pdf-lib)
  function srcDoc(f) {
    var file = S.files[f];
    if (!file.src) file.src = PDFLib.PDFDocument.load(file.bytes, { ignoreEncryption: true });
    return file.src;
  }
  // The crop (fractions of the turned page) as a box in the page's own (unturned) coordinates.
  function cropBox(page, R, c) {
    var box = page.getCropBox ? page.getCropBox() : page.getMediaBox();
    var x = box.x, y = box.y, W = box.width, H = box.height;
    function map(u, v) {
      if (R === 90) return [x + v * W, y + u * H];
      if (R === 180) return [x + (1 - u) * W, y + v * H];
      if (R === 270) return [x + (1 - v) * W, y + (1 - u) * H];
      return [x + u * W, y + (1 - v) * H];
    }
    var a = map(c.l, c.t), b = map(c.r, c.b);
    return { left: Math.min(a[0], b[0]), right: Math.max(a[0], b[0]), bottom: Math.min(a[1], b[1]), top: Math.max(a[1], b[1]) };
  }
  // A straightened or split page: the whole page embedded, turned by R + tilt (grown to fit), each
  // box (fractions of the straightened page) drawn clipped, side by side and top-aligned, starting at
  // (ox, oy) on the sheet.
  function tiltedItem(out, page, R, tilt, boxes) {
    var cb = page.getCropBox ? page.getCropBox() : page.getMediaBox();
    return out.embedPage(page, { left: cb.x, bottom: cb.y, right: cb.x + cb.width, top: cb.y + cb.height }).then(function (emb) {
      var Ws = R % 180 ? cb.height : cb.width, Hs = R % 180 ? cb.width : cb.height;
      var g = BmmTilt.grown(Ws, Hs, tilt), at = BmmTilt.place(cb.width, cb.height, R, tilt);
      var dw = 0, dh = 0;
      boxes.forEach(function (c) { dw += (c.r - c.l) * g.w; dh = Math.max(dh, (c.b - c.t) * g.h); });
      return { tilted: true, dw: dw, dh: dh, draw: function (sheet, ox, oy) {
        var x = ox;
        boxes.forEach(function (c) {
          var w = (c.r - c.l) * g.w, h = (c.b - c.t) * g.h, y = oy + dh - h;   // top-aligned
          sheet.pushOperators(PDFLib.pushGraphicsState(), PDFLib.rectangle(x, y, w, h), PDFLib.clip(), PDFLib.endPath());
          sheet.drawPage(emb, { x: x - c.l * g.w + at.x, y: y - (1 - c.b) * g.h + at.y, rotate: PDFLib.degrees(at.rotate), xScale: 1, yScale: 1 });
          sheet.pushOperators(PDFLib.popGraphicsState());
          x += w;
        });
      } };
    });
  }
  function makePdf(p) {
    var used = [];
    p.pages.forEach(function (pi) { if (used.indexOf(S.pages[pi].f) < 0) used.push(S.pages[pi].f); });
    var docs = {};
    return Promise.all(used.map(function (f) { return srcDoc(f).then(function (d) { docs[f] = d; }); })).then(function () {
      return PDFLib.PDFDocument.create().then(function (out) {
        var chain = Promise.resolve();
        sheets(p).forEach(function (sheet) {
          chain = chain.then(function () {
            return Promise.all(sheet.map(function (pi) {
              var pg = S.pages[pi], page = docs[pg.f].getPage(pg.src);
              var R = (((page.getRotation().angle || 0) + pg.rot) % 360 + 360) % 360;
              if (pg.split) return tiltedItem(out, page, R, pg.tilt || 0, [pg.split.L, pg.split.R]);
              if (pg.tilt) return tiltedItem(out, page, R, pg.tilt, [pg.crop || { l: 0, t: 0, r: 1, b: 1 }]);
              var bb = cropBox(page, R, pg.crop || { l: 0, t: 0, r: 1, b: 1 });
              return out.embedPage(page, bb).then(function (emb) {
                var ew = bb.right - bb.left, eh = bb.top - bb.bottom;
                var turned = R === 90 || R === 270;
                return { emb: emb, R: R, ew: ew, eh: eh, dw: turned ? eh : ew, dh: turned ? ew : eh };
              });
            })).then(function (items) {
              var W = items.reduce(function (s, it) { return s + it.dw; }, 0);
              var H = Math.max.apply(null, items.map(function (it) { return it.dh; }));
              var sheetPage = out.addPage([W, H]);
              var ox = 0;
              items.forEach(function (it) {
                var oy = H - it.dh;   // pages line up along the top
                if (it.tilted) { it.draw(sheetPage, ox, oy); ox += it.dw; return; }
                var o = { xScale: 1, yScale: 1 };
                if (it.R === 0) { o.x = ox; o.y = oy; }
                if (it.R === 90) { o.x = ox; o.y = oy + it.dh; o.rotate = PDFLib.degrees(-90); }
                if (it.R === 180) { o.x = ox + it.dw; o.y = oy + it.dh; o.rotate = PDFLib.degrees(180); }
                if (it.R === 270) { o.x = ox + it.dw; o.y = oy; o.rotate = PDFLib.degrees(90); }
                sheetPage.drawPage(it.emb, o);
                ox += it.dw;
              });
            });
          });
        });
        return chain.then(function () {
          out.setTitle(($("title").value.trim() || "Piece") + " - " + (p.label || ""));
          out.setProducer("Band Music Manager");
          return out.save();
        });
      });
    });
  }
  function preview(p) {
    var w = window.open("", "_blank");
    makePdf(p).then(function (bytes) {
      var url = URL.createObjectURL(new Blob([bytes], { type: "application/pdf" }));
      if (w) w.location = url; else location.href = url;
    }).catch(function (e) { if (w) w.close(); alert("Couldn't make the preview: " + e.message); });
  }

  // ---------------------------------------------------------------- saving
  function upload(link, path, storage, bytes) {
    return fetch(link, { method: "POST", headers: { "Content-Type": "application/octet-stream" }, body: bytes,
                        credentials: link.indexOf("/") === 0 ? "same-origin" : "omit" })
      .then(function (r) {
        if (r.status === 409) throw new Error("It's already there.");
        if (!r.ok) throw new Error("Dropbox answered " + r.status);
      })
      .catch(function (e) {
        if (e.message === "It's already there.") throw e;
        // the browser couldn't use Dropbox's link: send it through the website instead
        return fetch(LIB.api + "upload?storage=" + storage + "&path=" + encodeURIComponent(path), {
          method: "POST", credentials: "same-origin", headers: { "Content-Type": "application/octet-stream" }, body: bytes
        }).then(function (r) { return r.json().then(function (d) {
          if (!r.ok || d.ok === false) {
            // Dropbox may have taken it after all (only its answer was blocked): then it's there
            if (/already there/.test(d.error || "")) return;
            throw new Error(d.error || ("Error " + r.status));
          }
        }); });
      });
  }

  function download(bytes, name) {
    var a = el("a", { href: URL.createObjectURL(new Blob([bytes], { type: "application/pdf" })), download: name });
    document.body.appendChild(a); a.click(); a.remove();
  }

  // New part folders: the person is told what saving will do first (everyone may have them,
  // close the workbook in Excel, Also include is set in the workbook).
  function confirmNew(list) {
    if (!list.length) return Promise.resolve(true);
    return new Promise(function (ok) {
      var ul = $("new-list"); ul.innerHTML = "";
      list.forEach(function (n) { ul.appendChild(el("li", {}, [el("b", { text: n.folder }), " " + n.name])); });
      var dlg = $("new-dialog");
      var done = function (v) { $("new-ok").onclick = $("new-cancel").onclick = null; dlg.close(); ok(v); };
      $("new-ok").onclick = function () { done(true); };
      $("new-cancel").onclick = function () { done(false); };
      dlg.oncancel = function () { done(false); };
      dlg.showModal();
    });
  }

  function save() {
    var title = $("title").value.trim();
    if (!title) { $("title").focus(); return; }
    var parts = S.parts.filter(function (p) { return p.kind === "part" && p.folders.filter(Boolean).length; });
    var news = S.parts.filter(function (p) { return p.kind === "new"; });
    var downs = S.parts.filter(function (p) { return p.kind === "download"; });
    var newList = [], seenNew = {};
    news.forEach(function (p) {
      var f = normFolder(p.newFolder);
      if (!seenNew[f]) { seenNew[f] = 1; newList.push({ folder: f, name: p.label.trim() }); }
    });
    confirmNew(newList).then(function (go) {
      if (!go) return;
      $("save").disabled = true;
      $("save-note").textContent = "Making the files…";
      var made = [], downloaded = [];
      var chain = Promise.resolve();
      parts.forEach(function (p) {
        chain = chain.then(function () { return makePdf(p).then(function (bytes) {
          p.folders.filter(Boolean).forEach(function (f) { made.push({ folder: f, part: p.label.trim() || partOf(f).name, bytes: bytes }); });
        }); });
      });
      news.forEach(function (p) {
        chain = chain.then(function () { return makePdf(p).then(function (bytes) {
          made.push({ folder: normFolder(p.newFolder), part: p.label.trim(), bytes: bytes });
        }); });
      });
      downs.forEach(function (p) {
        chain = chain.then(function () { return makePdf(p).then(function (bytes) {
          downloaded.push({ name: fileName(p), bytes: bytes });
        }); });
      });
      return chain.then(function () {
        downloaded.forEach(function (d) { download(d.bytes, d.name); });
        showStep(3);
        var list = $("saved");
        downloaded.forEach(function (d) { list.appendChild(el("li", { text: "⤓ " + d.name + " (downloaded to this computer)" })); });
        if (!made.length) {
          $("saving-bar").style.width = "100%";
          $("saving-text").textContent = "Downloaded " + downloaded.length + " file" + (downloaded.length !== 1 ? "s" : "") + ". Nothing was put in the library.";
          $("after").classList.remove("hidden");
          return;
        }
        var replacePaths = [];
        if (EDIT) parts.forEach(function (p) {
          p.folders.filter(Boolean).forEach(function (f) {
            if (replaces(p, f)) (S.existing[f] || []).forEach(function (x) { if (replacePaths.indexOf(x.path) < 0) replacePaths.push(x.path); });
          });
        });
        var body = { title: title, new_parts: newList,
                     files: made.map(function (m) { return { folder: m.folder, part: m.part, size: m.bytes.length }; }) };
        if (EDIT) body.replace = replacePaths;
        return api(EDIT ? "prepare-edit" : "prepare", body)
        .then(function (plan) {
          (plan.new_parts || []).forEach(function (n) {
            list.appendChild(el("li", { text: "＋ New part folder " + n.folder + " " + n.name + " (on the Parts sheet, everyone may have it)" }));
          });
          var jobs = plan.files.map(function (f, i) { return { name: f.name, path: f.upload_path || f.path, url: f.url, bytes: made[i].bytes }; });
          var done = 0, one = Promise.resolve(), failed = [];
          jobs.forEach(function (j) {
            one = one.then(function () {
              $("saving-text").textContent = "Saving " + j.name + "…";
              return upload(j.url, j.path, plan.storage, j.bytes).then(function () {
                list.appendChild(el("li", { text: "✓ " + j.name }));
              }).catch(function (e) {
                failed.push(j.name);
                list.appendChild(el("li", { class: "bad-text", text: "✕ " + j.name + ": " + e.message }));
              }).then(function () { done++; $("saving-bar").style.width = Math.round(100 * done / jobs.length) + "%"; });
            });
          });
          if (EDIT) return one.then(function () {
            $("saving-text").textContent = "Putting the new files in place…";
            return api("finish-edit", { title: title, storage: plan.storage, replace: plan.replace,
                                        files: plan.files.map(function (f) { return { path: f.path }; }) });
          }).then(function (r) {
            (r.removed || []).forEach(function (n) {
              if (r.saved.indexOf(n) < 0) list.appendChild(el("li", { text: "– " + n + " (replaced)" }));
            });
            $("saving-text").textContent = r.kept.length ?
              "Folder" + (r.kept.length !== 1 ? "s " : " ") + r.kept.join(", ") + " kept " + (r.kept.length !== 1 ? "their" : "its") + " old music, as not every new file arrived. Try again for " + (r.kept.length !== 1 ? "those" : "that") + "." :
              "Saved: " + r.saved.length + " file" + (r.saved.length !== 1 ? "s" : "") + (r.removed.length ? ", " + r.removed.length + " replaced" : "") + ". Kobos get the new music at their next sync.";
            $("after").classList.remove("hidden");
          });
          return one.then(function () {
            return api("done", {}).catch(function () {});
          }).then(function () {
            $("saving-text").textContent = failed.length ? "Saved, except " + failed.length + " file" + (failed.length !== 1 ? "s" : "") + " (above)." :
              "Saved: " + jobs.length + " file" + (jobs.length !== 1 ? "s" : "") + " in the library" + (plan.storage > 1 ? " (storage " + plan.storage + ")" : "") + ".";
            $("after").classList.remove("hidden");
          });
        });
      });
    }).catch(function (e) {
      showStep(2);
      $("save").disabled = false;
      $("save-note").textContent = "Not saved: " + e.message;
    });
  }

  // ---------------------------------------------------------------- start
  function start(list) {
    if (!S.info) { alert("Still reading this ensemble's parts: try again in a moment."); return; }
    readFiles(list).catch(function (e) {
      $("reading-text").textContent = $("more-reading-text").textContent = "Couldn't read that PDF: " + e.message;
    });
  }
  $("pdf").addEventListener("change", function () { if (this.files.length) start(this.files); });
  $("more-pdf").addEventListener("change", function () { if (this.files.length) start(this.files); this.value = ""; });
  var drop = $("drop");
  ["dragenter", "dragover"].forEach(function (t) { drop.addEventListener(t, function (e) { e.preventDefault(); drop.classList.add("over"); }); });
  ["dragleave", "drop"].forEach(function (t) { drop.addEventListener(t, function (e) { e.preventDefault(); drop.classList.remove("over"); }); });
  drop.addEventListener("drop", function (e) { if (e.dataTransfer.files.length) start(e.dataTransfer.files); });
  $("title").addEventListener("input", checkTitle);
  $("merge-all").addEventListener("click", function () { S.parts.forEach(function (p) { setMerge(p, true); }); render(); });
  $("unmerge-all").addEventListener("click", function () { S.parts.forEach(function (p) { setMerge(p, false); }); render(); });
  $("autocrop-all").addEventListener("click", function () {
    Promise.all(S.pages.map(function (pg) { return autoCrop(pg.f, pg.src, pg.rot, pg.tilt).then(function (c) { pg.crop = c; pg.split = null; }); })).then(render);
  });
  $("start-again").addEventListener("click", function () { location.reload(); });
  $("save").addEventListener("click", save);

  if (EDIT) {
    $("title").value = LIB.piece;
    $("title").readOnly = true;
    $("title-note").textContent = "Editing this piece: choose for each part whether the new pages replace its music or go beside it. To rename the piece, use Rename on its page.";
    api("piece?title=" + encodeURIComponent(LIB.piece)).then(function (d) {
      S.existing = {};
      d.parts.forEach(function (p) { S.existing[p.folder] = p.files; });
    }).catch(function (e) { $("title-note").textContent = "Couldn't read the piece: " + e.message; });
  }
  api("info").then(function (d) { S.info = d; }).catch(function (e) {
    $("drop").replaceWith(el("p", { class: "note bad", text: "Couldn't read this ensemble's parts: " + e.message }));
  });
  window.__LIB_STATE = S;   // for testing
  window.__LIB_MAKE = makePdf;
})();
