/* The Web Reader (8 Dec 2026): the band's setlists in a web browser, for iPads and anything else with one.

   What it does, in the Kobo plugins' terms:
   - signs in once with the band password (POST /api/kobo/register, kind "web") or a setup code (Set up a device →
     The Web Reader, POST /api/reader/redeem), then has a key of its own, like a Kobo (the X-Kobo-Key header on the
     same /api/kobo/ routes as Band Sync Tool);
   - Who are you (the site names list) and a Part, as on Band Home; the parts kept on this device are downloaded;
   - Sync now (GET /api/kobo/sync, then /api/kobo/links and the music straight from Dropbox, checked by size and
     Dropbox content hash), keeping every active setlist of the kept parts on this device so it works with no
     signal (Cache Storage "wr-music"; the last sync answer in "wr-data"; the app itself in the service worker);
   - the setlist list A–Z for the current part, and a full-screen reader: title page, index page, dividers and
     "not in the music yet" pages as the Kobos build them, each PDF page fitted whole to the screen whichever way
     the device is held; tap the left / right third or swipe to turn, the middle for the bars; Bluetooth page-turn
     pedals (arrow / page keys) turn too.
   Since then: annotations (9 Dec) and device setlists made from the music on the device (9 Dec, the offline builder).
   Tools & Games (9 Dec): games.js (the Metronome and games with the Kobo plugins' own Lua rules; no chat since 1.18.0).
   Not yet (later): the online setlist builder. */
(function () {
  "use strict";
  // The Web Reader's version, shown in About. Change it with every change to the Web Reader (reader.js, reader.css,
  // reader.html, sw.js): 1.0.1 a fix, 1.1.0 something new.
  var VERSION = "1.20.1", VERSION_DATE = "29 Dec 2026";
  var W = window.WR || {};
  var app = document.getElementById("app");
  var DATA = "wr-data", MUSIC = "wr-music", SYNC_KEY = "/reader/_data/sync.json";
  var LINKS_AT_ONCE = 50, FETCHES_AT_ONCE = 4, AUTO_SYNC_AFTER = 60 * 60 * 1000;
  var S = {sync: null, syncing: false, progress: "", online: navigator.onLine, reader: null, msg: "", msgKind: ""};

  // ------------------------------------------------------------------ small helpers
  function esc(s) { return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) { return "&#" + c.charCodeAt(0) + ";"; }); }
  function get(k, d) { try { var v = localStorage.getItem("wr." + k); return v == null ? d : JSON.parse(v); } catch (e) { return d; } }
  function put(k, v) { try { if (v == null) localStorage.removeItem("wr." + k); else localStorage.setItem("wr." + k, JSON.stringify(v)); } catch (e) {} }
  function player() { return get("player", ""); }
  function hasCaches() { return typeof caches !== "undefined"; }
  function mb(n) { return n >= 1e9 ? (n / 1e9).toFixed(1) + " GB" : Math.max(0.1, n / 1e6).toFixed(1) + " MB"; }
  function ago(t) {
    if (!t) return "never";
    var s = (Date.now() - t) / 1000;
    if (s < 90) return "just now";
    if (s < 3600) return Math.round(s / 60) + " min ago";
    if (s < 86400 * 1.5) return Math.round(s / 3600) + " h ago";
    return Math.round(s / 86400) + " days ago";
  }
  function musicName(s) { return String(s || "").replace(/\.pdf$/i, ""); }
  function sortKey(s) { return String(s || "").toLowerCase().replace(/^(the|a)\s+/, ""); }

  async function contentHash(bytes) {   // Dropbox's content hash: SHA-256 of each 4 MB block's SHA-256
    var BLOCK = 4194304, n = Math.max(1, Math.ceil(bytes.length / BLOCK)), all = new Uint8Array(32 * n);
    for (var b = 0; b < n; b++) {
      all.set(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes.subarray(b * BLOCK, (b + 1) * BLOCK))), 32 * b);
    }
    var h = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes.length ? all : new Uint8Array(0)));
    return Array.prototype.map.call(h, function (x) { return ("0" + x.toString(16)).slice(-2); }).join("");
  }

  // ------------------------------------------------------------------ the band website
  async function api(path, body, signal) {
    var opts = {method: body ? "POST" : "GET", headers: {"X-Kobo-Key": get("key", "")}, cache: "no-store"};
    if (body) { opts.headers["Content-Type"] = "application/json"; opts.body = JSON.stringify(body); }
    if (signal) opts.signal = signal;      // the games lobby stops waiting for a held question
    var r;
    try { r = await fetch(W.api + path, opts); }
    catch (e) { if (e && e.name === "AbortError") throw e; var off = new Error("No signal: the band website can't be reached just now."); off.offline = true; throw off; }
    var d = await r.json().catch(function () { return {}; });
    if (!r.ok || d.status !== "success") {
      var err = new Error(d.message || ("The band website answered " + r.status + "."));
      err.code = d.code; err.status = r.status; err.data = d;
      if (d.code === "signed_out") { signedOut(); }
      // (29 Dec) the website doesn't know this device, but nobody removed it: everything here stays and still plays
      if (d.code === "unknown_device" && !get("again", false)) { put("again", true); if (S.view === "home") showHome(); }
      throw err;
    }
    if (get("again", false)) put("again", null);
    return d;
  }

  async function signedOut() {
    if (window.WRGames) WRGames.stop();
    ["key", "kobo", "code", "name", "player", "part", "kept", "declined", "chat", "game_pending", "again"].forEach(function (k) { put(k, null); });
    await clearAll();
    S.sync = null;
    S.msg = "This Web Reader has been signed out of the band website. Type the band password (or a new setup " +
      "code) to use it again.";
    S.msgKind = "warn";
    closeReader();
    showSignIn();
  }

  async function clearAll() {
    if (!hasCaches()) return;
    try { await caches.delete(MUSIC); await caches.delete(DATA); } catch (e) {}
  }

  // ------------------------------------------------------------------ the last sync answer, kept on the device
  async function saveSync(d) {
    S.sync = d;
    if (!hasCaches()) return;
    try {
      var c = await caches.open(DATA);
      await c.put(SYNC_KEY, new Response(JSON.stringify(d), {headers: {"Content-Type": "application/json"}}));
    } catch (e) {}
  }
  async function loadSync() {
    if (!hasCaches()) return null;
    try { var c = await caches.open(DATA); var r = await c.match(SYNC_KEY); return r ? await r.json() : null; }
    catch (e) { return null; }
  }

  // ------------------------------------------------------------------ parts
  // Every part this name has, across the ensembles: [{id "ens\nfolder", ens, ensName, folder, name}]
  function allParts() {
    var out = [];
    ((S.sync && S.sync.ensembles) || []).forEach(function (e) {
      (e.parts || []).forEach(function (p) {
        out.push({id: e.id + "\n" + p.folder, ens: e.id, ensName: e.name, folder: p.folder, name: p.name});
      });
    });
    return out;
  }
  function partById(id) { return allParts().filter(function (p) { return p.id === id; })[0] || null; }
  function current() { return partById(get("part", "")); }
  function kept() { return get("kept", []); }
  // Parts this player was offered on this device and turned down (Band Sync Tool's name_choices false).
  function declined() { return get("declined", []); }
  // Parts the player has that this device hasn't asked about yet: nothing of them downloads until they're answered.
  function newParts() {
    var k = kept(), d = declined();
    return allParts().filter(function (p) { return k.indexOf(p.id) < 0 && d.indexOf(p.id) < 0; });
  }
  function keep(id) { var k = kept().filter(function (x) { return x !== id; }); k.unshift(id); put("kept", k); }
  function choosePart(id) {
    put("part", id); keep(id);
    put("declined", declined().filter(function (x) { return x !== id; }));
  }
  function manyEnsembles() {
    var seen = {};
    allParts().forEach(function (p) { seen[p.ens] = 1; });
    return Object.keys(seen).length > 1;
  }
  function partLabel(p) { return p ? p.name + (manyEnsembles() ? " · " + p.ensName : "") : "Choose a part"; }

  function ensemble(id) { return ((S.sync && S.sync.ensembles) || []).filter(function (e) { return e.id === id; })[0] || null; }

  // (9 Dec) A band setlist deleted from this device stays off it until the next sync (as on a Kobo, where a sync
  // builds it again while it's still on the website): localStorage "wr.hidden" = ["<ens>\n<title in lower case>"].
  function hiddenKey(ens, title) { return ens + "\n" + String(title).toLowerCase(); }
  function isHidden(ens, title) { return get("hidden", []).indexOf(hiddenKey(ens, title)) >= 0; }

  // The setlists with this part in them, A–Z.
  function setlistsFor(p) {
    var e = p && ensemble(p.ens);
    if (!e || !e.setlists) return [];
    return e.setlists.filter(function (s) { return s.parts && s.parts[p.folder] && !isHidden(p.ens, s.title); })
      .sort(function (a, b) { return sortKey(a.title) < sortKey(b.title) ? -1 : 1; });
  }

  // The music files one setlist needs for one part: [{ens, folder, file, size, hash, key}]
  function filesFor(p, s) {
    var e = ensemble(p.ens), out = [], seen = {};
    ((s.parts[p.folder] || {}).files || []).forEach(function (x) {
      if (x.missing || x.divider || !x.file) return;
      var folder = String(x.folder || p.folder), lib = ((e.library || {})[folder]) || [];
      var hit = lib.filter(function (l) { return l.file === x.file; })[0];
      if (!hit) return;
      var key = musicKey(p.ens, folder, x.file, hit.hash);
      if (seen[key]) return;
      seen[key] = 1;
      out.push({ens: p.ens, folder: folder, file: x.file, size: hit.size, hash: hit.hash, key: key});
    });
    return out;
  }
  function musicKey(ens, folder, file, hash) {
    return "/reader/_music/" + encodeURIComponent(ens) + "/" + encodeURIComponent(folder) + "/" +
      encodeURIComponent(file) + "?h=" + encodeURIComponent(hash || "");
  }

  async function missingFiles(files) {
    if (!hasCaches()) return files.slice();
    var c = await caches.open(MUSIC), out = [];
    for (var i = 0; i < files.length; i++) if (!(await c.match(files[i].key))) out.push(files[i]);
    return out;
  }


  // ------------------------------------------------------------------ annotations (9 Dec)
  // The player's annotations, the same records the website and the Kobos keep (bmm/annotations.py): one per music
  // file, {pages: {"1": [ops]}, removed: {id: time}, size, hash}, ops in points on the page as shown (y down).
  // Fetched at each sync (annotations-pull, as Band PDF Annotator), drawn over the music; changes made here wait in
  // `pending` (kept on the device) until they're sent (annotations-push), at the next sync or straight after drawing.
  var ANN_KEY = "/reader/_data/annotations.json", A = null, annSaveTimer = null;
  var INK = {saved: "#1E3A8A", unsent: "#3B82F6"};
  function annKey(ens, num, file) { return ens + "\n" + num + "\n" + file; }
  async function loadAnn() {
    if (A) return A;
    A = {names: {}, pending: {}, sending: {}};
    if (hasCaches()) {
      try { var c = await caches.open(DATA), r = await c.match(ANN_KEY); if (r) A = Object.assign(A, await r.json()); } catch (e) {}
    }
    // anything that was being sent when the app closed is unsent again
    Object.keys(A.sending || {}).forEach(function (k) { mergePending(k, A.sending[k]); });
    A.sending = {};
    // (9 Dec) each name used here keeps its own records, as on a Kobo, so switching shows them at once, offline too
    if (A.records) { if (A.player) A.names[A.player] = {cursor: A.cursor || "", records: A.records}; delete A.records; delete A.cursor; delete A.player; }
    A.names = A.names || {};
    return A;
  }
  function saveAnn(now) {
    clearTimeout(annSaveTimer);
    var go = async function () {
      if (!A || !hasCaches()) return;
      try {
        var c = await caches.open(DATA);
        await c.put(ANN_KEY, new Response(JSON.stringify(A), {headers: {"Content-Type": "application/json"}}));
      } catch (e) {}
    };
    if (now) return go();
    annSaveTimer = setTimeout(go, 400);
  }
  function mine(who) { who = who || player(); return A.names[who] || (A.names[who] = {cursor: "", records: {}}); }
  function emptyChange(who) { return {player: who || player(), add: {}, remove: []}; }
  function mergePending(k, ch) {
    var p = A.pending[k] || (A.pending[k] = emptyChange(ch.player));
    Object.keys(ch.add || {}).forEach(function (pg) {
      p.add[pg] = (p.add[pg] || []).concat(ch.add[pg].filter(function (o) { return p.remove.indexOf(o.id) < 0; }));
    });
    (ch.remove || []).forEach(function (id) { if (p.remove.indexOf(id) < 0) p.remove.push(id); });
    if (ch.size != null) { p.size = ch.size; p.hash = ch.hash; }
    if (ch.ack) p.ack = true;
  }
  function pendingCount() {
    if (!A) return 0;
    return Object.keys(A.pending).filter(function (k) {
      var p = A.pending[k];
      return p.ack || p.remove.length || Object.keys(p.add).some(function (pg) { return p.add[pg].length; });
    }).length;
  }
  // The ops to show on one page: the record's, less any rubbed out here, plus those drawn here and not sent yet.
  function pageOps(k, page) {
    var out = [];
    if (!A) return out;
    var rec = mine().records[k], pend = A.pending[k], sent = A.sending[k], gone = {};
    [pend, sent].forEach(function (c) { if (c) c.remove.forEach(function (id) { gone[id] = 1; }); });
    if (rec && rec.pages && rec.pages[page]) rec.pages[page].forEach(function (o) {
      if (!gone[o.id] && !(rec.removed && rec.removed[o.id])) out.push({op: o, unsent: false});
    });
    [sent, pend].forEach(function (c) {
      if (c && c.add[page]) c.add[page].forEach(function (o) { if (!gone[o.id]) out.push({op: o, unsent: true}); });
    });
    return out;
  }

  function strokeLine(ctx, pts, w) {
    if (!pts || !pts.length) return;
    ctx.lineWidth = w; ctx.lineCap = "round"; ctx.lineJoin = "round";
    ctx.beginPath(); ctx.moveTo(pts[0][0], pts[0][1]);
    if (pts.length === 1) ctx.lineTo(pts[0][0] + 0.01, pts[0][1]);
    for (var i = 1; i < pts.length; i++) ctx.lineTo(pts[i][0], pts[i][1]);
    ctx.stroke();
  }
  function arrowHead(op) {
    var x1 = op.a[0], y1 = op.a[1], x2 = op.b[0], y2 = op.b[1], ang = Math.atan2(y2 - y1, x2 - x1), head = 10 + 2 * op.w;
    return [0.4887, -0.4887].map(function (d) { return [[x2, y2], [x2 - head * Math.cos(ang - d), y2 - head * Math.sin(ang - d)]]; });
  }
  // Drawn as the website's Annotate page draws them (templates/editor.html drawOp), so they look the same.
  function drawOp(ctx, op, colour) {
    ctx.strokeStyle = ctx.fillStyle = op.t === "erase" ? "rgba(120,120,120,0.35)" : colour;
    if (op.t === "path" || op.t === "erase") strokeLine(ctx, op.pts, op.w);
    else if (op.t === "line") {
      strokeLine(ctx, [op.a, op.b], op.w);
      if (op.arrow) arrowHead(op).forEach(function (l) { strokeLine(ctx, l, op.w); });
    } else if (op.t === "text") {
      ctx.font = "bold " + op.size + "px Helvetica, Arial, sans-serif"; ctx.textBaseline = "alphabetic";
      String(op.text).split("\n").forEach(function (line, i) { ctx.fillText(line, op.x, op.y + op.size * 0.85 + i * op.size * 1.2); });
    }
  }
  function textBox(op) {
    var lines = String(op.text).split("\n"), longest = Math.max.apply(null, lines.map(function (l) { return l.length; }));
    return {x: op.x, y: op.y, w: longest * op.size * 0.6, h: lines.length * op.size * 1.2};
  }
  function segDist(p, a, b) {
    var dx = b[0] - a[0], dy = b[1] - a[1], l2 = dx * dx + dy * dy;
    var t = l2 ? ((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / l2 : 0;
    t = Math.max(0, Math.min(1, t));
    return Math.hypot(p[0] - (a[0] + t * dx), p[1] - (a[1] + t * dy));
  }
  var ERASER = 7;
  function opHit(op, p) {
    if (op.t === "text") {
      var b = textBox(op);
      return p[0] >= b.x - ERASER && p[0] <= b.x + b.w + ERASER && p[1] >= b.y - ERASER && p[1] <= b.y + b.h + ERASER;
    }
    var reach = ERASER + (op.w || 3) / 2, lines = op.t === "path" ? [op.pts] : op.t === "line" ? [[op.a, op.b]].concat(op.arrow ? arrowHead(op) : []) : [];
    for (var j = 0; j < lines.length; j++) {
      var L = lines[j];
      if (L.length === 1 && Math.hypot(p[0] - L[0][0], p[1] - L[0][1]) <= reach) return true;
      for (var i = 1; i < L.length; i++) if (segDist(p, L[i - 1], L[i]) <= reach) return true;
    }
    return false;
  }

  // Every page of music is a sheet: the music canvas with an ink canvas the same size on top.
  function drawInk(sheet, extra) {
    var ink = sheet && sheet._ink;
    if (!ink) return;
    var ctx = ink.getContext("2d");
    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.clearRect(0, 0, ink.width, ink.height);
    if (!get("show_ann", true) && !S.drawing) return;
    ctx.setTransform(sheet._k, 0, 0, sheet._k, 0, 0);
    pageOps(sheet._ann, String(sheet._page)).forEach(function (x) { drawOp(ctx, x.op, x.unsent ? INK.unsent : INK.saved); });
    if (extra) drawOp(ctx, extra, INK.unsent);
  }

  // Fetch the player's records changed since last time (the website's cursor), as Band PDF Annotator does.
  async function pullAnnotations() {
    await loadAnn();
    var got = 0;
    for (var round = 0; round < 50; round++) {
      var me = mine();
      var d = await api("kobo/annotations-pull", {player: player(), cursor: me.cursor || ""});
      if (d.reset) me.records = {};
      (d.records || []).forEach(function (r) { me.records[annKey(r.ensemble, r.num, r.file)] = r; got++; });
      me.cursor = d.cursor || "";
      if (!d.has_more) break;
    }
    saveAnn(true);
    return got;
  }

  // Send what was drawn here. Each piece's change moves to `sending` while it's on its way; anything drawn meanwhile
  // stays in `pending`; a change the website couldn't take goes back to `pending` for next time.
  var pushing = null;
  function pushAnnotations() {
    if (pushing) return pushing;
    pushing = (async function () {
      await loadAnn();
      Object.keys(A.pending).forEach(function (k) {
        var c = A.pending[k];
        if (!c.ack && !c.remove.length && !Object.keys(c.add).some(function (pg) { return c.add[pg].length; })) delete A.pending[k];
      });
      var sent = 0, failed = 0, keys = Object.keys(A.pending);
      while (keys.length) {
        var batch = keys.splice(0, 25), byPlayer = {};
        batch.forEach(function (k) { A.sending[k] = A.pending[k]; delete A.pending[k]; });
        saveAnn(true);
        batch.forEach(function (k) { var who = A.sending[k].player || player(); (byPlayer[who] = byPlayer[who] || []).push(k); });
        for (var who in byPlayer) {
          var ks = byPlayer[who], items = ks.map(function (k) {
            var bits = k.split("\n"), c = A.sending[k];
            return {ensemble: bits[0], num: bits[1], file: bits[2], add: c.add, remove: c.remove, size: c.size, hash: c.hash,
                    ack: !!c.ack};
          });
          var res = null;
          try { res = (await api("kobo/annotations-push", {player: who, items: items})).results || []; }
          catch (e) { ks.forEach(function (k) { mergePending(k, A.sending[k]); delete A.sending[k]; }); saveAnn(true); throw e; }
          ks.forEach(function (k, i) {
            var r = res[i];
            if (r && r.ok) { mine(who).records[k] = r.record; sent++; }
            else if (r && !r.retry) failed++;                       // e.g. no longer this player's part: dropped
            else mergePending(k, A.sending[k]);
            delete A.sending[k];
          });
        }
        saveAnn(true);
      }
      return {sent: sent, failed: failed};
    })();
    pushing.finally(function () { pushing = null; });
    return pushing;
  }

  // ------------------------------------------------------------------ renames (15 Nov rules: player and part folder)
  function applyRenames(list) {
    (list || []).forEach(function (r) {
      if (r.kind === "player" && player().toLowerCase() === String(r.from).toLowerCase()) put("player", r.to);
      if (r.kind === "folder") {
        var from = r.ensemble + "\n" + r.from, to = r.ensemble + "\n" + r.to;
        if (get("part", "") === from) put("part", to);
        put("kept", kept().map(function (x) { return x === from ? to : x; }));
        put("declined", declined().map(function (x) { return x === from ? to : x; }));
      }
    });
  }

  // ------------------------------------------------------------------ sync
  function skipList() {
    // Only the kept parts' music is listed (Band Sync Tool's skip): a much smaller answer.
    var k = kept();
    if (!S.sync) return null;
    var out = {}, any = false;
    allParts().forEach(function (p) {
      if (k.indexOf(p.id) < 0) { (out[p.ens] = out[p.ens] || []).push(p.folder); any = true; }
    });
    return any ? out : null;
  }

  async function syncNow(quiet) {
    if (S.syncing || !player()) return;
    S.syncing = true; S.progress = "Asking the band website what's new…"; S.msg = ""; refresh();
    var note = "";
    try {
      var q = "kobo/sync?player=" + encodeURIComponent(player()) + "&renames_done=" + encodeURIComponent(get("renames_done", 0));
      var skip = skipList();
      if (skip) q += "&skip=" + encodeURIComponent(JSON.stringify(skip));
      var d = await api(q);
      applyRenames(d.renames);
      put("renames_done", d.renames_last || 0);
      put("names", d.names || []);
      if (d.player && d.player !== player()) put("player", d.player);
      // An ensemble whose storage couldn't be read keeps what this device had for it.
      var old = S.sync;
      d.ensembles = (d.ensembles || []).map(function (e) {
        if (e.online === false && old) {
          var was = (old.ensembles || []).filter(function (o) { return o.id === e.id; })[0];
          if (was) { was.online = false; return was; }
        }
        return e;
      });
      await saveSync(d);
      put("last_sync", Date.now());
      put("hidden", null);              // band setlists deleted here come back with a sync, as on a Kobo
      // annotations: what was drawn here goes first, then the player's records come back (as on a Kobo)
      var annNote = "";
      try {
        S.progress = "Annotations…"; refresh();
        var pu = await pushAnnotations(), pl = await pullAnnotations();
        if (pu.sent) annNote = " Sent annotations on " + pu.sent + (pu.sent === 1 ? " piece." : " pieces.");
        if (pu.failed) annNote += " " + pu.failed + " couldn't be sent (that part isn't set up for you any more).";
      } catch (e) { if (e.code === "signed_out") throw e; annNote = " Annotations didn't sync this time."; }
      try { await syncFilters(); } catch (e) { if (e.code === "signed_out") throw e; }
      try { await syncLogos(); } catch (e) { if (e.code === "signed_out") throw e; }
      // (9 Dec) Games: which games the band offers, and their rule files kept for playing with no signal
      if (window.WRGames) { try { await WRGames.afterSync(); } catch (e) { if (e.code === "signed_out") throw e; } }
      settlePart();
      // (8 Dec, John) nothing downloads for parts not yet chosen: ask first, as Kobos do; the answer syncs again.
      if (newParts().length) {
        S.syncing = false; S.progress = "";
        showKeep(true);
        return;
      }
      if (S.firstMusic) waitPop("Getting your music…", "Starting.");
      var res = await downloadKept();
      await tidyMusic();
      note = (res.failed ? res.failed + " pieces couldn't be downloaded: try Sync now again." :
        res.got ? "Downloaded " + res.got + (res.got === 1 ? " piece." : " pieces.") : "Everything is up to date.") + annNote;
      if (!quiet || res.failed || res.got || annNote) { S.msg = note; S.msgKind = res.failed ? "warn" : ""; }
    } catch (e) {
      if (e.code === "unknown_player") { put("player", ""); S.msg = e.message; S.msgKind = "warn"; }
      else if (e.code !== "signed_out" && e.code !== "unknown_device" && !(quiet && e.offline)) {
        S.msg = e.offline ? "No signal: using the music already on this device." : "Sync didn't finish: " + e.message;
        S.msgKind = "warn";
      }
    } finally {
      S.syncing = false; S.progress = "";
      if (!get("key", "")) { closePop(); return; }
      if (S.pop === "keep" || S.pop === "who") return;
      if (S.pop === "wait") {
        var big = S.firstMusic;
        S.firstMusic = false;
        if (!player()) { closePop(); showWho(); return; }
        if (big && S.msgKind !== "warn") {
          S.msg = ""; showHome();
          donePop("Your music is ready", "It's on this device now, so it plays with no signal too. Tap a setlist to open it.");
          S.msg = ""; return;
        }
        closePop();
      }
      if (!player()) showWho(); else refresh();
    }
  }

  // After a sync: a part that's gone is dropped; the part shown on Home is always a kept one (never picked by itself
  // from parts the player hasn't chosen to keep).
  function settlePart() {
    var ids = allParts().map(function (p) { return p.id; });
    put("kept", kept().filter(function (x) { return ids.indexOf(x) >= 0; }));
    put("declined", declined().filter(function (x) { return ids.indexOf(x) >= 0; }));
    if (kept().indexOf(get("part", "")) < 0) put("part", kept()[0] || null);
  }

  // Which parts this device keeps: a tick list with a tick and a cross in the top bar (as Band Sync Tool's "keep these
  // parts" screen; never a row of the list). afterSync = asked because a sync found parts not answered yet.
  // A name but no parts kept yet (the app was closed at the parts pop-up, or the name was kept): ask again.
  function askPartsIfNone() {
    if (!player() || kept().length) return false;
    if (S.sync && allParts().length) { showKeep(false); return true; }
    if (!S.sync && navigator.onLine) { waitPop("Finding " + player() + "'s parts…", "Asking the band website."); syncNow(); return true; }
    return false;
  }

  function showKeep(afterSync) {
    backdrop();
    S.pop = "keep";
    var parts = allParts(), k = kept(), fresh = newParts().map(function (p) { return p.id; });
    var first = !k.length;                       // nothing kept yet: a part must be chosen, no way round it
    var ticked = {};
    k.forEach(function (id) { ticked[id] = true; });
    var groups = {};
    parts.forEach(function (p) { (groups[p.ensName] = groups[p.ensName] || []).push(p); });
    var html = "";
    Object.keys(groups).sort().forEach(function (g) {
      if (manyEnsembles()) html += '<div class="wr-head">' + esc(g) + "</div>";
      groups[g].forEach(function (p) {
        var n = setlistsFor(p).length;
        html += '<button class="wr-row tick" data-id="' + esc(p.id) + '"><span class="box" aria-hidden="true"></span>' +
          '<span class="name">' + esc(p.name) + "<small>" + n + (n === 1 ? " setlist" : " setlists") +
          (k.length && fresh.indexOf(p.id) >= 0 ? ' · <b class="new">new</b>' : "") + "</small></span></button>";
      });
    });
    var who = '<p class="small">' + esc(player()) + ' · <a href="#" id="k-who">Not you? Change</a></p>';
    if (!parts.length) {
      var e = popup("<h2>No parts yet</h2><p>No parts have been set up for " + esc(player()) + " yet. Ask the band's " +
        "librarian to add you, then tap Sync now.</p>" + who + '<button class="wr-btn go wide" id="k-ok">OK</button>');
      S.pop = "keep";
      e.querySelector("#k-who").onclick = function (ev) { ev.preventDefault(); showWho(); };
      e.querySelector("#k-ok").onclick = function () { closePop(); showHome(); };
      return;
    }
    var title = first ? "Which parts do you play?" : afterSync ? "More parts for you" : "Parts on this device";
    var intro = first ? "Tick every part you play. Only their music is downloaded to this device." :
      afterSync ? "There are more parts for " + esc(player()) + " to choose from. Tick the ones to keep on this device." :
      "Tick the parts to keep on this device. Unticking one removes its music from here.";
    var d = popup("<h2>" + title + "</h2><p>" + intro + "</p>" + who +
      '<div class="wr-list pop-list" id="keep-list">' + html + "</div>" +
      '<div class="actions">' + (first ? "" : '<button class="wr-btn" id="k-no">' + (afterSync ? "Not now" : "Cancel") + "</button>") +
      '<button class="wr-btn go" id="k-yes">' + (first ? "Get my music" : "Keep the ticked parts") + "</button></div>", "tall");
    S.pop = "keep";
    function draw() {
      Array.prototype.forEach.call(d.querySelectorAll("#keep-list .wr-row"), function (b) {
        var on = !!ticked[b.getAttribute("data-id")];
        b.classList.toggle("on", on); b.setAttribute("aria-pressed", on ? "true" : "false");
      });
      var any = parts.some(function (p) { return ticked[p.id]; });
      d.querySelector("#k-yes").disabled = first && !any;
    }
    Array.prototype.forEach.call(d.querySelectorAll("#keep-list .wr-row"), function (b) {
      b.onclick = function () { var id = b.getAttribute("data-id"); ticked[id] = !ticked[id]; draw(); };
    });
    draw();
    d.querySelector("#k-who").onclick = function (ev) { ev.preventDefault(); showWho(); };
    var no = d.querySelector("#k-no");
    if (no) no.onclick = function () {
      if (afterSync) { S.msg = "Sync stopped: nothing was changed. You'll be asked about the new parts next time."; S.msgKind = "warn"; }
      closePop(); showHome();
    };
    d.querySelector("#k-yes").onclick = async function () {
      var yes = parts.filter(function (p) { return ticked[p.id]; }).map(function (p) { return p.id; });
      if (!yes.length) {
        if (first) return;
        if (!confirm("No parts ticked: nothing will be downloaded, and these parts won't be asked about " +
          "again on this device. You can choose parts later with Part. Carry on?")) return;
      }
      var gone = k.filter(function (id) { return yes.indexOf(id) < 0; });
      if (gone.length && !confirm("Remove " + gone.map(function (id) { return partLabel(partById(id)); }).join(", ") +
        " from this device? Its music can be downloaded again later.")) return;
      put("kept", k.filter(function (id) { return yes.indexOf(id) >= 0; })
        .concat(yes.filter(function (id) { return k.indexOf(id) < 0; })));
      put("declined", parts.filter(function (p) { return !ticked[p.id]; }).map(function (p) { return p.id; }));
      settlePart();
      closePop();
      if (gone.length) await tidyMusic();
      showHome();
      var adding = yes.some(function (id) { return k.indexOf(id) < 0; });
      if (adding) S.firstMusic = true;          // the download that follows shows its progress in a pop-up
      if (adding || afterSync) syncNow();
    };
  }

  async function downloadKept() {
    var want = [], seen = {};
    kept().forEach(function (id) {
      var p = partById(id);
      if (!p) return;
      setlistsFor(p).forEach(function (s) {
        filesFor(p, s).forEach(function (f) { if (!seen[f.key]) { seen[f.key] = 1; want.push(f); } });
      });
    });
    // (9 Dec) "Download the whole library of my parts": every piece of the kept parts, so the builder has them all
    if (get("whole", false)) libraryFiles().forEach(function (f) { if (!seen[f.key]) { seen[f.key] = 1; want.push(f); } });
    return downloadFiles(want);
  }

  // Downloads what isn't on the device yet: links from the website, music straight from Dropbox.
  async function downloadFiles(files, onStep) {
    var todo = await missingFiles(files), got = 0, failed = 0, done = 0;
    if (!todo.length || !hasCaches()) return {got: 0, failed: 0};
    var c = await caches.open(MUSIC), total = todo.reduce(function (n, f) { return n + (f.size || 0); }, 0), bytes = 0;
    function step() {
      S.progress = "Downloading music: " + done + " of " + todo.length + " (" + mb(bytes) + " of " + mb(total) + ")";
      if (onStep) onStep(done, todo.length); else refresh();
    }
    step();
    var byEns = {};
    todo.forEach(function (f) { (byEns[f.ens] = byEns[f.ens] || []).push(f); });
    for (var ens in byEns) {
      var list = byEns[ens];
      for (var i = 0; i < list.length; i += LINKS_AT_ONCE) {
        var chunk = list.slice(i, i + LINKS_AT_ONCE), links;
        try {
          links = (await api("kobo/links", {player: player(), ensemble: ens,
            files: chunk.map(function (f) { return {folder: f.folder, file: f.file}; })})).files || [];
        } catch (e) {
          if (e.code === "signed_out" || e.offline) throw e;
          failed += chunk.length; done += chunk.length; step(); continue;
        }
        var queue = chunk.map(function (f) {
          var l = links.filter(function (x) { return x.folder === f.folder && x.file === f.file; })[0];
          return {f: f, url: l && l.url};
        });
        async function worker() {
          while (queue.length) {
            var it = queue.shift();
            try {
              if (!it.url) throw new Error("no link");
              var r = await fetch(it.url, {cache: "no-store"});
              if (!r.ok) throw new Error("answered " + r.status);
              var buf = new Uint8Array(await r.arrayBuffer());
              if (buf.length !== it.f.size || (await contentHash(buf)) !== it.f.hash) throw new Error("didn't download properly");
              await c.put(it.f.key, new Response(buf, {headers: {"Content-Type": "application/pdf"}}));
              got++; bytes += buf.length;
            } catch (e) { failed++; }
            done++; step();
          }
        }
        var ws = [];
        for (var w = 0; w < FETCHES_AT_ONCE; w++) ws.push(worker());
        await Promise.all(ws);
      }
    }
    return {got: got, failed: failed};
  }

  // Music no kept part's setlist uses any more (or an older copy of a piece that changed) is removed.
  async function tidyMusic() {
    if (!hasCaches()) return;
    var wanted = {};
    kept().forEach(function (id) {
      var p = partById(id);
      if (p) setlistsFor(p).forEach(function (s) { filesFor(p, s).forEach(function (f) { wanted[f.key] = 1; }); });
    });
    ownFiles().forEach(function (f) { wanted[f.key] = 1; });          // pieces this device's own setlists use stay
    if (get("whole", false)) libraryFiles().forEach(function (f) { wanted[f.key] = 1; });
    try {
      var c = await caches.open(MUSIC), keys = await c.keys();
      for (var i = 0; i < keys.length; i++) {
        var u = new URL(keys[i].url);
        if (!wanted[u.pathname + u.search]) await c.delete(keys[i]);
      }
    } catch (e) {}
  }

  async function storageText() {
    try {
      var est = await navigator.storage.estimate();
      return mb(est.usage || 0) + " used";
    } catch (e) { return ""; }
  }

  // ------------------------------------------------------------------ screens
  function screen(html) { closeReader(); app.innerHTML = html; }
  function msgHtml() {
    return S.msg ? '<div class="note ' + esc(S.msgKind) + '" role="status">' + esc(S.msg) + "</div>" : "";
  }
  function againHtml() {
    return get("again", false) ? '<div class="note warn" role="status">The band website doesn\'t recognise this device any more. ' +
      "Your music and annotations are still here and still work. Sign in again to get new music and send annotations." +
      '<br><button class="wr-btn" id="h-again" style="margin-top:10px">Sign in again</button></div>' : "";
  }
  function logoImg(cls) {
    return '<img class="' + cls + '" src="' + esc(W.siteLogo) + '" alt="" onerror="this.remove()">';
  }

  // Sign in once: the band password (as a Kobo's Band Sync Tool does), or a setup code from the website
  // (Set up a device → The Web Reader). Either way the device gets a key of its own and never keeps the password.
  function showSignIn(useCode) {
    if (!installed()) { showInstall(); return; }
    S.view = "signin";
    var pre = "";
    screen('<div class="wr-screen"><div class="wr-center"><div class="wr-card">' + logoImg("logo") +
      "<h1>" + esc(W.bandName || "The band") + " Web Reader</h1>" + msgHtml() +
      (useCode
        ? "<p>Type the setup code from the band website: <strong>Set up a device → The Web Reader</strong>.</p>" +
          '<form id="f-in"><input class="wr-input" id="secret" autocomplete="off" autocapitalize="characters" ' +
          'spellcheck="false" maxlength="12" placeholder="ABCD-EFGH" aria-label="Setup code" value="' + esc(pre) + '">'
        : "<p>Type the band password once. This device then stays signed in; the password isn't kept on it.</p>" +
          '<form id="f-in"><input class="wr-input pw" id="secret" type="password" autocomplete="current-password" ' +
          'autocapitalize="none" spellcheck="false" aria-label="Band password" placeholder="Band password">') +
      '<button class="wr-btn go wide" type="submit" id="btn-in">Sign in</button></form>' +
      '<p class="small" style="margin-top:14px"><a href="#" id="swap">' +
      (useCode ? "Use the band password instead" : "Have a setup code from the band website? Use it instead") + "</a></p>" +
      (get("key", "") ? '<p class="small"><a href="#" id="notnow">Not now: back to my music</a></p>' : "") +
      '<p class="small muted">' + esc(W.credit || "") + "</p></div></div></div>");
    document.getElementById("swap").onclick = function (ev) { ev.preventDefault(); S.msg = ""; showSignIn(!useCode); };
    var notNow = document.getElementById("notnow");
    if (notNow) notNow.onclick = function (ev) { ev.preventDefault(); S.msg = ""; showHome(); };
    document.getElementById("f-in").onsubmit = async function (ev) {
      ev.preventDefault();
      var b = document.getElementById("btn-in"), secret = document.getElementById("secret").value;
      if (!secret.trim()) return;
      b.disabled = true; b.textContent = "Signing in…";
      try { await signIn(useCode, secret); }
      catch (e) { S.msg = e.message; S.msgKind = "bad"; showSignIn(useCode); }
    };
  }

  // Either way of signing in; on success the device goes straight on (Who are you, or Home and a sync).
  async function signIn(useCode, secret) {
    var d;
    try {
      d = await fetch(W.api + (useCode ? "reader/redeem" : "kobo/register"), {method: "POST",
        headers: {"Content-Type": "application/json"},
        body: JSON.stringify(useCode ? {code: secret, device: deviceGuess()}
                                     : {password: secret, device: deviceGuess(), kind: "web"})});
    } catch (e) { throw new Error("No signal: the band website can't be reached just now."); }
    var j = await d.json().catch(function () { return {}; });
    if (!d.ok || j.status !== "success") throw new Error(j.message || ("The band website answered " + d.status + "."));
    put("again", null);
    put("key", j.key); put("kobo", j.kobo); put("code", j.code); put("name", j.name);
    put("names", j.names || []); put("renames_done", j.renames_last || 0);
    if (j.player) put("player", j.player);
    if (j.band_name) W.bandName = j.band_name;
    S.msg = "";
    try { if (navigator.storage && navigator.storage.persist) navigator.storage.persist(); } catch (e) {}
    if (!player()) showWho();
    else { showHome(); if (!kept().length) waitPop("Finding " + player() + "'s parts…", "Asking the band website."); syncNow(); }
  }

  // (10 Dec, John: a QR code on the practice-room wall, people who don't read instructions) The Web Reader only
  // works as an installed app: opened in a browser tab it shows how to install it and nothing else, so nobody signs
  // in, downloads music or plays from a tab (no offline at gigs, and on iPads a tab's storage isn't the app's).
  function installed() {
    if (window.__wrInstalled) return true;                       // tests
    if (navigator.standalone === true) return true;              // iPhone / iPad Home Screen app
    try {
      return ["standalone", "fullscreen", "minimal-ui"].some(function (m) {
        return matchMedia("(display-mode: " + m + ")").matches;
      });
    } catch (e) { return false; }
  }
  function platform() {
    var u = navigator.userAgent;
    if (/FBAN|FBAV|FB_IAB|Instagram|Line\/|LinkedInApp|Snapchat|MicroMessenger|TikTok/.test(u)) return "inapp";
    var ios = /iPad|iPhone|iPod/.test(u) || (/Macintosh/.test(u) && navigator.maxTouchPoints > 1);
    if (ios) return /CriOS|FxiOS|EdgiOS|OPiOS|GSA\//.test(u) ? "ios-other" : "ios";
    if (/Android/.test(u)) return /SamsungBrowser/.test(u) ? "samsung" : /Firefox/.test(u) ? "android-firefox" : "android";
    if (/Firefox/.test(u)) return "desktop-firefox";
    if (/Macintosh/.test(u) && /Safari/.test(u) && !/Chrome|Chromium|Edg/.test(u)) return "mac-safari";
    return "desktop";
  }
  var installEvent = null, justInstalled = false;
  window.addEventListener("beforeinstallprompt", function (ev) {
    ev.preventDefault(); installEvent = ev;
    if (S.view === "install") showInstall(S.installCode);
  });
  window.addEventListener("appinstalled", function () {
    installEvent = null; justInstalled = true;
    if (S.view === "install") showInstall(S.installCode);
  });

  function showInstall(code) {
    S.view = "install"; S.installCode = code || "";
    var pf = platform(), name = "<strong>Web Reader</strong>", steps, button = "";
    var share = '<span class="wr-ico" aria-hidden="true">' +
      '<svg viewBox="0 0 24 24" width="20" height="20"><path d="M12 3v12M7.5 7.5 12 3l4.5 4.5M5 11v9h14v-9" ' +
      'fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/></svg></span>';
    if (pf === "ios") steps = [
      "Tap " + share + " <strong>Share</strong> (at the bottom of Safari on an iPhone, top right on an iPad; if you " +
        "can't see it, tap <strong>⋯</strong> first).",
      "Scroll down and tap <strong>Add to Home Screen</strong>, then <strong>Add</strong>.",
      "Close Safari and open " + name + " from your Home Screen."];
    else if (pf === "ios-other") steps = [
      "Tap " + share + " <strong>Share</strong> (in Chrome it's in the address bar, top right).",
      "Tap <strong>Add to Home Screen</strong>, then <strong>Add</strong>. Can't see it? Open this page in " +
        "<strong>Safari</strong> instead (Copy the link below, paste it into Safari) and do it there.",
      "Open " + name + " from your Home Screen."];
    else if (pf === "inapp") steps = [
      "This page has opened inside another app, which can't install it. Tap that app's menu (⋯ or ⋮) and choose " +
        "<strong>Open in browser</strong> (or Copy the link below and paste it into Safari or Chrome).",
      "Then follow the steps shown there."];
    else if (pf === "android" || pf === "samsung" || pf === "android-firefox") {
      if (installEvent) button = '<button class="wr-btn go wide" id="btn-install">Install Web Reader</button>';
      steps = [
        installEvent ? "Tap <strong>Install Web Reader</strong> above, then <strong>Install</strong>."
          : pf === "samsung" ? "Tap the menu <strong>≡</strong> (bottom right), then <strong>Add page to</strong> → <strong>Home screen</strong>."
          : "Tap the browser's menu <strong>⋮</strong> (top right), then <strong>Install app</strong> or <strong>Add to Home screen</strong>.",
        "Open " + name + " from your Home screen or app list."];
    } else if (pf === "desktop-firefox") steps = [
      "Firefox can't install it on a computer. Open this page in <strong>Chrome</strong> or <strong>Edge</strong> (Copy the " +
        "link below) and install it there."];
    else if (pf === "mac-safari") steps = [
      "In Safari's menu bar choose <strong>File</strong> → <strong>Add to Dock</strong>, then <strong>Add</strong>.",
      "Open " + name + " from the Dock."];
    else {
      if (installEvent) button = '<button class="wr-btn go wide" id="btn-install">Install Web Reader</button>';
      steps = [
        installEvent ? "Click <strong>Install Web Reader</strong> above, then <strong>Install</strong>."
          : "Click the <strong>install</strong> button at the right-hand end of the address bar (or the browser's menu → " +
            "<strong>Install</strong> / <strong>Apps</strong> → <strong>Install this site as an app</strong>).",
        "Open " + name + " from the window that opens, or later from your apps."];
    }
    var done = justInstalled
      ? '<div class="note ok" role="status"><strong>Installed.</strong> Now open ' + name + " from your Home screen or app " +
        "list (or tap <strong>Open</strong> if your browser offers it). It won't work here in the browser.</div>"
      : "";
    screen('<div class="wr-screen"><div class="wr-center"><div class="wr-card">' + logoImg("logo") +
      "<h1>" + esc(W.bandName || "The band") + " Web Reader</h1>" + done +
      "<p><strong>First, install it on this device.</strong> It only works as an app, so your music is there " +
      "even with no signal.</p>" + button +
      '<ol class="wr-steps">' + steps.map(function (t) { return "<li>" + t + "</li>"; }).join("") + "</ol>" +
      "<p>" + (code ? "The app then signs itself in and gets your music."
                    : "In the app, type the <strong>band password</strong> once. Don't know it? Ask the band.") + "</p>" +
      '<p class="small muted">Already installed? Open ' + name + " from your Home screen or app list, not from here.</p>" +
      '<p class="small"><a href="#" id="copy-link">Copy the link to this page</a></p>' +
      '<p class="small muted">' + esc(W.credit || "") + "</p></div></div></div>");
    var b = document.getElementById("btn-install");
    if (b) b.onclick = async function () {
      if (!installEvent) return;
      var ev = installEvent; installEvent = null;
      try { ev.prompt(); await ev.userChoice; } catch (e) {}
      showInstall(code);
    };
    document.getElementById("copy-link").onclick = async function (ev) {
      ev.preventDefault();
      var link = location.origin + W.base + (code ? "?code=" + encodeURIComponent(code) : "");
      try { await navigator.clipboard.writeText(link); ev.target.textContent = "Copied: " + link; }
      catch (e) { ev.target.textContent = link; }
    };
  }

  async function autoSignIn(code) {
    S.view = "signin";
    screen('<div class="wr-screen"><div class="wr-center"><div class="wr-card">' + logoImg("logo") +
      "<h1>" + esc(W.bandName || "The band") + " Web Reader</h1><p>Signing in…</p></div></div></div>");
    try { history.replaceState(null, "", W.base); } catch (e) {}
    try { await signIn(true, code); }
    catch (e) { S.msg = e.message + " You can type the band password instead."; S.msgKind = "bad"; showSignIn(false); }
  }

  function deviceGuess() {
    var u = navigator.userAgent;
    if (/iPad/.test(u) || (/Macintosh/.test(u) && navigator.maxTouchPoints > 1)) return "iPad";
    if (/iPhone/.test(u)) return "iPhone";
    if (/Android/.test(u)) return "Android";
    return "Web Reader";
  }

  // (10 Dec, John: as idiot-proof as possible) Who are you and which parts are pop-ups that come up by themselves
  // after sign-in and can't be skipped the first time: a name (checked with "You're X?"), then the parts, then the
  // music downloads with a pop-up saying how far it's got.
  function popup(html, cls) {
    closePop();
    var d = document.createElement("div");
    d.className = "wr-dialog wr-pop" + (cls ? " " + cls : "");
    d.id = "wr-pop";
    d.innerHTML = '<div class="wr-card" role="dialog" aria-modal="true">' + html + "</div>";
    document.body.appendChild(d);
    return d;
  }
  function closePop() { var d = document.getElementById("wr-pop"); if (d) d.remove(); S.pop = ""; }
  // Behind a pop-up: Home once there's a name, else the band's name and logo.
  function backdrop() {
    if (player()) { if (S.view !== "home") showHome(); return; }
    S.view = "setup";
    screen('<div class="wr-screen"><div class="wr-center"><div class="wr-card">' + logoImg("logo") +
      "<h1>" + esc(W.bandName || "The band") + " Web Reader</h1><p>Setting up this device…</p></div></div></div>");
  }
  function waitPop(title, text) {
    S.pop = "wait";
    var d = document.getElementById("wr-pop");
    if (d && d.classList.contains("wait")) {
      d.querySelector("h2").textContent = title; d.querySelector(".pop-text").textContent = text || "";
      return;
    }
    popup("<h2>" + esc(title) + '</h2><p class="pop-text">' + esc(text || "") + "</p>" +
      '<div class="pop-spin" aria-hidden="true"></div><p class="small muted">Keep this app open until it\'s finished.</p>', "wait");
    S.pop = "wait";
  }
  function donePop(title, text) {
    S.pop = "done";
    var d = popup("<h2>" + esc(title) + "</h2><p>" + esc(text) + "</p>" +
      '<button class="wr-btn go wide" id="pop-ok">OK</button>');
    S.pop = "done";
    d.querySelector("#pop-ok").onclick = function () { closePop(); showHome(); };
  }

  function showWho() {
    backdrop();
    S.pop = "who";
    var names = get("names", []), me = player(), filter = "";
    var many = names.length > 12;
    var d = popup("<h2>Who are you?</h2><p>Tap your name. This device then gets the music for your parts.</p>" +
      (many ? '<input class="wr-input text" id="who-find" type="search" placeholder="Type to find your name" ' +
        'autocomplete="off" autocapitalize="words" spellcheck="false" aria-label="Find your name">' : "") +
      '<div class="wr-list pop-list" id="who-list"></div>' +
      (me ? '<button class="wr-btn wide" id="who-back">Cancel</button>' : ""), "tall");
    S.pop = "who";
    function draw() {
      var f = filter.trim().toLowerCase();
      var shown = names.filter(function (n) { return !f || n.toLowerCase().indexOf(f) >= 0; });
      d.querySelector("#who-list").innerHTML = names.length ? (shown.length ? shown.map(function (n) {
        return '<button class="wr-row' + (n === me ? " current" : "") + '" data-n="' + esc(n) + '"><span class="name">' +
          esc(n) + "</span>" + (n === me ? '<span class="chip ok">✓</span>' : "") + "</button>";
      }).join("") : '<div class="wr-empty">No name like that. Check the spelling, or ask the band\'s librarian to add you.</div>')
        : '<div class="wr-empty">Getting the names… Check there\'s a signal.</div>';
      Array.prototype.forEach.call(d.querySelectorAll("#who-list .wr-row"), function (b) {
        b.onclick = function () { sure(b.getAttribute("data-n")); };
      });
    }
    var find = d.querySelector("#who-find");
    if (find) find.oninput = function () { filter = find.value; draw(); };
    if (me) d.querySelector("#who-back").onclick = function () { closePop(); showHome(); askPartsIfNone(); };
    draw();
    function sure(n) {
      if (n === me) { closePop(); showHome(); askPartsIfNone(); return; }
      var c = popup("<h2>You're " + esc(n) + "?</h2><p>This device will get " + esc(n) + "'s music and annotations.</p>" +
        '<div class="actions"><button class="wr-btn" id="who-no">No, go back</button>' +
        '<button class="wr-btn go" id="who-yes">Yes, that\'s me</button></div>');
      S.pop = "who";
      c.querySelector("#who-no").onclick = showWho;
      c.querySelector("#who-yes").onclick = function () {
        put("player", n); put("part", null); put("kept", []); put("declined", []); S.sync = null; saveSync(null); clearMusicSoon();
        closePop(); showHome();
        waitPop("Finding " + n + "'s parts…", "Asking the band website.");
        syncNow();
      };
    }
  }
  async function clearMusicSoon() { if (hasCaches()) try { await caches.delete(MUSIC); } catch (e) {} }

  function showParts() {
    S.view = "parts";
    var cur = get("part", ""), k = kept(), parts = allParts().filter(function (p) { return k.indexOf(p.id) >= 0; });
    if (S.sync && !parts.length && allParts().length) { showKeep(false); return; }
    var groups = {};
    parts.forEach(function (p) { (groups[p.ensName] = groups[p.ensName] || []).push(p); });
    var html = "";
    Object.keys(groups).sort().forEach(function (g) {
      if (manyEnsembles()) html += '<div class="wr-head">' + esc(g) + "</div>";
      groups[g].forEach(function (p) {
        var n = setlistsFor(p).length;
        html += '<button class="wr-row' + (p.id === cur ? " current" : "") + '" data-id="' + esc(p.id) + '">' +
          '<span class="name">' + esc(p.name) + "<small>" + n + (n === 1 ? " setlist" : " setlists") + "</small></span>" +
          (p.id === cur ? '<span class="chip ok">✓ Now</span>' : "") + "</button>";
      });
    });
    var more = newParts().length;
    screen('<div class="wr-screen"><header class="wr-top"><button class="wr-btn icon" id="p-back" aria-label="Back">✕</button>' +
      '<div class="title">Part</div><span style="width:56px"></span></header>' +
      '<div class="wr-body" style="flex-direction:column"><div class="wr-list" id="part-list">' +
      (html || '<div class="wr-empty">' + (S.sync ? "No parts have been set up for " + esc(player()) + " yet. Ask the band's librarian." :
        "Sync once with a signal, then your parts are listed here.") + "</div>") + "</div>" +
      (S.sync && allParts().length ? '<button class="wr-btn wide" id="p-keep">Choose which parts this device keeps…' +
        (more ? " (" + more + " new)" : "") + "</button>" : "") +
      "</div></div>");
    document.getElementById("p-back").onclick = showHome;
    if (document.getElementById("p-keep")) document.getElementById("p-keep").onclick = function () { showKeep(false); };
    Array.prototype.forEach.call(document.querySelectorAll("#part-list .wr-row"), function (b) {
      b.onclick = function () { put("part", b.getAttribute("data-id")); showHome(); };
    });
  }

  function showHome() {
    if (window.WRGames) WRGames.stop();      // the games lobby only talks to the website while it's open
    S.view = "home";
    var p = current();
    var list = p ? setlistsFor(p) : [];
    var rows = list.map(function (s, i) {
      var n = (s.pieces || []).filter(function (x) { return String(x).indexOf("@divider:") !== 0; }).length;
      return '<button class="wr-row" data-i="' + i + '"><span class="name">' + esc(s.title) +
        "<small>" + n + (n === 1 ? " piece" : " pieces") + '</small></span><span class="chip" data-st="' + i + '"></span></button>';
    }).join("");
    var own = p ? ownFor(p.ens) : [];
    if (own.length) rows += '<div class="wr-head">My own setlists</div>' + own.map(function (o, i) {
      return '<button class="wr-row" data-o="' + i + '"><span class="name">' + esc(o.title) + "<small>" +
        (function (n) { return n + (n === 1 ? " piece" : " pieces"); })(o.pieces.filter(function (x) { return !isDivider(x); }).length) + ' · on this device only</small></span>' +
        '<span class="chip" data-ost="' + i + '"></span></button>';
    }).join("");
    var empty = !S.sync ? (S.syncing ? "Getting the setlists…" : "Sync once with a signal to get the setlists.") :
      !p ? (newParts().length ? "Choose your parts (Part) to download their setlists." : "Choose your part to see its setlists.") : "No setlists for " + esc(p.name) + " yet.";
    screen('<div class="wr-screen">' +
      '<header class="wr-top"><div class="brand">' + logoImg("") + "<span>" + esc(W.bandName || "Band") + "</span></div>" +
      '<button class="wr-btn" id="h-who"><small>Who are you</small>' + esc(player()) + "</button>" +
      '<button class="wr-btn" id="h-part"><small>Part</small>' + esc(partLabel(p)) + "</button>" +
      '<button class="wr-btn icon" id="h-more" aria-label="More">⋯</button></header>' +
      '<div class="wr-body"><div class="wr-list" id="h-list">' + againHtml() + msgHtml() + (rows || '<div class="wr-empty">' + empty + "</div>") + "</div>" +
      '<div class="wr-tiles">' +
      '<button class="wr-tile" id="h-cloud"><strong>New cloud setlist</strong><span>Shared with the band (needs a signal)</span></button>' +
      '<button class="wr-tile" id="h-new"><strong>New device setlist</strong><span>Just for you (no signal needed)</span></button>' +
      (window.WRGames ? WRGames.tile() : "") +
      "</div></div>" +
      statusRow() + "</div>");
    var again = document.getElementById("h-again");
    if (again) again.onclick = function () { S.msg = ""; showSignIn(); };
    document.getElementById("h-who").onclick = showWho;
    document.getElementById("h-part").onclick = showParts;
    document.getElementById("h-more").onclick = showMore;
    bindStatus();
    document.getElementById("h-new").onclick = function () { showBuilder(); };
    document.getElementById("h-cloud").onclick = function () { showBuilder(null, true); };
    if (window.WRGames) WRGames.bindTile();
    Array.prototype.forEach.call(document.querySelectorAll("#h-list .wr-row"), function (b) {
      var isOwn = b.hasAttribute("data-o"), it = isOwn ? own[+b.getAttribute("data-o")] : list[+b.getAttribute("data-i")];
      b.onclick = function () {
        if (b._held) { b._held = false; return; }
        openSetlist(p, isOwn ? ownAsSetlist(p, it) : it);
      };
      onHold(b, function () { setlistMenu(p, it, isOwn); });
    });
    markSetlists(p, list);
    markOwn(p, own);
  }

  // ------------------------------------------------------------------ the row of boxes along the bottom of Home
  // (10 Dec, John: like Band Home's status row) Wi-Fi, Sync, Battery, Time, and Storage / the device code if chosen
  // in ⋯ → Boxes along the bottom. A browser can't read or set the screen's brightness, or switch Wi-Fi (it only
  // knows online or not), and Safari (iPads, iPhones) doesn't tell pages the battery level, so Battery shows only
  // where the browser does (Chrome on Android and computers). Only Sync is a button.
  var STATUS = [
    {k: "wifi", name: "Wi-Fi", on: true}, {k: "sync", name: "Sync", on: true}, {k: "battery", name: "Battery", on: true},
    {k: "clock", name: "Time", on: true}, {k: "storage", name: "Storage used", on: false},
    {k: "code", name: "This device's code", on: false}];
  function statusShown(k) {
    var mine = get("status_boxes", {});
    if (mine && typeof mine[k] === "boolean") return mine[k];
    return STATUS.filter(function (x) { return x.k === k; })[0].on;
  }
  var ICON = {
    wifi: '<svg viewBox="0 0 24 24"><path d="M2 9a15 15 0 0 1 20 0M5 12.5a10.5 10.5 0 0 1 14 0M8.5 16a5.5 5.5 0 0 1 7 0"/>' +
      '<circle cx="12" cy="19.5" r="1.3" fill="currentColor" stroke="none"/></svg>',
    nowifi: '<svg viewBox="0 0 24 24"><path d="M2 9a15 15 0 0 1 20 0M5 12.5a10.5 10.5 0 0 1 14 0M8.5 16a5.5 5.5 0 0 1 7 0" opacity=".35"/>' +
      '<path d="M4 3l16 18"/></svg>',
    sync: '<svg viewBox="0 0 24 24"><path d="M20 12a8 8 0 1 1-2.4-5.7"/><path d="M20 3v5h-5"/></svg>',
    clock: '<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="9"/><path d="M12 7v5l3.5 2"/></svg>',
    storage: '<svg viewBox="0 0 24 24"><rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 14h18"/>' +
      '<circle cx="17" cy="16.6" r="0.9" fill="currentColor" stroke="none"/></svg>'
  };
  var battery = null;            // {level 0..1, charging} where the browser says
  try {
    if (navigator.getBattery) navigator.getBattery().then(function (b) {
      function note() { battery = {level: b.level, charging: b.charging}; updateStatus(); }
      b.addEventListener("levelchange", note); b.addEventListener("chargingchange", note); note();
    }).catch(function () {});
  } catch (e) {}
  function narrow() { return innerWidth < innerHeight || innerWidth < 700; }
  function clockText() { return new Date().toLocaleTimeString([], {hour: "2-digit", minute: "2-digit"}); }
  function syncText() {
    if (S.syncing) return narrow() ? "Syncing…" : (S.progress || "Syncing…");
    var t = get("last_sync", 0);
    return !t ? "Sync now" : "Synced " + ago(t);
  }
  function statusCell(k) {
    if (k === "wifi") return '<div class="st-box' + (S.online ? "" : " off") + '" id="st-wifi">' + (S.online ? ICON.wifi : ICON.nowifi) +
      '<span class="st-wifi-t">' + (S.online ? "Online" : (narrow() ? "No signal" : "No signal: playing from this device")) + "</span></div>";
    if (k === "sync") return '<button class="st-box st-btn' + (S.syncing ? " busy" : "") + '" id="st-sync" aria-label="Sync now">' +
      ICON.sync + '<span id="st-sync-t">' + esc(syncText()) + "</span></button>";
    if (k === "battery") {
      if (!battery) return "";
      var pc = Math.round(battery.level * 100);
      return '<div class="st-box' + (pc <= 20 && !battery.charging ? " low" : "") + '" id="st-bat"><span class="st-bat"><i style="width:calc(' + pc +
        '% - 4px)"></i><b>' + pc + "%</b></span>" + (battery.charging ? "<span>charging</span>" : "") + "</div>";
    }
    if (k === "clock") return '<div class="st-box" id="st-clock">' + ICON.clock + '<span id="st-clock-t">' + clockText() + "</span></div>";
    if (k === "storage") return '<div class="st-box" id="st-store">' + ICON.storage + '<span id="st-store-t">…</span></div>';
    if (k === "code") return get("code", "") ? '<div class="st-box st-code">Device ' + esc(get("code", "")) + "</div>" : "";
    return "";
  }
  function statusRow() {
    return '<footer class="wr-status" id="h-status">' + STATUS.filter(function (x) { return statusShown(x.k); })
      .map(function (x) { return statusCell(x.k); }).join("") + "</footer>";
  }
  function bindStatus() {
    var b = document.getElementById("st-sync");
    if (b) b.onclick = function () { if (!S.syncing) syncNow(); };
    if (document.getElementById("st-store-t"))
      storageText().then(function (t) { var el = document.getElementById("st-store-t"); if (el) el.textContent = t || "–"; });
  }
  // In place, so a box changing doesn't redraw Home (sync progress, the clock, the battery)
  function updateStatus() {
    var row = document.getElementById("h-status");
    if (!row || S.view !== "home") return;
    var t = document.getElementById("st-sync-t");
    if (t) { t.textContent = syncText(); document.getElementById("st-sync").classList.toggle("busy", !!S.syncing); }
    var c = document.getElementById("st-clock-t");
    if (c) c.textContent = clockText();
    var had = !!document.getElementById("st-bat");
    if (statusShown("battery") && (battery || had)) {
      row.outerHTML = statusRow(); bindStatus();
    }
  }
  setInterval(function () { var c = document.getElementById("st-clock-t"); if (c) c.textContent = clockText();
    var t = document.getElementById("st-sync-t"); if (t && !S.syncing) t.textContent = syncText(); }, 15000);

  function chooseStatus() {
    var d = dialog("<h2>Boxes along the bottom</h2><p>Tap to show or hide each one.</p>" +
      '<div class="wr-list pop-list" id="st-list"></div><button class="wr-btn go wide" id="st-done">Done</button>');
    function draw() {
      d.querySelector("#st-list").innerHTML = STATUS.map(function (x) {
        var note = x.k === "battery" && !battery ? "<small>This device's browser doesn't share the battery level</small>" : "";
        return '<button class="wr-row tick' + (statusShown(x.k) ? " on" : "") + '" data-k="' + x.k + '"><span class="box" aria-hidden="true"></span>' +
          '<span class="name">' + esc(x.name) + note + "</span></button>";
      }).join("");
      Array.prototype.forEach.call(d.querySelectorAll("#st-list .wr-row"), function (b) {
        b.onclick = function () {
          var k = b.getAttribute("data-k"), mine = get("status_boxes", {}) || {};
          mine[k] = !statusShown(k); put("status_boxes", mine);
          draw(); if (S.view === "home") showHome();
        };
      });
    }
    draw();
    d.querySelector("#st-done").onclick = function () { d.remove(); };
  }

  async function markSetlists(p, list) {
    for (var i = 0; i < list.length; i++) {
      var need = await missingFiles(filesFor(p, list[i]));
      var el = document.querySelector('[data-st="' + i + '"]');
      if (!el) return;
      if (!need.length) { el.textContent = "On this device"; el.className = "chip ok"; }
      else { el.textContent = need.length + " to download"; el.className = "chip warn"; }
    }
  }

  // Press and hold (or right-click): the row's own menu, as Band Home's on a Kobo. The tap that ends a hold opens nothing.
  // The click that ends a hold lands on whatever is under the finger by then (the menu's backdrop), so it's swallowed.
  var HOLD_MS = 550, holdQuiet = 0;
  document.addEventListener("click", function (ev) {
    if (Date.now() < holdQuiet) { ev.preventDefault(); ev.stopPropagation(); }
  }, true);
  function onHold(el, fn) {
    var t = null, x0 = 0, y0 = 0;
    function stop() { clearTimeout(t); t = null; }
    el.addEventListener("pointerdown", function (ev) {
      if (ev.button > 0) return;
      el._held = false;
      x0 = ev.clientX; y0 = ev.clientY; stop();
      t = setTimeout(function () { t = null; el._held = true; holdQuiet = Infinity; fn(); }, HOLD_MS);
    });
    el.addEventListener("pointermove", function (ev) { if (t && Math.hypot(ev.clientX - x0, ev.clientY - y0) > 10) stop(); });
    ["pointerup", "pointercancel"].forEach(function (n) {
      el.addEventListener(n, function () { stop(); if (holdQuiet === Infinity) holdQuiet = Date.now() + 300; });
    });
    document.addEventListener("pointerup", function () { if (holdQuiet === Infinity) holdQuiet = Date.now() + 300; });
    el.addEventListener("contextmenu", function (ev) { ev.preventDefault(); if (!el._held) { stop(); fn(); } });
  }

  // The kept parts (other than Home's) this setlist can be opened as: a band setlist's parts kept here, or for one
  // made here every kept part of the ensemble. [{p, s}]
  function otherParts(p, it, own) {
    var out = [];
    kept().forEach(function (id) {
      var q = partById(id);
      if (!q || q.id === p.id || q.ens !== p.ens) return;
      if (own) out.push({p: q, s: ownAsSetlist(q, it)});
      else if (it.parts && it.parts[q.folder]) out.push({p: q, s: it});
    });
    return out.sort(function (a, b) { return a.p.folder < b.p.folder ? -1 : 1; });
  }

  // Band Home's hold menu: Open, Edit a copy…, Change… (one made here), Open another part…, Delete from this device….
  function setlistMenu(p, it, own) {
    var others = otherParts(p, it, own);
    var d = dialog("<h1>" + esc(it.title) + "</h1>" + (own ? '<p class="small muted">Made on this device</p>' : "") +
      '<button class="wr-btn wide" data-a="open">Open</button>' +
      '<button class="wr-btn wide" data-a="copy">Edit a copy…</button>' +
      (own ? '<button class="wr-btn wide" data-a="change">Change…</button>' : "") +
      (others.length ? '<button class="wr-btn wide" data-a="other">Open another part…</button>' : "") +
      '<button class="wr-btn wide" data-a="del">Delete from this device…</button>' +
      '<button class="wr-btn wide" data-a="close">Close</button>');
    d.onclick = async function (ev) {
      var a = ev.target.closest && ev.target.closest("[data-a]");
      if (!a) { if (ev.target === d) d.remove(); return; }
      d.remove();
      var what = a.getAttribute("data-a");
      if (what === "open") openSetlist(p, own ? ownAsSetlist(p, it) : it);
      if (what === "copy" || what === "change") {
        var dr = get("draft", null);
        if (dr && dr.pieces && dr.pieces.length && dr.ens === p.ens &&
            !confirm("Replace the device setlist you were building with this one?")) return;
        showBuilder({ens: p.ens, title: what === "change" ? it.title : freeTitle(p.ens, it.title + " (my copy)"),
                     pieces: (it.pieces || []).slice(), include_title: !!it.include_title,
                     include_index: it.include_index !== false, from: what === "change" ? it.title : ""});
      }
      if (what === "other") showOtherParts(p, it, others);
      if (what === "del") {
        if (!confirm("Delete “" + it.title + "” from this device?\n\n" + (own ? "It was made on this device, so it can't be brought back." :
          "Only this device's copy: the band's music and your annotations aren't touched."))) return;
        if (own) saveOwn(p.ens, ((get("own", {})[player()] || {})[p.ens] || []).filter(function (o) { return o.title !== it.title; }));
        else { var h = get("hidden", []); h.push(hiddenKey(p.ens, it.title)); put("hidden", h); await tidyMusic(); }
        S.msg = "“" + it.title + "” was deleted from this device."; S.msgKind = "";
        showHome();
      }
    };
  }

  // Opens the setlist as another kept part, without changing the part Home shows (as Band Home's Open another part…).
  function showOtherParts(p, it, others) {
    var d = dialog("<h1>Open another part</h1><p class=\"small\">" + esc(it.title) + "</p>" +
      '<div class="wr-list" style="max-height:55vh">' + others.map(function (o, i) {
        return '<button class="wr-row" data-i="' + i + '"><span class="name">' + esc(o.p.name) + "</span></button>";
      }).join("") + '</div><div class="actions"><button class="wr-btn" data-x>Cancel</button></div>');
    d.querySelector("[data-x]").onclick = function () { d.remove(); };
    Array.prototype.forEach.call(d.querySelectorAll("[data-i]"), function (b) {
      b.onclick = function () { var o = others[+b.getAttribute("data-i")]; d.remove(); openSetlist(o.p, o.s); };
    });
  }

  async function markOwn(p, own) {
    for (var i = 0; i < own.length; i++) {
      var s = ownAsSetlist(p, own[i]), need = await missingFiles(filesFor(p, s));
      var gone = s.parts[p.folder].files.filter(function (x) { return x.missing; }).length;
      var el = document.querySelector('[data-ost="' + i + '"]');
      if (!el) return;
      if (need.length) { el.textContent = need.length + " to download"; el.className = "chip warn"; }
      else if (gone) { el.textContent = gone + " not in the music"; el.className = "chip warn"; }
      else { el.textContent = "On this device"; el.className = "chip ok"; }
    }
  }

  // Only the parts that change are redrawn while syncing, so a tap in progress isn't lost.
  function refresh() {
    if (S.pop === "wait" && S.progress) waitPop(document.querySelector("#wr-pop h2").textContent, S.progress);
    if (S.view !== "home") return;
    if (S.syncing && document.getElementById("h-status")) { updateStatus(); return; }
    showHome();
  }

  function dialog(html) {
    var d = document.createElement("div");
    d.className = "wr-dialog";
    d.innerHTML = '<div class="wr-card" role="dialog" aria-modal="true">' + html + "</div>";
    d.addEventListener("click", function (ev) { if (ev.target === d) d.remove(); });
    document.body.appendChild(d);
    return d;
  }

  function showMore() {
    var d = dialog('<button class="wr-btn wide" data-a="sync">Sync now</button>' +
      '<button class="wr-btn wide" data-a="who">Who are you…</button>' +
      '<button class="wr-btn wide" data-a="part">Part…</button>' +
      '<button class="wr-btn wide" data-a="whole">Download the whole library of my parts: ' + (get("whole", false) ? "on" : "off") + "</button>" +
      '<button class="wr-btn wide" data-a="pinch">Pinch and spread: ' + PINCHES.filter(function (q) { return q[0] === pinchMode(); })[0][1] + "…</button>" +
      '<button class="wr-btn wide" data-a="boxes">Boxes along the bottom…</button>' +
      '<button class="wr-btn wide" data-a="ann">Annotations: ' + (get("show_ann", true) ? "shown" : "hidden") + "</button>" +
      '<button class="wr-btn wide" data-a="about">About</button>' +
      '<button class="wr-btn wide" data-a="out">Sign this device out…</button>' +
      '<button class="wr-btn wide" data-a="close">Close</button>');
    d.onclick = async function (ev) {
      var a = ev.target.closest && ev.target.closest("[data-a]");
      if (!a) return;
      d.remove();
      var what = a.getAttribute("data-a");
      if (what === "sync") syncNow();
      if (what === "who") showWho();
      if (what === "part") showParts();
      if (what === "about") showAbout();
      if (what === "boxes") chooseStatus();
      if (what === "pinch") choosePinch();
      if (what === "ann") { put("show_ann", !get("show_ann", true)); }
      if (what === "whole") {
        if (!get("whole", false)) {
          if (!confirm("Download every piece of your parts to this device, not just the ones in setlists? Then every piece " +
            "can go in a device setlist with no signal. It takes more space, and the first sync may take a while. Turn it on?")) return;
          put("whole", true); syncNow();
        } else {
          if (!confirm("Turn it off? Pieces no setlist uses are removed from this device at the next sync.")) return;
          put("whole", false); S.msg = "Only the music your setlists use will be kept, from the next sync."; S.msgKind = ""; showHome();
        }
      }
      if (what === "out") signOutAsk();
    };
  }
  function choosePinch() {
    var d = dialog("<h2>Pinch and spread</h2><p>What two fingers do on the music.</p>" + PINCHES.map(function (q) {
      return '<button class="wr-btn wide" data-p="' + q[0] + '">' + (pinchMode() === q[0] ? "✓ " : "") + q[1] + "</button>";
    }).join("") + '<p class="small muted">Width and split: spread your fingers to make the page fill the width (a sheet with two pages ' +
      "side by side shows one page at a time); pinch them together for the whole page. Each setlist remembers its own. " +
      "Free zoom: zoom in and out as far as you like; a page turn goes back.</p>" +
      '<button class="wr-btn wide" data-p="">Close</button>');
    d.onclick = function (ev) {
      var b = ev.target.closest && ev.target.closest("[data-p]");
      if (!b) return;
      d.remove();
      var v = b.getAttribute("data-p");
      if (v) { setGest("pinch", v); showMore(); }
    };
  }
  async function signOutAsk() {
    if (!confirm("Sign this Web Reader out of the band website and remove its music? It will need the band password or a setup code again.")) return;
    await loadAnn();
    if (pendingCount()) {
      try { await pushAnnotations(); } catch (e) {}
      if (pendingCount() && !confirm("Annotations on " + pendingCount() + " pieces haven't reached the band website yet " +
        "(no signal) and will be lost. Sign out anyway?")) return;
    }
    try { await api("kobo/signout", {}); } catch (e) { if (e.code !== "signed_out" && e.offline) { alert(e.message); return; } }
    if (get("key", "")) await signedOut();
    S.msg = "Signed out."; S.msgKind = ""; showSignIn();
  }

  // Main menu → Exit (John, 12 Dec: KOReader's main menu ends with Exit). Where the browser lets an installed app close
  // itself (Android, computers) it closes; iPads and iPhones never allow it, so it goes Home and says how to close it.
  function exitApp() {
    closeReader(); showHome();
    try { window.close(); } catch (e) {}
    setTimeout(function () {
      var pf = platform(), how;
      if (pf === "ios" || pf === "ios-other") how = "Swipe up from the bottom edge and pause to see your open apps, then swipe the Web Reader up and away.";
      else if (/android|samsung/.test(pf)) how = "Tap the button for your open apps (or swipe up from the bottom and hold), then swipe the Web Reader away.";
      else how = "Close its window as you would any other.";
      var d = popup("<h2>Closing the Web Reader</h2><p>This device doesn't let the app close itself. " + esc(how) + "</p>" +
        '<p class="small muted">Your place in each setlist is kept.</p><button class="wr-btn go wide" id="pop-ok">OK</button>');
      d.querySelector("#pop-ok").onclick = closePop;
    }, 400);
  }

  async function showAbout() {
    var t = await storageText();
    var d = dialog("<h1>Web Reader</h1><p>" + esc(W.bandName || "") + "</p>" +
      '<p class="small">This device: <strong>' + esc(get("name", "")) + "</strong> (code " + esc(get("code", "")) + ")<br>" +
      "Music on this device: " + esc(t || "not known") + "<br>Last synced " + esc(ago(get("last_sync", 0))) + "</p>" +
      '<p class="small">Tap the right or left side of the music, or swipe, to turn the page; tap the middle for the ' +
      "menus, as KOReader's: contents, view settings (zoom, half page turns, two pages), taps and gestures, tools, " +
      "home. A swipe along the top edge locks touch (pedals still work); swipe again or tap the padlock to unlock. " +
      "Corners, as on the band's Kobos: top left the contents, top right the setlist you had open before, bottom right " +
      "draw on the music (all can be changed). A Bluetooth page-turn pedal works too. Press and hold a setlist on " +
      "Home for more (another part, a copy, delete).</p>" +
      '<p class="small muted">Version ' + VERSION + " (" + VERSION_DATE + ")<br>" + esc(W.credit || "") + "</p>" +
      '<button class="wr-btn wide" data-close>Close</button>');
    d.querySelector("[data-close]").onclick = function () { d.remove(); };
  }

  // ------------------------------------------------------------------ device setlists (9 Dec, the offline builder)
  // As Band Offline Setlist Builder on a Kobo: a setlist made from the music already on this device, kept only here
  // (nothing goes to the website), for one player and one ensemble: localStorage "wr.own" = {player: {ens: [{title,
  // pieces [titles | "@divider:<name>"], include_title, include_index, made, updated}]}}. Each part's files are worked
  // out when it's opened, by the website's rule (EnsembleView.piece_entries): every file of the piece in the part's
  // "Also include" folders, then its own folder, by name within a folder, the same file (same hash) once.
  var NUMBERED = /^(.*?)\s+-\s+(\d{1,3})\s+-\s+(\S.*)$/;
  function pieceOf(file) {           // "Piece - NN - Part.pdf" -> "Piece" (Setlist.split_music_name), else null
    var m = NUMBERED.exec(String(file || "").replace(/\.pdf$/i, "").trim());
    return m && m[1].trim() ? m[1].trim().split(/\s+/).join(" ") : null;
  }
  function pkey(t) { return String(t || "").toLowerCase().split(/\s+/).filter(Boolean).join(" "); }
  function isDivider(t) { return String(t).indexOf("@divider:") === 0; }
  function sources(p) {
    var e = ensemble(p.ens), pp = ((e && e.parts) || []).filter(function (x) { return x.folder === p.folder; })[0] || {};
    return (pp.include || []).map(String).concat([p.folder]);
  }
  // Every piece this part's folders hold: {key: {title, files [{ens, folder, file, size, hash, key}]}}
  function catalog(p) {
    var e = ensemble(p.ens), lib = (e && e.library) || {}, out = {};
    sources(p).forEach(function (folder) {
      var seen = {};
      (lib[folder] || []).slice().sort(function (a, b) { return a.file < b.file ? -1 : 1; }).forEach(function (l) {
        var t = pieceOf(l.file);
        if (!t) return;
        var k = pkey(t), c = out[k] || (out[k] = {title: t, files: [], hashes: {}});
        if (l.hash && c.hashes[l.hash]) return;
        if (l.hash) c.hashes[l.hash] = 1;
        c.files.push({ens: p.ens, folder: folder, file: l.file, size: l.size, hash: l.hash,
                      key: musicKey(p.ens, folder, l.file, l.hash)});
      });
    });
    return out;
  }
  async function cachedKeys() {
    var have = {};
    if (!hasCaches()) return have;
    try {
      var ks = await (await caches.open(MUSIC)).keys();
      ks.forEach(function (r) { var u = new URL(r.url); have[u.pathname + u.search] = 1; });
    } catch (e) {}
    return have;
  }
  // Pieces of this part with all their files on this device, A–Z: [{key, title, files}]
  async function piecesHere(p) {
    var cat = catalog(p), have = await cachedKeys(), here = [], away = 0;
    Object.keys(cat).forEach(function (k) {
      var c = cat[k];
      if (c.files.every(function (f) { return have[f.key]; })) here.push({key: k, title: c.title, files: c.files});
      else away++;
    });
    here.sort(function (a, b) { return sortKey(a.title) < sortKey(b.title) ? -1 : 1; });
    return {here: here, away: away};
  }
  // Lengths known from the band's setlists (the Videos sheet), for the builder and the index page.
  function lengthsFor(ens) {
    var out = {}, e = ensemble(ens);
    ((e && e.setlists) || []).forEach(function (s) {
      Object.keys(s.lengths || {}).forEach(function (t) { out[pkey(t)] = s.lengths[t]; });
    });
    return out;
  }

  function ownAll() { return get("own", {}); }
  function ownFor(ens, who) { return ((ownAll()[who || player()] || {})[ens] || []).slice()
    .sort(function (a, b) { return sortKey(a.title) < sortKey(b.title) ? -1 : 1; }); }
  function saveOwn(ens, list) {
    var all = ownAll(), me = all[player()] || (all[player()] = {});
    me[ens] = list;
    put("own", all);
  }
  // A device setlist in the shape of a band one (the sync answer's), for one part, so it opens the same way.
  function ownAsSetlist(p, o) {
    var cat = catalog(p), lens = lengthsFor(p.ens), files = [], lengths = {};
    (o.pieces || []).forEach(function (t) {
      if (isDivider(t)) { files.push({piece: t, divider: t.slice(9)}); return; }
      var c = cat[pkey(t)];
      if (lens[pkey(t)]) lengths[t] = lens[pkey(t)];
      if (!c) { files.push({piece: t, missing: true}); return; }
      c.files.forEach(function (f) {
        var x = {piece: t, file: f.file};
        if (f.folder !== p.folder) x.folder = f.folder;
        files.push(x);
      });
    });
    var parts = {};
    parts[p.folder] = {name: p.name, files: files};
    return {title: o.title, own: true, include_title: !!o.include_title, include_index: o.include_index !== false,
            pieces: o.pieces, lengths: lengths, parts: parts};
  }
  // Files the device setlists of the kept parts use (kept by tidyMusic).
  function ownFiles() {
    var out = [];
    kept().forEach(function (id) {
      var p = partById(id);
      if (p) ownFor(p.ens).forEach(function (o) { out = out.concat(filesFor(p, ownAsSetlist(p, o))); });
    });
    return out;
  }
  // Every piece of the kept parts (the "whole library" setting).
  function libraryFiles() {
    var out = [];
    kept().forEach(function (id) {
      var p = partById(id), cat = p ? catalog(p) : {};
      Object.keys(cat).forEach(function (k) { out = out.concat(cat[k].files); });
    });
    return out;
  }

  // The ensemble's filters (GET /api/kobo/filters), fetched at a sync only when filters_changed differs, kept here.
  var FILT_KEY = "/reader/_data/filters.json", FILT = null;
  async function loadFilters() {
    if (FILT) return FILT;
    FILT = {};
    if (hasCaches()) try { var r = await (await caches.open(DATA)).match(FILT_KEY); if (r) FILT = await r.json(); } catch (e) {}
    return FILT;
  }
  async function syncFilters() {
    await loadFilters();
    var ens = ((S.sync && S.sync.ensembles) || []).filter(function (e) { return e.online !== false; }), changed = false;
    for (var i = 0; i < ens.length; i++) {
      var e = ens[i], was = FILT[e.id];
      if (was && e.filters_changed && was.changed === e.filters_changed) continue;
      try {
        var d = await api("kobo/filters?ensemble=" + encodeURIComponent(e.id));
        FILT[e.id] = {changed: e.filters_changed || "", filters: d.filters || []};
        changed = true;
      } catch (err) { if (err.code === "signed_out" || err.offline) throw err; }
    }
    if (changed && hasCaches()) try {
      await (await caches.open(DATA)).put(FILT_KEY, new Response(JSON.stringify(FILT), {headers: {"Content-Type": "application/json"}}));
    } catch (e) {}
  }

  // The builder: add pieces (search, filters, jump to letter) on one side, the setlist (title, title page, index
  // page, the running order with dividers) on the other; side by side when the device is held sideways, two tabs
  // when upright. Cross = leave (the draft is kept, as on a Kobo), tick = make it.
  // A cloud setlist (9 Dec, Web Reader 1.9.0; Band Online Setlist Builder on a Kobo): the same screens, but every piece
  // of Home's part's ensemble from the website (GET /api/kobo/builder), saved for the whole band (POST /api/kobo/setlist:
  // never over another setlist; a taken title is offered "… V2"), then a sync puts its music on this device.
  var BD = null;
  function blankDraft(p) { return {ens: p.ens, title: "", pieces: [], include_title: false, include_index: true, from: ""}; }
  async function showBuilder(start, cloud) {
    var p = current();
    if (!p || !S.sync) {
      S.msg = cloud ? "Choose your part first: the setlist is made for its ensemble." :
        "Choose your part first: the setlist is made from its music on this device.";
      S.msgKind = "warn"; showHome(); return;
    }
    var key = cloud ? "cdraft" : "draft";
    var d = start || get(key, null);
    if (!d || d.ens !== p.ens) d = blankDraft(p);
    if (cloud) {
      var wait = dialog("<h1>New cloud setlist</h1><p>Getting the band's pieces…</p>"), got;
      try { got = await api("kobo/builder?ensemble=" + encodeURIComponent(p.ens) + "&player=" + encodeURIComponent(player())); }
      catch (e) {
        wait.remove();
        if (e.code === "signed_out") return;
        S.msg = e.offline ? "A cloud setlist needs a signal: it's saved on the band website for every band device. " +
          "With no signal, make a device setlist instead." : e.message;
        S.msgKind = "warn"; showHome(); return;
      }
      wait.remove();
      var lens = {};
      Object.keys(got.lengths || {}).forEach(function (t) { lens[pkey(t)] = got.lengths[t]; });
      BD = {p: p, d: d, cloud: true, key: key, ensName: (got.ensemble && got.ensemble.name) || "",
            here: (got.pieces || []).map(function (t) { return {key: pkey(t), title: t}; }), away: 0,
            filt: got.filters || [], setlists: got.setlists || [], logos: got.logos || [],
            q: "", filters: [], tab: "add", lens: lens};
    } else {
      await loadFilters();
      var have = await piecesHere(p);
      BD = {p: p, d: d, key: key, here: have.here, away: have.away, filt: (FILT[p.ens] || {}).filters || [],
            q: "", filters: [], tab: "add", lens: lengthsFor(p.ens)};
    }
    S.msg = "";
    S.view = "builder";
    if (start) { BD.tab = "set"; saveDraft(); }
    drawBuilder();
    if (start && !cloud) notHere(d.pieces);
  }
  function saveDraft() { if (BD) put(BD.key, BD.d); }
  function drawBuilder() {
    var B = BD, d = B.d, p = B.p;
    screen('<div class="wr-screen bd tab-' + B.tab + '"><header class="wr-top">' +
      '<button class="wr-btn icon" id="b-no" aria-label="Leave the builder">✕</button>' +
      '<div class="title">' + (B.cloud ? "New cloud setlist" : d.from ? "Change “" + esc(d.from) + "”" : "New device setlist") +
      '<small class="sub">' + (B.cloud ? esc(B.ensName || "") + " · for every band device" : esc(partLabel(p)) + " · kept only on this device") + "</small></div>" +
      '<button class="wr-btn icon" id="b-more" aria-label="More">⋯</button>' +
      '<button class="wr-btn icon go" id="b-yes" aria-label="' + (B.cloud ? "Make the setlist for the whole band" : "Make the setlist") + '">✓</button></header>' +
      '<div class="bd-tabs"><button class="wr-btn" data-tab="add">Add pieces</button>' +
      '<button class="wr-btn" data-tab="set" id="b-tab-set">Setlist</button></div>' +
      '<div class="wr-body bd-body">' +
      '<section class="bd-add"><div class="bd-tools"><input class="wr-input text" id="b-q" type="search" placeholder="Search" ' +
      'aria-label="Search the pieces" value="' + esc(B.q) + '"><button class="wr-btn" id="b-filt"></button></div>' +
      '<div class="bd-letters" id="b-letters"></div><div class="wr-list" id="b-pieces"></div></section>' +
      '<section class="bd-set"><input class="wr-input text" id="b-title" placeholder="Setlist title" aria-label="Setlist title" ' +
      'maxlength="80" value="' + esc(d.title) + '"><div class="bd-opts">' +
      '<button class="wr-row tick" id="b-ttl"><span class="box"></span><span class="name">Title page</span></button>' +
      (B.cloud && B.logos.length ? '<button class="wr-row" id="b-logo"' + (d.include_title ? "" : " hidden") + '><span class="name">Logo' +
        "<small>" + esc(d.logo || "No logo") + '</small></span><span class="chip">Change</span></button>' : "") +
      '<button class="wr-row tick" id="b-idx"><span class="box"></span><span class="name">Index page</span></button></div>' +
      '<div class="wr-list" id="b-list"></div><div class="bd-foot"><span id="b-count" class="muted"></span>' +
      '<button class="wr-btn" id="b-div">+ Divider</button></div></section></div></div>');
    document.getElementById("b-no").onclick = function () { saveDraft(); BD = null; showHome(); };
    document.getElementById("b-yes").onclick = B.cloud ? makeCloud : makeOwn;
    if (document.getElementById("b-logo")) document.getElementById("b-logo").onclick = chooseLogo;
    document.getElementById("b-more").onclick = builderMore;
    document.getElementById("b-filt").onclick = chooseFilters;
    document.getElementById("b-div").onclick = function () {
      askLine("Add a divider", "Divider name (e.g. Second half)", function (v) { d.pieces.push("@divider:" + v); changed(true); });
    };
    document.getElementById("b-q").oninput = function (ev) { B.q = ev.target.value; drawPieces(); };
    document.getElementById("b-title").oninput = function (ev) { d.title = ev.target.value; saveDraft(); };
    document.getElementById("b-ttl").onclick = function () {
      d.include_title = !d.include_title; changed();
      var lg = document.getElementById("b-logo");
      if (lg) lg.hidden = !d.include_title;
    };
    document.getElementById("b-idx").onclick = function () { d.include_index = !d.include_index; changed(); };
    Array.prototype.forEach.call(document.querySelectorAll(".bd-tabs [data-tab]"), function (b) {
      b.onclick = function () { B.tab = b.getAttribute("data-tab"); drawBuilder(); };
    });
    drawPieces(); drawSet();
  }
  function changed(scrollEnd) { saveDraft(); drawPieces(); drawSet(scrollEnd); }
  function lenText(t) { var l = BD.lens[pkey(t)]; return l ? " (" + l + ")" : ""; }
  // The pieces offered: all here A–Z, or the chosen filters' items in their files' order (dividers too).
  function offered() {
    var B = BD, byKey = {}, out = [];
    B.here.forEach(function (h) { byKey[h.key] = h; });
    if (B.filters.length) {
      var all = B.filt, seen = {};
      B.filters.forEach(function (name) {
        var f = all.filter(function (x) { return x.name === name; })[0];
        ((f && f.items) || []).forEach(function (it) {
          if (it.divider) out.push({divider: it.divider});
          else if (byKey[pkey(it.piece)] && !seen[pkey(it.piece)]) { seen[pkey(it.piece)] = 1; out.push(byKey[pkey(it.piece)]); }
        });
      });
    } else out = B.here.slice();
    var q = pkey(B.q);
    if (q) out = out.filter(function (x) { return pkey(x.title || x.divider).indexOf(q) >= 0; });
    return out;
  }
  function drawPieces() {
    var B = BD, list = offered(), d = B.d, letters = {};
    var fb = document.getElementById("b-filt");
    if (fb) fb.innerHTML = "<small>Filters</small>" + esc(B.filters.length ? B.filters.join(", ") : "None");
    var pos = {};
    d.pieces.forEach(function (t, i) { if (!isDivider(t)) (pos[pkey(t)] = pos[pkey(t)] || []).push(i + 1); });
    var html = list.map(function (x, i) {
      if (x.divider) return '<button class="wr-row bd-divrow" data-i="' + i + '"><span class="name">Divider: ' + esc(x.divider) +
        '</span><span class="chip">+ Add</span></button>';
      var L = sortKey(x.title).charAt(0).toUpperCase(), at = /[A-Z]/.test(L) ? L : "#", anchor = "";
      if (!B.filters.length && !letters[at]) { letters[at] = 1; anchor = ' id="b-l-' + at + '"'; }
      var p = pos[x.key];
      return '<button class="wr-row" data-i="' + i + '"' + anchor + '><span class="name">' + esc(x.title) +
        '<small>' + esc(lenText(x.title).trim()) + "</small></span>" +
        (p ? '<span class="chip ok">#' + p.join(", #") + "</span>" : '<span class="chip">+ Add</span>') + "</button>";
    }).join("");
    var none = B.cloud && !B.here.length ? "The band website has no pieces for this ensemble yet." :
      !B.here.length ? "None of " + esc(B.p.name) + "'s pieces are on this device yet. Sync with a signal first, or " +
      "turn on <strong>Download the whole library of my parts</strong> (⋯ on Home)." : "Nothing matches.";
    var note = B.away && !B.q && !B.filters.length ? '<div class="note warn small">' + B.away + (B.away === 1 ? " piece isn't" : " pieces aren't") +
      " on this device yet, so " + (B.away === 1 ? "it isn't" : "they aren't") + " listed. To have every piece here, turn on " +
      "<strong>Download the whole library of my parts</strong> (⋯ on Home) and sync.</div>" : "";
    var el = document.getElementById("b-pieces");
    el.innerHTML = note + (html || '<div class="wr-empty">' + none + "</div>");
    Array.prototype.forEach.call(el.querySelectorAll(".wr-row"), function (b) {
      b.onclick = function () {
        var x = list[+b.getAttribute("data-i")];
        d.pieces.push(x.divider ? "@divider:" + x.divider : x.title);
        saveDraft(); drawSet(true);
        b.querySelector(".chip").className = "chip ok";
        b.querySelector(".chip").textContent = x.divider ? "Added" : "#" + d.pieces.reduce(function (a, t, i) {
          return !isDivider(t) && pkey(t) === x.key ? a.concat(i + 1) : a; }, []).join(", #");
      };
    });
    var lt = document.getElementById("b-letters");
    lt.innerHTML = B.filters.length || B.q ? "" : Object.keys(letters).sort().map(function (L) {
      return '<button data-l="' + L + '">' + L + "</button>"; }).join("");
    Array.prototype.forEach.call(lt.querySelectorAll("[data-l]"), function (b) {
      b.onclick = function () { var t = document.getElementById("b-l-" + b.getAttribute("data-l")); if (t) el.scrollTop = t.offsetTop - el.offsetTop; };
    });
  }
  function drawSet(scrollEnd) {
    var d = BD.d, n = 0, secs = 0, all = true;
    var rows = d.pieces.map(function (t, i) {
      var dv = isDivider(t);
      if (!dv) {
        n++;
        var l = BD.lens[pkey(t)], m = /^(\d+):(\d\d)$/.exec(l || "");
        if (m) secs += 60 * +m[1] + +m[2]; else all = false;
      }
      return '<div class="wr-row bd-item' + (dv ? " div" : "") + '"><span class="name">' +
        (dv ? esc(t.slice(9)) : n + ". " + esc(t) + "<small>" + esc(lenText(t).trim()) + "</small>") + "</span>" +
        '<span class="bd-ctl"><button class="wr-btn icon sm" data-up="' + i + '" aria-label="Move up"' + (i ? "" : " disabled") + ">▲</button>" +
        '<button class="wr-btn icon sm" data-down="' + i + '" aria-label="Move down"' + (i < d.pieces.length - 1 ? "" : " disabled") + ">▼</button>" +
        '<button class="wr-btn icon sm" data-x="' + i + '" aria-label="Take out">✕</button></span></div>';
    }).join("");
    var el = document.getElementById("b-list");
    if (!el) return;
    el.innerHTML = rows || '<div class="wr-empty">Tap pieces to add them.</div>';
    el.onclick = function (ev) {
      var b = ev.target.closest && ev.target.closest("button");
      if (!b) return;
      var up = b.getAttribute("data-up"), dn = b.getAttribute("data-down"), x = b.getAttribute("data-x");
      if (up != null && +up > 0) d.pieces.splice(+up - 1, 0, d.pieces.splice(+up, 1)[0]);
      else if (dn != null && +dn < d.pieces.length - 1) d.pieces.splice(+dn + 1, 0, d.pieces.splice(+dn, 1)[0]);
      else if (x != null) d.pieces.splice(+x, 1);
      else return;
      changed();
    };
    if (scrollEnd) el.scrollTop = el.scrollHeight;
    document.getElementById("b-ttl").classList.toggle("on", !!d.include_title);
    document.getElementById("b-idx").classList.toggle("on", d.include_index !== false);
    var mins = Math.floor(secs / 60), s = secs % 60;
    document.getElementById("b-count").textContent = n + (n === 1 ? " piece" : " pieces") +
      (secs ? " · " + (all ? "" : "at least ") + mins + ":" + ("0" + s).slice(-2) : "");
    var tb = document.getElementById("b-tab-set");
    if (tb) tb.textContent = "Setlist (" + n + ")";
  }
  function askLine(title, ph, done, value) {
    var dl = dialog("<h1>" + esc(title) + '</h1><input class="wr-input text" id="ask-v" maxlength="80" placeholder="' + esc(ph) +
      '" value="' + esc(value || "") + '"><div class="actions"><button class="wr-btn" data-x>Cancel</button>' +
      '<button class="wr-btn go" data-ok>Add</button></div>');
    var inp = dl.querySelector("#ask-v");
    setTimeout(function () { inp.focus(); }, 50);
    function ok() { var v = inp.value.trim(); dl.remove(); if (v) done(v); }
    dl.querySelector("[data-x]").onclick = function () { dl.remove(); };
    dl.querySelector("[data-ok]").onclick = ok;
    inp.onkeydown = function (ev) { if (ev.key === "Enter") ok(); };
  }
  function chooseFilters() {
    var B = BD, all = B.filt, on = {};
    B.filters.forEach(function (n) { on[n] = 1; });
    var dl = dialog("<h1>Filters</h1>" + (all.length ? '<p class="small">Tick one or more: only their pieces are listed, in ' +
      "their own order, with their dividers.</p>" : "<p>This ensemble has no filters" +
      (B.cloud || FILT[B.p.ens] ? "" : " on this device yet (they come with a sync)") + ".</p>") +
      '<div class="wr-list" style="max-height:50vh">' + all.map(function (f, i) {
        var n = (f.items || []).filter(function (x) { return x.piece; }).length;
        return '<button class="wr-row tick" data-f="' + i + '"><span class="box"></span><span class="name">' + esc(f.name) +
          "<small>" + n + (n === 1 ? " piece" : " pieces") + "</small></span></button>";
      }).join("") + '</div><div class="actions"><button class="wr-btn" data-none>No filter</button>' +
      '<button class="wr-btn go" data-ok>Done</button></div>');
    function paint() { Array.prototype.forEach.call(dl.querySelectorAll("[data-f]"), function (b) { b.classList.toggle("on", !!on[all[+b.getAttribute("data-f")].name]); }); }
    paint();
    Array.prototype.forEach.call(dl.querySelectorAll("[data-f]"), function (b) {
      b.onclick = function () { var n = all[+b.getAttribute("data-f")].name; on[n] = !on[n]; paint(); };
    });
    dl.querySelector("[data-none]").onclick = function () { B.filters = []; dl.remove(); drawPieces(); };
    dl.querySelector("[data-ok]").onclick = function () {
      B.filters = all.map(function (f) { return f.name; }).filter(function (n) { return on[n]; });
      dl.remove(); B.tab = "add"; drawBuilder();
    };
  }
  function builderMore() {
    var dl = dialog('<button class="wr-btn wide" data-a="load">Start from a setlist…</button>' +
      (BD.cloud ? "" : '<button class="wr-btn wide" data-a="mine">My device setlists…</button>') +
      '<button class="wr-btn wide" data-a="clear">Clear the setlist</button>' +
      '<button class="wr-btn wide" data-a="close">Close</button>');
    dl.onclick = function (ev) {
      var a = ev.target.closest && ev.target.closest("[data-a]");
      if (!a) return;
      dl.remove();
      var what = a.getAttribute("data-a");
      if (what === "clear" && (!BD.d.pieces.length || confirm("Clear the setlist and start again?"))) { BD.d = blankDraft(BD.p); saveDraft(); drawBuilder(); }
      if (what === "load") (BD.cloud ? loadCloudSetlist : loadSetlist)();
      if (what === "mine") myOwn();
    };
  }
  // Start from any setlist (the band's or one made here): its pieces and options, a new title (as on a Kobo).
  function loadSetlist() {
    var p = BD.p, band = setlistsFor(p), own = ownFor(p.ens), rows = [];
    band.forEach(function (s) { rows.push({s: s, label: s.title}); });
    own.forEach(function (o) { rows.push({s: o, own: true, label: o.title}); });
    var dl = dialog("<h1>Start from a setlist</h1>" + (rows.length ? "" : "<p>No setlists here yet.</p>") +
      '<div class="wr-list" style="max-height:55vh">' + rows.map(function (r, i) {
        return (i === band.length && own.length ? '<div class="wr-head">My own setlists</div>' : "") +
          '<button class="wr-row" data-i="' + i + '"><span class="name">' + esc(r.label) + "</span></button>";
      }).join("") + '</div><div class="actions"><button class="wr-btn" data-x>Cancel</button></div>');
    dl.querySelector("[data-x]").onclick = function () { dl.remove(); };
    Array.prototype.forEach.call(dl.querySelectorAll("[data-i]"), function (b) {
      b.onclick = function () {
        var r = rows[+b.getAttribute("data-i")];
        dl.remove();
        if (BD.d.pieces.length && !confirm("Replace the pieces in the builder with “" + r.label + "”?")) return;
        BD.d = {ens: p.ens, title: freeTitle(p.ens, r.label), pieces: (r.s.pieces || []).slice(),
                include_title: !!r.s.include_title, include_index: r.s.include_index !== false, from: ""};
        saveDraft(); BD.tab = "set"; drawBuilder();
        notHere(BD.d.pieces);
      };
    });
  }
  // Says which pieces of a loaded setlist aren't on this device (they'd get a "Not on this device yet" page).
  function notHere(pieces) {
    var missing = pieces.filter(function (t) {
      return !isDivider(t) && !BD.here.some(function (h) { return h.key === pkey(t); }); });
    if (missing.length) alert(missing.length + (missing.length === 1 ? " piece isn't" : " pieces aren't") + " on this device yet: " +
      missing.join(", ") + ". " + (missing.length === 1 ? "It gets" : "They get") + " a “Not on this device yet” page " +
      "unless you take " + (missing.length === 1 ? "it" : "them") + " out.");
  }
  // A device setlist never takes a band setlist's title (John, 9 Dec): it gets " (local)" on the end.
  function bandTitle(ens, t) {
    var e = ensemble(ens);
    return ((e && e.setlists) || []).some(function (s) { return pkey(s.title) === pkey(t); });
  }
  function localTitle(ens, t) { return bandTitle(ens, t) ? t + " (local)" : t; }
  function freeTitle(ens, t) {
    t = localTitle(ens, t);
    var taken = {};
    ownFor(ens).forEach(function (o) { taken[pkey(o.title)] = 1; });
    if (!taken[pkey(t)]) return t;
    var base = t.replace(/\s+V(\d+)$/i, ""), n = 2;
    while (taken[pkey(base + " V" + n)]) n++;
    return base + " V" + n;
  }
  function myOwn() {
    var p = BD.p, own = ownFor(p.ens);
    var dl = dialog("<h1>My device setlists</h1>" + (own.length ? '<p class="small">Kept only on this device, for ' + esc(player()) + ".</p>" :
      "<p>None made on this device yet.</p>") + '<div class="wr-list" style="max-height:55vh">' + own.map(function (o, i) {
        return '<div class="wr-row"><span class="name">' + esc(o.title) + "<small>" + o.pieces.filter(function (t) { return !isDivider(t); }).length +
          ' pieces</small></span><button class="wr-btn" data-e="' + i + '">Change</button><button class="wr-btn" data-d="' + i + '">Delete</button></div>';
      }).join("") + '</div><div class="actions"><button class="wr-btn" data-x>Close</button></div>');
    dl.onclick = function (ev) {
      var b = ev.target.closest && ev.target.closest("button");
      if (!b) { if (ev.target === dl) dl.remove(); return; }
      if (b.hasAttribute("data-x")) { dl.remove(); return; }
      var e = b.getAttribute("data-e"), x = b.getAttribute("data-d");
      if (e != null) {
        var o = own[+e];
        dl.remove();
        if (BD.d.pieces.length && !confirm("Replace the pieces in the builder with “" + o.title + "”?")) return;
        BD.d = {ens: p.ens, title: o.title, pieces: o.pieces.slice(), include_title: !!o.include_title,
                include_index: o.include_index !== false, from: o.title};
        saveDraft(); BD.tab = "set"; drawBuilder();
      }
      if (x != null) {
        var t = own[+x].title;
        if (!confirm("Delete “" + t + "” from this device? It can't be brought back.")) return;
        saveOwn(p.ens, (get("own", {})[player()] || {})[p.ens].filter(function (o) { return o.title !== t; }));
        if (BD.d.from === t) BD.d.from = "";
        saveDraft(); dl.remove(); myOwn();
      }
    };
  }
  // Title-page logos (the sync answer's setlists carry logo {name, size, hash}): kept in wr-data by fingerprint, so
  // they show with no signal; fetched at each sync for the kept parts' setlists, or when a setlist opens.
  var LOGO_PREFIX = "/reader/_logos/", logoURLs = {};
  async function logoURL(logo, fetchIfMissing) {
    if (!logo || !logo.name) return "";
    var key = LOGO_PREFIX + encodeURIComponent(logo.hash || logo.name) + ".png";
    if (logoURLs[key]) return logoURLs[key];
    var blob = null;
    if (hasCaches()) try { var r = await (await caches.open(DATA)).match(key); if (r) blob = await r.blob(); } catch (e) {}
    if (!blob && fetchIfMissing) {
      try {
        var res = await fetch(W.api + "kobo/logo?name=" + encodeURIComponent(logo.name), {headers: {"X-Kobo-Key": get("key", "")}});
        if (res.ok) {
          blob = await res.blob();
          if (hasCaches()) try { await (await caches.open(DATA)).put(key, new Response(blob, {headers: {"Content-Type": "image/png"}})); } catch (e) {}
        }
      } catch (e) {}
    }
    if (!blob) return "";
    return (logoURLs[key] = URL.createObjectURL(blob));
  }
  async function syncLogos() {
    var want = {};
    kept().forEach(function (id) {
      var p = partById(id);
      if (p) setlistsFor(p).forEach(function (s) { if (s.include_title && s.logo && s.logo.name) want[s.logo.hash || s.logo.name] = s.logo; });
    });
    var keys = Object.keys(want);
    for (var i = 0; i < keys.length; i++) await logoURL(want[keys[i]], true);
  }

  // ---- cloud setlists
  // A free title among the band's setlists: "… V2", "V3"… (as the website's free_title).
  function cloudFree(t) {
    var taken = {};
    BD.setlists.forEach(function (s) { taken[pkey(s.title)] = 1; });
    if (!taken[pkey(t)]) return t;
    var m = /^(.*?)\s+V(\d+)$/i.exec(t), base = m ? m[1] : t, n = m ? +m[2] + 1 : 2;
    while (taken[pkey(base + " V" + n)]) n++;
    return base + " V" + n;
  }
  function loadCloudSetlist() {
    var all = BD.setlists.slice().sort(function (a, b) {
      if ((a.status === "archived") !== (b.status === "archived")) return a.status === "archived" ? 1 : -1;
      return sortKey(a.title) < sortKey(b.title) ? -1 : 1;
    });
    var firstOld = -1;
    all.forEach(function (s, i) { if (firstOld < 0 && s.status === "archived") firstOld = i; });
    var dl = dialog("<h1>Start from a setlist</h1>" + (all.length ? "" : "<p>The band has no setlists for this ensemble yet.</p>") +
      '<div class="wr-list" style="max-height:55vh">' + all.map(function (s, i) {
        return (i === firstOld ? '<div class="wr-head">Archived</div>' : "") + '<button class="wr-row" data-i="' + i + '"><span class="name">' +
          esc(s.title) + "<small>" + (s.pieces || []).filter(function (t) { return !isDivider(t); }).length + " pieces</small></span></button>";
      }).join("") + '</div><div class="actions"><button class="wr-btn" data-x>Cancel</button></div>');
    dl.querySelector("[data-x]").onclick = function () { dl.remove(); };
    Array.prototype.forEach.call(dl.querySelectorAll("[data-i]"), function (b) {
      b.onclick = function () {
        var s = all[+b.getAttribute("data-i")];
        dl.remove();
        if (BD.d.pieces.length && !confirm("Replace the pieces in the builder with “" + s.title + "”?")) return;
        BD.d = {ens: BD.p.ens, title: cloudFree(s.title), pieces: (s.pieces || []).slice(), include_title: !!s.include_title,
                include_index: s.include_index !== false, logo: s.logo || "", from: ""};
        saveDraft(); BD.tab = "set"; drawBuilder();
      };
    });
  }
  // The title page's logo: the site's logos (GET /api/kobo/logo needs the device key, so they're fetched as pictures here).
  async function chooseLogo() {
    var B = BD, d = B.d;
    var dl = dialog('<h1>Logo on the title page</h1><div class="wr-list bd-logos" style="max-height:55vh">' +
      '<button class="wr-row" data-n=""><span class="name">No logo</span>' + (d.logo ? "" : '<span class="chip ok">✓</span>') + "</button>" +
      B.logos.map(function (l, i) {
        return '<button class="wr-row" data-n="' + i + '"><img alt="" data-img="' + i + '"><span class="name">' + esc(l.name) + "</span>" +
          (d.logo === l.name ? '<span class="chip ok">✓</span>' : "") + "</button>";
      }).join("") + '</div><div class="actions"><button class="wr-btn" data-x>Cancel</button></div>');
    dl.querySelector("[data-x]").onclick = function () { dl.remove(); };
    Array.prototype.forEach.call(dl.querySelectorAll("[data-n]"), function (b) {
      b.onclick = function () {
        var n = b.getAttribute("data-n");
        d.logo = n === "" ? "" : B.logos[+n].name;
        dl.remove(); saveDraft(); drawBuilder();
      };
    });
    for (var i = 0; i < B.logos.length; i++) {
      try {
        var r = await fetch(W.api + "kobo/logo?name=" + encodeURIComponent(B.logos[i].name), {headers: {"X-Kobo-Key": get("key", "")}});
        var img = dl.querySelector('[data-img="' + i + '"]');
        if (r.ok && img) img.src = URL.createObjectURL(await r.blob());
      } catch (e) {}
    }
  }
  async function makeCloud(asTitle) {
    var B = BD, d = B.d, title = (typeof asTitle === "string" ? asTitle : d.title || "").trim().replace(/\s+/g, " ");
    if (!d.pieces.some(function (t) { return !isDivider(t); })) { alert("Add some pieces first."); return; }
    if (!title) { B.tab = "set"; drawBuilder(); alert("Give the setlist a title."); var ti = document.getElementById("b-title"); if (ti) ti.focus(); return; }
    var wait = dialog("<h1>Making the setlist</h1><p>Saving it on the band website for every band device…</p>"), out;
    try {
      out = await api("kobo/setlist", {player: player(), ensemble: B.p.ens, title: title, pieces: d.pieces.slice(),
        include_title: !!d.include_title, include_index: d.include_index !== false, logo: d.include_title && d.logo ? d.logo : null});
    } catch (e) {
      wait.remove();
      if (e.code === "signed_out") return;
      if (e.code === "exists") {
        var sug = (e.data && e.data.suggest) || cloudFree(title);
        var q = dialog("<h1>That title is taken</h1><p>" + esc(e.message) + '</p><div class="actions">' +
          '<button class="wr-btn" data-x>Change the title myself</button><button class="wr-btn go" data-ok>Save it as “' + esc(sug) + "”</button></div>");
        q.querySelector("[data-x]").onclick = function () {
          q.remove(); B.tab = "set"; drawBuilder();
          var t = document.getElementById("b-title"); if (t) { t.focus(); t.select(); }
        };
        q.querySelector("[data-ok]").onclick = function () { q.remove(); d.title = sug; saveDraft(); makeCloud(sug); };
        return;
      }
      alert(e.offline ? "No signal: the setlist wasn't saved. It's kept in the builder; try again when there's a signal." : e.message);
      return;
    }
    wait.remove();
    put(B.key, null); BD = null;
    var saved = out.title || title;
    S.msg = out.has_parts === false ?
      "“" + saved + "” is saved for the whole band. " + player() + " has no parts in this ensemble now, so there's nothing of it for this device." :
      "“" + saved + "” is saved for the whole band and is on its way to this device. Other band devices get it at their next sync.";
    var note = S.msg;
    S.msgKind = "";
    showHome();
    if (out.has_parts === false) return;
    await syncNow();                       // clears the message while it works; put it back unless the sync said something
    var done = note.replace(" and is on its way to this device", " and is on this device");
    if (S.msgKind !== "warn") { S.msg = done + (S.msg ? " " + S.msg : ""); S.msgKind = ""; if (S.view === "home") showHome(); }
  }

  function makeOwn() {
    var B = BD, d = B.d, title = localTitle(B.p.ens, (d.title || "").trim().replace(/\s+/g, " "));
    if (!d.pieces.some(function (t) { return !isDivider(t); })) { alert("Add some pieces first."); return; }
    if (!title) { B.tab = "set"; drawBuilder(); alert("Give the setlist a title."); var ti = document.getElementById("b-title"); if (ti) ti.focus(); return; }
    var list = ((get("own", {})[player()] || {})[B.p.ens] || []).slice();
    var clash = list.filter(function (o) { return pkey(o.title) === pkey(title); })[0];
    if (clash && pkey(clash.title) !== pkey(d.from) &&
        !confirm("There's already a device setlist called “" + clash.title + "”. Replace it?")) return;
    var now = Date.now(), was = list.filter(function (o) { return pkey(o.title) === pkey(d.from || title); })[0];
    list = list.filter(function (o) { return pkey(o.title) !== pkey(title) && pkey(o.title) !== pkey(d.from || ""); });
    list.push({title: title, pieces: d.pieces.slice(), include_title: !!d.include_title, include_index: d.include_index !== false,
               made: (was && was.made) || now, updated: now});
    saveOwn(B.p.ens, list);
    put("draft", null); BD = null;
    S.msg = "“" + title + "” is ready on this device, under My own setlists."; S.msgKind = "";
    showHome();
  }

  // ------------------------------------------------------------------ the reader
  // A setlist laid out as the Kobos build it: title page, index page, then each piece's pages, a page for each
  // divider and one for each piece not in this part's music yet.
  async function openSetlist(p, s) {
    if (!p || !s) return;
    var files = filesFor(p, s), need = await missingFiles(files);
    if (need.length) {
      if (!S.online && !navigator.onLine) {
        if (!confirm(need.length + " pieces of this setlist aren't on this device yet, and there's no signal. Open it anyway?")) return;
      } else {
        var d = dialog("<h1>Getting the music</h1><p id='dl-t'>Downloading " + need.length + " pieces…</p>" +
          '<div class="bar"><div id="dl-bar"></div></div>');
        try {
          await downloadFiles(need, function (done, all) {
            var b = document.getElementById("dl-bar"), t = document.getElementById("dl-t");
            if (b) b.style.width = Math.round(100 * done / Math.max(1, all)) + "%";
            if (t) t.textContent = "Downloading " + done + " of " + all + " pieces…";
          });
        } catch (e) { if (e.code === "signed_out") { d.remove(); return; } }
        d.remove();
      }
    }
    var e = ensemble(p.ens), part = s.parts[p.folder] || {}, items = [];
    if (s.include_title) items.push({t: "title"});
    if (s.include_index) items.push({t: "index"});
    var cache = hasCaches() ? await caches.open(MUSIC) : null;
    // A piece's files come one after another; the same piece played twice in a row starts again when one of its files
    // comes round a second time (or it's a "not in the music" entry), so it gets its own index row (9 Dec fix).
    var entries = part.files || [], contents = [], num = 0, lastPiece = null, runFiles = {};
    var loading = dialog("<h1>Opening</h1><p>" + esc(s.title) + "</p>");
    for (var i = 0; i < entries.length; i++) {
      var x = entries[i];
      if (x.divider) { contents.push({div: true, title: x.divider, page: items.length}); items.push({t: "divider", name: x.divider}); lastPiece = null; continue; }
      var fkey = x.file ? (x.folder || "") + "/" + x.file : "";
      var first = x.piece !== lastPiece || !fkey || runFiles[fkey];
      if (first) runFiles = {};
      if (fkey) runFiles[fkey] = 1;
      lastPiece = x.piece;
      if (first) contents.push({n: ++num, title: x.piece, len: (s.lengths || {})[x.piece], page: items.length});
      var f = x.file && filesFor(p, {parts: (function () { var o = {}; o[p.folder] = {files: [x]}; return o; })()})[0];
      var doc = null;
      if (f && cache) {
        try {
          var r = await cache.match(f.key);
          if (r) doc = await pdfjsLib.getDocument({data: new Uint8Array(await r.arrayBuffer()), isEvalSupported: false}).promise;
        } catch (err) { doc = null; }
      }
      if (x.missing || !x.file) items.push({t: "missing", piece: x.piece, why: "Not in the " + (part.name || p.name) + " music yet"});
      else if (!doc) items.push({t: "missing", piece: x.piece, why: "Not on this device yet: sync with a signal"});
      else for (var n = 1; n <= doc.numPages; n++) items.push({t: "pdf", doc: doc, n: n, piece: x.piece,
        ann: annKey(f.ens, f.folder, f.file), size: f.size, hash: f.hash});
    }
    loading.remove();
    await loadAnn();
    if (!items.length) items.push({t: "missing", piece: s.title, why: "Nothing in this setlist for " + (part.name || p.name) + " yet"});
    var key = (s.own ? "own\n" : "") + p.ens + "\n" + p.folder + "\n" + s.title;
    noteRecent({own: !!s.own, ens: p.ens, folder: p.folder, title: s.title});
    var pos = get("pos", {})[key] || 0;
    var logo = s.include_title && s.logo ? await logoURL(s.logo, true) : "";
    startReader({key: key, title: s.title, part: part.name || p.name, ensName: e ? e.name : "", setlist: s, logo: logo,
                 items: items, contents: contents, at: Math.min(pos, items.length - 1)});
  }

  // The setlists opened lately on this device, newest first (localStorage "wr.recent"), for the top-right corner,
  // which opens the one before this, as KOReader's "previous document" on the band's Kobos.
  function sameRecent(a, b) { return a.own === b.own && a.ens === b.ens && a.folder === b.folder && a.title === b.title; }
  function noteRecent(r) {
    put("recent", [r].concat(get("recent", []).filter(function (x) { return !sameRecent(x, r); })).slice(0, 6));
  }
  function openPrevious() {
    var list = get("recent", []);
    for (var i = 1; i < list.length; i++) {
      var r = list[i], q = partById(r.ens + "\n" + r.folder), s = null;
      if (!q) continue;
      if (r.own) { var o = ownFor(r.ens).filter(function (x) { return x.title === r.title; })[0]; s = o && ownAsSetlist(q, o); }
      else s = setlistsFor(q).filter(function (x) { return x.title === r.title; })[0];
      if (s) { openSetlist(q, s); return; }
    }
    flash("There's no previous setlist to go back to yet.");
  }

  function startReader(R) {
    S.view = "reader"; S.reader = R;
    R.renders = {};           // page index -> {w, h, canvas promise}
    R.size = null;
    app.innerHTML = '<div class="rd" id="rd"><div class="rd-page" id="rd-page"></div>' + menuBarHtml(R) +
      '<div class="rd-bar bottom hidden" id="rd-bottom"><button class="wr-btn" id="rd-prev">◀</button>' +
      '<span id="rd-where"></span><div class="progress"><div id="rd-prog"></div></div>' +
      '<button class="wr-btn" id="rd-next">▶</button></div></div>';
    bindMenuBar();
    document.getElementById("rd-prev").onclick = function () { turn(-1); };
    document.getElementById("rd-next").onclick = function () { turn(1); };
    bindTouches(document.getElementById("rd"));
    bindDrawing(document.getElementById("rd-page"));
    wakeLock(true);
    RZ = {s: 1, x: 0, y: 0};
    applyRotation();
    show();
  }

  function closeReader() {
    S.locked = false;
    if (S.drawing) drawMode(false);
    if (!S.reader) return;
    S.reader = null;
    wakeLock(false);
    try { if (screen.orientation && screen.orientation.unlock) screen.orientation.unlock(); } catch (e) {}
  }

  // Touch lock (9 Dec, John): taps, swipes and the corners do nothing until it's unlocked, by the same top-edge swipe
  // or a tap on the padlock shown at the top. Page-turn pedals still turn pages (as the Kobo's buttons do). It's only
  // the page ignoring touches: the device's own edge gestures (home, notifications) always still work.
  var TOP_EDGE = 0.12, hintAt = 0;
  function touchLock(on) {
    S.locked = !!on;
    var rd = document.getElementById("rd");
    if (!rd) return;
    var old = rd.querySelector(".rd-lock");
    if (old) old.remove();
    var warn = rd.querySelector(".rd-warn");
    if (warn) warn.classList.toggle("hidden", S.locked);
    if (!S.locked) { flash("Unlocked"); return; }
    bars(false);
    var b = document.createElement("button");
    b.className = "rd-lock"; b.type = "button"; b.setAttribute("aria-label", "Locked: tap to unlock");
    b.innerHTML = '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 10V7a5 5 0 0 1 10 0v3" fill="none" stroke="currentColor" ' +
      'stroke-width="2.4" stroke-linecap="round"/><rect x="4.5" y="10" width="15" height="11" rx="2.5" fill="currentColor"/></svg>';
    b.onclick = function (ev) { ev.stopPropagation(); touchLock(false); };
    rd.appendChild(b);
    flash("Locked: swipe along the top or tap the padlock to unlock");
  }
  function lockHint() {
    if (Date.now() - hintAt < 4000) return;
    hintAt = Date.now();
    flash("Locked: swipe along the top or tap the padlock to unlock");
  }

  function barsShown() { var t = document.getElementById("rd-top"); return t && !t.classList.contains("hidden"); }
  function bars(on) {
    ["rd-top", "rd-bottom"].forEach(function (id) { var el = document.getElementById(id); if (el) el.classList.toggle("hidden", !on); });
    if (on) { M.stack = []; M.page = 0; drawPanel(); }
  }

  function turn(by) {
    var R = S.reader;
    if (!R) return;
    if (zoomed()) resetZoom(false);
    if (RZ.s > 1.01) { RZ = {s: 1, x: 0, y: 0}; applyReadZoom(); }
    if (stripOn()) { stripTurn(by); return; }   // Half page turns: the pages as one strip, half a page a turn
    if (!S.drawing && step(by)) return;        // a page bigger than the screen: move along it first
    var cur = R.items[R.at];
    if (cur && cur._split && splitOn()) {      // two pages joined side by side: the left half, then the right
      if (by > 0 && R.sub === 0) { R.sub = 1; R.enter = "start"; show(); return; }
      if (by < 0 && R.sub === 1) { R.sub = 0; R.enter = "end"; show(); return; }
    }
    var n = spreadOn() ? 2 : 1;
    var to = Math.max(0, Math.min(R.items.length - 1, R.at + by * n));
    if (to === R.at) { flash(by > 0 ? "End of the setlist" : "Start of the setlist"); return; }
    R.at = to; R.enter = by > 0 ? "start" : "end"; R.sub = by > 0 ? 0 : "last";
    show();
  }
  function goTo(i) {
    var R = S.reader; if (!R) return;
    if (zoomed()) resetZoom(false);
    RZ = {s: 1, x: 0, y: 0};
    R.at = Math.max(0, Math.min(R.items.length - 1, i)); R.enter = "start"; R.sub = 0; R.sf = 0; show();
  }
  // With Fit width (or height) a page can be bigger than the screen: a turn moves down it (or across it) a screen at a
  // time, or half a screen with Half page turns, before going to the next page. As in KOReader a little of the last
  // screen stays in view (5 %).
  function step(by) {
    var R = S.reader, v = R && R.view, o = R && R.off;
    if (!v || !o) return false;
    var mx = Math.max(0, v.W - v.bw), my = Math.max(0, v.H - v.bh), half = viewNow().half;
    var sy = half ? v.bh / 2 : v.bh * 0.95, sx = half ? v.bw / 2 : v.bw * 0.95;
    if (by > 0) {
      if (o.y < my - 1) { o.y = Math.min(my, o.y + sy); place(); return true; }
      if (o.x < mx - 1) { o.x = Math.min(mx, o.x + sx); o.y = 0; place(); return true; }
    } else {
      if (o.y > 1) { o.y = Math.max(0, o.y - sy); place(); return true; }
      if (o.x > 1) { o.x = Math.max(0, o.x - sx); o.y = my; place(); return true; }
    }
    return false;
  }

  // ------------------------------------------------------------------ Half page turns (14 Dec, John)
  // The setlist's pages (each half of a split two-page sheet counting as a page) are one strip, top to bottom, and a turn
  // scrolls it: half a page when a page fits the screen, half a screen when it's bigger (Page width). Half way, the end
  // of one page is at the top of the screen and the start of the next below it. A "unit" is one page of the strip:
  // {i (item), sub (0, or 1 = the right half of a split sheet), e (its rendered sheet), h (its height), split}.
  // R.at / R.sub = the unit at the top of the screen, R.sf = how far down it the screen starts (0–1).
  function stripOn() { var R = S.reader; return !!(R && viewNow().half && !S.drawing && !spreadOn()); }
  function unitH(e) { return parseFloat(e.style.height) || 0; }
  async function unitAt(i, sub) {
    var e = await render(i), sp = !!e._gap;
    return {i: i, sub: sp && sub ? 1 : 0, e: e, h: unitH(e), split: sp};
  }
  async function nextUnit(u) {
    var R = S.reader;
    if (u.split && u.sub === 0) return unitAt(u.i, 1);
    return u.i + 1 < R.items.length ? unitAt(u.i + 1, 0) : null;
  }
  async function prevUnit(u) {
    if (u.split && u.sub === 1) return unitAt(u.i, 0);
    return u.i > 0 ? unitAt(u.i - 1, 1) : null;
  }
  function halfOf(u, bh) { return u.h <= bh + 1 ? u.h / 2 : bh / 2; }
  var stripQueue = Promise.resolve();
  function stripTurn(by) {
    stripQueue = stripQueue.then(function () { return stripStep(by); }).then(function (moved) {
      if (moved === false) flash(by > 0 ? "End of the setlist" : "Start of the setlist");
    }, function () {});
  }
  async function stripStep(by) {
    var R = S.reader;
    if (!R) return null;
    var bh = room().h, u = await unitAt(R.at, R.sub === "last" ? 1 : R.sub), sy = (R.sf || 0) * u.h;
    if (by > 0) {
      // as far as it can go: the last page at the top of the screen (or its bottom at the bottom, when it's bigger)
      var s = halfOf(u, bh), room2 = -sy, w = u;
      for (;;) {
        var nx = await nextUnit(w);
        if (!nx) { room2 += Math.max(0, w.h - bh); break; }
        room2 += w.h; w = nx;
        if (room2 >= s) break;
      }
      var move = Math.min(s, room2);
      if (move < 1) return false;                 // the last page is already on the screen
      sy += move;
      while (sy >= u.h - 0.5) { var n = await nextUnit(u); if (!n) break; sy -= u.h; u = n; }
    } else {
      // back to the stop before: in a page that fits the screen its middle or its top (so the steps line up with the
      // ones forward, even after the end of the setlist), in a bigger page half a screen up
      if (sy < 0.5) { var p0 = await prevUnit(u); if (!p0) return false; u = p0; sy = u.h; }
      if (u.h <= bh + 1) sy = sy > u.h / 2 + 0.5 ? u.h / 2 : 0;
      else {
        sy -= bh / 2;
        while (sy < -0.5) { var p = await prevUnit(u); if (!p) { sy = 0; break; } u = p; sy += u.h; }
      }
    }
    if (S.reader !== R) return null;
    R.at = u.i; R.sub = u.sub; R.sf = sy < 0.5 ? 0 : sy / u.h;
    await show();
    return true;
  }
  // A second copy of a sheet, for when both halves of one split sheet are on the screen at once.
  function cloneSheet(e) {
    var c0 = e.querySelector("canvas"), s2 = document.createElement("div"), c = document.createElement("canvas"), ink = document.createElement("canvas");
    s2.className = e.className; s2.style.width = e.style.width; s2.style.height = e.style.height;
    c.width = c0.width; c.height = c0.height; c.style.width = c0.style.width; c.style.height = c0.style.height;
    c.getContext("2d").drawImage(c0, 0, 0);
    ink.className = "rd-ink"; ink.width = e._ink.width; ink.height = e._ink.height;
    s2.appendChild(c); s2.appendChild(ink);
    ["_k", "_pw", "_ph", "_ann", "_page", "_it", "_gap"].forEach(function (k) { s2[k] = e[k]; });
    s2._ink = ink;
    return s2;
  }
  async function showStrip() {
    var R = S.reader, i = R.at, pos = get("pos", {});
    pos[R.key] = i; put("pos", pos);
    var box = room(), u = await unitAt(i, R.sub === "last" ? 1 : R.sub);
    if (S.reader !== R || R.at !== i) return;
    R.sub = u.sub;
    var sy = Math.round((R.sf || 0) * u.h), units = [u], acc = u.h - sy, w = u;
    while (acc < box.h && (w = await nextUnit(w))) { units.push(w); acc += w.h; }
    if (S.reader !== R || R.at !== i) return;
    var host = document.getElementById("rd-page"), wrap = document.createElement("div"), used = [];
    host.innerHTML = "";
    wrap.className = "rd-view strip";
    units.forEach(function (x) {
      var e = used.indexOf(x.e) >= 0 ? cloneSheet(x.e) : x.e;
      used.push(x.e);
      if (x.split) {
        var W = parseFloat(e.style.width), clip = document.createElement("div");
        clip.className = "rd-half";
        clip.style.width = (x.sub ? W - e._gap : e._gap) + "px"; clip.style.height = e.style.height;
        e.style.left = (x.sub ? -e._gap : 0) + "px";
        clip.appendChild(e); wrap.appendChild(clip);
      } else { e.style.left = ""; wrap.appendChild(e); }
      x.node = e;
    });
    host.appendChild(wrap);
    units.forEach(function (x) {
      if (x.node.classList && x.node.classList.contains("index")) fitIndex(x.node);
      if (x.node._ink) drawInk(x.node);
    });
    var main = units[sy > u.h / 2 && units[1] ? 1 : 0];
    musicChangedNote(main.node);
    R.wrap = wrap; R.stripY = sy;
    place();
    if (S.locked) { var w0 = document.querySelector("#rd .rd-warn"); if (w0) w0.classList.add("hidden"); }
    var it = R.items[main.i], piece = it.piece || it.name || (it.t === "title" ? "Title page" : it.t === "index" ? "Index" : "");
    var wh = document.getElementById("rd-where");
    if (wh) wh.textContent = (piece ? piece + " · " : "") + (main.i + 1) + (main.split ? (main.sub ? " (right half)" : " (left half)") : "") + " / " + R.items.length;
    var pr = document.getElementById("rd-prog");
    if (pr) pr.style.width = Math.round(100 * (main.i + 1) / R.items.length) + "%";
    // the pages either side ready in advance, so a turn is instant
    var last = units[units.length - 1].i;
    for (var k = i - 1; k <= last + 2; k++) if (k >= 0 && k < R.items.length) render(k);
    Object.keys(R.renders).forEach(function (k2) { if (+k2 < i - 2 || +k2 > last + 3) delete R.renders[k2]; });
  }

  function flash(text) {
    var rd = document.getElementById("rd");
    if (!rd) return;
    var m = document.createElement("div");
    m.className = "rd-msg"; m.textContent = text;
    rd.appendChild(m);
    setTimeout(function () { m.remove(); }, 1200);
  }

  function room() {
    var el = document.getElementById("rd-page"), cs = getComputedStyle(el);
    return {w: el.clientWidth - parseFloat(cs.paddingLeft) - parseFloat(cs.paddingRight),
            h: el.clientHeight - parseFloat(cs.paddingTop) - parseFloat(cs.paddingBottom)};
  }

  // The shape of a page the website/Kobo makes itself: the first piece's page, else landscape A5 (as the Kobos).
  async function madeShape(R) {
    if (R.shape) return R.shape;
    var first = R.items.filter(function (it) { return it.t === "pdf"; })[0];
    R.shape = {w: 595, h: 420};
    if (first) { try { var pg = await first.doc.getPage(first.n); var v = pg.getViewport({scale: 1}); R.shape = {w: v.width, h: v.height}; } catch (e) {} }
    return R.shape;
  }

  // How big a page is drawn: the whole page (as before), the page's width or its height (Document → Zoom). Draw mode
  // always shows the whole page. Two pages side by side share the screen's width.
  function scaleTo(w, h, box) {
    var f = S.drawing ? "page" : viewNow().fit;
    var s = f === "width" ? box.w / w : f === "height" ? box.h / h : Math.min(box.w / w, box.h / h);
    return {w: Math.floor(w * s), h: Math.floor(h * s), s: s};
  }
  function spreadOn() {
    var R = S.reader;
    return !!(R && !S.drawing && viewSet().spread && R.items.length > 1 && window.innerWidth > window.innerHeight);
  }
  // Split wide pages in two (Document menu, John 12 Dec): a landscape page holding two portrait pages side by side is
  // shown one half at a time, split where the pages meet. Only pages that really are two pages are split: there must
  // be a strip 35–65 % across that's blank from top to bottom (a real landscape page's staves run across the middle),
  // and each half must be upright. Anything else stays a landscape page.
  // Never in draw mode (the whole page, so annotations go where they belong) or with two pages side by side.
  function splitOn() {
    var m = viewNow().split;
    return !S.drawing && !spreadOn() && (m === "always" || (m === "portrait" && window.innerHeight >= window.innerWidth));
  }
  function isWide(w, h) { return w > h * 1.15; }
  async function findGap(it, pg, v1) {
    if (it._gap !== undefined) return it._gap;
    var gap = 0;
    try {
      var sc = 600 / v1.width, v = pg.getViewport({scale: sc}), c = document.createElement("canvas");
      c.width = Math.floor(v.width); c.height = Math.floor(v.height);
      var ctx = c.getContext("2d"); ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
      await pg.render({canvasContext: ctx, viewport: v}).promise;
      var d = ctx.getImageData(0, 0, c.width, c.height).data, W = c.width, H = c.height;
      var a = Math.floor(W * 0.35), b = Math.ceil(W * 0.65), best = [0, 0], run = 0;
      for (var x = a; x <= b; x++) {
        var dark = 0;
        for (var y = 0; y < H; y++) { var k = (y * W + x) * 4; if (d[k] + d[k + 1] + d[k + 2] < 690) dark++; }
        run = dark <= H * 0.02 ? run + 1 : 0;
        if (run > best[1]) best = [x, run];
      }
      if (best[1] >= Math.max(3, W * 0.008)) {
        var g = (best[0] - (best[1] - 1) / 2 + 0.5) / W;
        // each half no more than a little wider than tall (a portrait page, perhaps tightly cropped)
        if (v1.width * Math.max(g, 1 - g) < v1.height * 1.1) gap = g;   // 1.17.2: near-square halves (tight crops) count too
      }
    } catch (e) {}
    it._gap = gap;
    return gap;
  }
  function pageBox() { var b = room(); return spreadOn() ? {w: Math.floor(b.w / 2), h: b.h} : b; }

  function render(i) {
    var R = S.reader, box = pageBox(), split = splitOn(),
        sizeKey = box.w + "x" + box.h + " " + (S.drawing ? "page" : viewNow().fit) + (split ? " split" : "");
    if (R.size !== sizeKey) { R.size = sizeKey; R.renders = {}; }
    if (R.renders[i]) return R.renders[i];
    var it = R.items[i];
    var job = (async function () {
      if (it.t === "pdf") {
        var pg = await it.doc.getPage(it.n), v1 = pg.getViewport({scale: 1}), f = scaleTo(v1.width, v1.height, box), gap = 0;
        it._split = false;
        if (split && isWide(v1.width, v1.height)) gap = await findGap(it, pg, v1);
        if (gap) {              // two pages side by side: sized so the wider half fits as a page would
          it._split = true;
          var g = scaleTo(v1.width * Math.max(gap, 1 - gap), v1.height, box);
          f = {w: Math.floor(v1.width * g.s), h: Math.floor(v1.height * g.s), s: g.s};
        }
        var dpr = Math.min(window.devicePixelRatio || 1, 3);
        // keep within what a mobile browser will draw (about 16 million pixels a canvas)
        while (f.w * f.h * dpr * dpr > 16e6 && dpr > 1) dpr -= 0.25;
        var v = pg.getViewport({scale: f.s * dpr}), c = document.createElement("canvas");
        c.width = Math.floor(v.width); c.height = Math.floor(v.height);
        c.style.width = f.w + "px"; c.style.height = f.h + "px";
        var ctx = c.getContext("2d");
        ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
        await pg.render({canvasContext: ctx, viewport: v}).promise;
        var sheet = document.createElement("div"), ink = document.createElement("canvas");
        sheet.className = "rd-sheet"; ink.className = "rd-ink";
        sheet.style.width = f.w + "px"; sheet.style.height = f.h + "px";
        ink.width = c.width; ink.height = c.height;
        sheet.appendChild(c); sheet.appendChild(ink);
        sheet._ink = ink; sheet._k = c.width / v1.width; sheet._pw = v1.width; sheet._ph = v1.height;
        sheet._ann = it.ann; sheet._page = it.n; sheet._it = it;
        if (it._split) sheet._gap = Math.round(f.w * gap);
        return sheet;
      }
      var shape = await madeShape(R), f2 = scaleTo(shape.w, shape.h, box), div = document.createElement("div");
      div.className = "rd-made";
      div.style.width = f2.w + "px"; div.style.height = f2.h + "px";
      div.style.fontSize = Math.max(9, Math.round(f2.h / 30)) + "px";
      if (it.t === "title") {
        div.classList.add("title");
        div.innerHTML = "<h1>" + esc(R.title) + "</h1>" + (R.logo ? '<img class="logo" alt="" src="' + esc(R.logo) + '">' : "") +
          "<p>" + esc(R.part) + "</p>" + (R.ensName ? "<p>" + esc(R.ensName) + "</p>" : "");
      } else if (it.t === "index") {
        div.classList.add("index");
        div.innerHTML = "<h2>" + esc(R.title) + "</h2><ol>" + R.contents.map(function (c) {
          return c.div ? '<li class="div">' + esc(c.title) + "</li>" :
            "<li>" + c.n + ".&nbsp; " + esc(c.title) + (c.len ? ' <span class="len">(' + esc(c.len) + ")</span>" : "") + "</li>";
        }).join("") + "</ol>";
      } else if (it.t === "divider") {
        div.classList.add("title");
        div.innerHTML = "<h1>" + esc(it.name) + "</h1>";
      } else {
        div.classList.add("note");
        div.innerHTML = "<h2>" + esc(it.piece) + "</h2><p>" + esc(it.why) + "</p>";
      }
      return div;
    })();
    R.renders[i] = job;
    return job;
  }

  // Index page: always one page, as the Kobos' (bspages.contents_pages): more columns (up to 4), then smaller type, then
  // more columns again with titles shortened. The list is held to the page's height (min-height 0 in the CSS), so
  // anything that doesn't fit spills into a column past the page's edge, which is what's measured here.
  function fitIndex(div) {
    var ol = div.querySelector("ol");
    if (!ol) return;
    var size = parseFloat(div.style.fontSize), cols = 1;
    ol.style.columnCount = ""; div.classList.remove("cut");
    var over = function () { return ol.scrollHeight > ol.clientHeight + 1 || ol.scrollWidth > ol.clientWidth + 1; };
    for (var tries = 0; tries < 80 && over(); tries++) {
      if (cols < 4) cols++;
      else if (size > 7) { size = Math.max(7, size * 0.9); div.style.fontSize = size + "px"; continue; }
      else if (cols < 10) { cols++; div.classList.add("cut"); }
      else if (size > 3) { size = Math.max(3, size * 0.9); div.style.fontSize = size + "px"; continue; }
      else break;
      ol.style.columnCount = cols;
    }
  }

  async function show() {
    var R = S.reader;
    if (!R) return;
    if (stripOn()) return showStrip();
    var i = R.at, pos = get("pos", {}), two = spreadOn() && i + 1 < R.items.length;
    pos[R.key] = i; put("pos", pos);
    var els = [await render(i)];
    if (two) els.push(await render(i + 1));
    if (S.reader !== R || R.at !== i) return;
    var half = !two && els[0]._gap ? true : false;
    if (half) { if (R.sub === "last") R.sub = 1; else if (R.sub !== 1) R.sub = 0; } else R.sub = 0;
    var host = document.getElementById("rd-page"), wrap = document.createElement("div");
    host.innerHTML = "";
    wrap.className = "rd-view" + (two ? " two" : "");
    if (half) {                // one half of a split page: the sheet clipped, so its annotations stay in place
      var e0 = els[0], hw = R.sub ? parseFloat(e0.style.width) - e0._gap : e0._gap, clip = document.createElement("div");
      clip.className = "rd-half";
      clip.style.width = hw + "px"; clip.style.height = e0.style.height;
      e0.style.left = (R.sub ? -e0._gap : 0) + "px";
      clip.appendChild(e0); wrap.appendChild(clip);
    } else els.forEach(function (e) { e.style.left = ""; wrap.appendChild(e); });
    host.appendChild(wrap);
    els.forEach(function (e) {
      if (e.classList && e.classList.contains("index")) fitIndex(e);
      if (e._ink) drawInk(e);
    });
    musicChangedNote(els.filter(musicChanged)[0] || els[0]);
    R.wrap = wrap;
    place(R.enter); R.enter = null;
    var el = els[0];
    if (S.locked) { var w0 = document.querySelector("#rd .rd-warn"); if (w0) w0.classList.add("hidden"); }
    if (S.drawing) drawMode(true);
    var it = R.items[i], piece = it.piece || it.name || (it.t === "title" ? "Title page" : it.t === "index" ? "Index" : "");
    var w = document.getElementById("rd-where");
    if (w) w.textContent = (piece ? piece + " · " : "") + (i + 1) + (two ? "–" + (i + 2) : half ? (R.sub ? " (right half)" : " (left half)") : "") + " / " + R.items.length;
    var pr = document.getElementById("rd-prog");
    if (pr) pr.style.width = Math.round(100 * (i + (two ? 2 : 1)) / R.items.length) + "%";
    // the next pages ready in advance, so a turn is instant
    var n = two ? 2 : 1;
    for (var k2 = i - n; k2 < i + 2 * n; k2++) if (k2 >= 0 && k2 < R.items.length && (k2 < i || k2 >= i + n)) render(k2);
    // keep only the pages near this one
    Object.keys(R.renders).forEach(function (k) { if (+k < i - 2 * n || +k > i + 3 * n) delete R.renders[k]; });
  }

  function showContents() {
    var R = S.reader;
    if (!R) return;
    var here = 0;
    R.contents.forEach(function (c, k) { if (c.page <= R.at) here = k; });
    var d = document.createElement("div");
    d.className = "rd-contents";
    d.innerHTML = '<div class="wr-card"><div class="head"><button class="wr-btn icon" data-x aria-label="Close">✕</button>' +
      '<div class="title">' + esc(R.title) + '</div><span style="width:56px"></span></div><div class="list">' +
      (R.items[0] && R.items[0].t === "title" ? '<button class="wr-row" data-p="0"><span class="name">Title page</span></button>' : "") +
      R.contents.map(function (c, k) {
        return '<button class="wr-row' + (c.div ? " div" : "") + (k === here ? " here" : "") + '" data-p="' + c.page + '">' +
          '<span class="name">' + (c.div ? "" : c.n + ". ") + esc(c.title) + "</span>" +
          (c.len ? '<span class="muted small">' + esc(c.len) + "</span>" : "") + "</button>";
      }).join("") + "</div></div>";
    d.addEventListener("click", function (ev) {
      var t = ev.target.closest && ev.target.closest("[data-p],[data-x]");
      if (ev.target === d || (t && t.hasAttribute("data-x"))) { d.remove(); return; }
      if (t) { d.remove(); bars(false); goTo(+t.getAttribute("data-p")); }
    });
    document.getElementById("rd").appendChild(d);
    var cur = d.querySelector(".here");
    if (cur) cur.scrollIntoView({block: "center"});
  }

  // ------------------------------------------------------------------ view and gesture settings, KOReader-style menus (12 Dec, John)
  // Tapping the middle of the music shows a row of KOReader's own icons (static/reader/icons, from KOReader's mdlight
  // set), in KOReader's order: Navigation · Document (view settings) · Settings (Taps and gestures) · Tools · the band's
  // logo (home) · Main menu. Under the tapped icon a full-width panel of rows, as KOReader's: a tick for what's on, ▸ for
  // a menu inside, pages with chevrons, ‹ back. Settings are kept on this device only: localStorage "wr.view" and "wr.gest".
  var ICONS = "/static/reader/icons/";
  var SPLITS = [["off", "Off"], ["portrait", "When the device is upright"], ["always", "Always"]];
  var VIEW_DEF = {fit: "page", half: false, spread: false, split: "off", lock: "free"};
  var GEST_DEF = {tl: "contents", tr: "previous", br: "draw", zones: "normal", swipe: true, vswipe: false, swipe_rev: false,
                  drag: true, pinch: false, edge_lock: true};
  function withDefaults(def, v) { var o = {}; v = v || {}; Object.keys(def).forEach(function (k) { o[k] = k in v ? v[k] : def[k]; }); return o; }
  function viewSet() { return withDefaults(VIEW_DEF, get("view", {})); }
  function gestSet() { return withDefaults(GEST_DEF, get("gest", {})); }
  // (1.16.0, John 12 Dec) Pinch and spread: "off", "width" (spread = this setlist fills the width and two-page sheets are
  // split, either way round; pinch = the whole page again; kept per setlist in "wr.pz") or "free" (the free zoom of
  // 1.14.0; a stored true/false from before means free/off).
  var PINCHES = [["off", "Off"], ["width", "Width and split"], ["free", "Free zoom"]];
  function pinchMode() { var p = gestSet().pinch; return p === true ? "free" : p === false || !p ? "off" : p; }
  function widthZoomed() { var R = S.reader; return !!(R && pinchMode() === "width" && get("pz", {})[R.key]); }
  function viewNow() {
    var v = viewSet();
    if (widthZoomed()) { v.fit = "width"; v.split = "always"; }
    return v;
  }
  function setWidthZoom(on) {
    var R = S.reader;
    if (!R) return;
    var pz = get("pz", {});
    if (!!pz[R.key] === on) return;
    if (on) pz[R.key] = true; else delete pz[R.key];
    put("pz", pz);
    R.off = null; RZ = {s: 1, x: 0, y: 0}; applyReadZoom(); show();
  }
  function pinchItem() {
    return {text: "Pinch and spread", value: function () { return PINCHES.filter(function (q) { return q[0] === pinchMode(); })[0][1]; },
      items: function () {
        return PINCHES.map(function (q) {
          return pick(q[1], function () { return pinchMode() === q[0]; }, function () { setGest("pinch", q[0]); },
            q[0] === "width" ? "Spread two fingers: the page fills the width, a two-page sheet one page at a time. Pinch: the whole page." :
            q[0] === "free" ? "Two fingers zoom in and out; a page turn goes back to the usual size." : null);
        });
      }};
  }
  function setView(k, val) {
    var v = get("view", {}); v[k] = val; put("view", v);
    var R = S.reader;
    if (R) { R.off = null; RZ = {s: 1, x: 0, y: 0}; show(); }
  }
  function setGest(k, val) { var g = get("gest", {}); g[k] = val; put("gest", g); }

  // The pages shown (one, or two side by side) sit in a view that may be bigger than the screen; R.off is how far it's
  // moved (turns step along it, a drag moves it). A view smaller than the screen is centred.
  function place(enter) {
    var R = S.reader, w = R && R.wrap, host = document.getElementById("rd-page");
    if (!w || !host) return;
    var box = room(), W = w.offsetWidth, H = w.offsetHeight, mx = Math.max(0, W - box.w), my = Math.max(0, H - box.h);
    var strip = w.classList.contains("strip");
    if (strip) { H = box.h; my = 0; }          // the strip moves only by turns (and sideways by a drag when wider)
    R.view = {W: W, H: H, bw: box.w, bh: box.h};
    if (enter === "end") R.off = {x: mx, y: my};
    else if (enter === "start" || !R.off) R.off = {x: 0, y: 0};
    R.off.x = Math.max(0, Math.min(mx, R.off.x)); R.off.y = Math.max(0, Math.min(my, R.off.y));
    var cs = getComputedStyle(host), pl = parseFloat(cs.paddingLeft) || 0, pt = parseFloat(cs.paddingTop) || 0;
    w.style.left = Math.round(pl + (W < box.w ? (box.w - W) / 2 : -R.off.x)) + "px";
    w.style.top = Math.round(pt + (strip ? -(R.stripY || 0) : H < box.h ? (box.h - H) / 2 : -R.off.y)) + "px";
    applyReadZoom();
  }

  // Pinch to zoom while reading (Taps and gestures, off unless chosen): the view is scaled, a drag moves it, a page
  // turn goes back to the usual size. (Draw mode has its own pinch, always on.)
  var RZ = {s: 1, x: 0, y: 0};
  function applyReadZoom() {
    var w = S.reader && S.reader.wrap;
    if (!w) return;
    w.style.transformOrigin = "0 0";
    w.style.transform = RZ.s > 1.01 ? "translate(" + RZ.x + "px," + RZ.y + "px) scale(" + RZ.s + ")" : "";
  }

  // Keep landscape or portrait however the device is turned (Document → Screen rotation). Browsers only allow it in an
  // installed app, and not every one (iPads don't): then it says so and stays on "Follow the device".
  async function applyRotation(said) {
    var l = viewSet().lock;
    try {
      if (l === "free") { if (screen.orientation && screen.orientation.unlock) screen.orientation.unlock(); return true; }
      await screen.orientation.lock(l === "landscape" ? "landscape" : "portrait");
      return true;
    } catch (e) {
      if (said) { setView("lock", "free"); flash("This device won't let the Web Reader keep the screen one way round."); }
      return false;
    }
  }

  var M = {tab: get("menu_tab", "nav"), stack: [], page: 0};
  var TABS = [["nav", "appbar.navigation", "Navigation"], ["doc", "appbar.typeset", "Document"], ["set", "appbar.settings", "Settings"],
              ["tools", "appbar.tools", "Tools"], ["home", "", "Home"], ["main", "appbar.menu", "Main menu"]];
  function menuBarHtml(R) {
    return '<div class="rd-menu hidden" id="rd-top"><div class="rd-tabs" role="tablist">' + TABS.map(function (t) {
      var img = t[0] === "home" ? '<img class="logo" alt="" src="' + esc(W.siteLogo) + '" onerror="this.onerror=null;this.className=&quot;&quot;;' +
        'this.src=&quot;' + ICONS + 'clef.svg&quot;">' : '<img alt="" src="' + ICONS + t[1] + '.svg">';
      return '<button class="rd-tab" type="button" data-tab="' + t[0] + '" aria-label="' + t[2] + '">' + img + "</button>";
    }).join("") + '</div><div class="rd-mtitle">' + esc(R.title) + " · " + esc(R.part) + '</div><div class="rd-panel" id="rd-panel"></div></div>';
  }
  function bindMenuBar() {
    var top = document.getElementById("rd-top");
    top.addEventListener("click", function (ev) {
      var t = ev.target.closest(".rd-tab"), row = ev.target.closest(".rd-mi"), f = ev.target.closest("[data-mf]");
      if (t) {
        var tab = t.getAttribute("data-tab");
        if (tab === "home") { closeReader(); showHome(); return; }
        M.tab = tab; M.stack = []; M.page = 0; put("menu_tab", tab); drawPanel(); return;
      }
      if (f) {
        var what = f.getAttribute("data-mf");
        if (what === "back") menuBack();
        else { M.page = what === "first" ? 0 : what === "last" ? 1e9 : M.page + (what === "next" ? 1 : -1); drawPanel(); }
        return;
      }
      if (row) choose(+row.getAttribute("data-i"));
    });
  }
  function menuBack() { M.stack.pop(); M.page = M.stack.length ? M.stack[M.stack.length - 1].page || 0 : M.backPage || 0; drawPanel(); }
  var shownItems = [];
  function currentItems() { return M.stack.length ? M.stack[M.stack.length - 1].items() : tabItems(M.tab); }
  function drawPanel() {
    var panel = document.getElementById("rd-panel"), rd = document.getElementById("rd");
    if (!panel || !rd) return;
    Array.prototype.forEach.call(document.querySelectorAll(".rd-tab"), function (b) {
      b.classList.toggle("on", b.getAttribute("data-tab") === M.tab);
    });
    var items = currentItems(), head = M.stack.length ? M.stack[M.stack.length - 1].title : "";
    var per = Math.max(3, Math.floor((rd.clientHeight * 0.62 - (head ? 40 : 0) - 56) / 58));
    var pages = Math.max(1, Math.ceil(items.length / per));
    M.page = Math.max(0, Math.min(pages - 1, M.page));
    shownItems = items.slice(M.page * per, M.page * per + per);
    var html = head ? '<div class="rd-mhead">' + esc(head) + "</div>" : "";
    html += shownItems.map(function (it, k) {
      var on = it.checked ? it.checked() : false, dis = it.disabled ? it.disabled() : false;
      var right = it.items ? (it.value ? '<span class="val">' + esc(it.value()) + "</span>" : "") + '<span class="more">▸</span>' :
        it.value ? '<span class="val">' + esc(it.value()) + "</span>" : "";
      return '<button class="rd-mi' + (it.sep ? " sep" : "") + (dis ? " dis" : "") + '" type="button" data-i="' + k + '"' +
        (it.checked ? ' role="menuitemcheckbox" aria-checked="' + on + '"' : "") + ">" +
        '<span class="ck">' + (on ? '<img alt="" src="' + ICONS + 'check.svg">' : "") + "</span>" +
        '<span class="tx">' + esc(typeof it.text === "function" ? it.text() : it.text) +
        (it.hint ? "<small>" + esc(typeof it.hint === "function" ? it.hint() : it.hint) + "</small>" : "") + "</span>" + right + "</button>";
    }).join("");
    if (M.stack.length || pages > 1) {
      function fb(what, icon, label, off) {
        return '<button type="button" class="rd-mf" data-mf="' + what + '" aria-label="' + label + '"' + (off ? " disabled" : "") +
          '><img alt="" src="' + ICONS + icon + '.svg"></button>';
      }
      html += '<div class="rd-mfoot">' + (M.stack.length ? '<button type="button" class="rd-mf back" data-mf="back" aria-label="Back">‹ Back</button>' : "<span></span>") +
        (pages > 1 ? '<span class="pages">' + fb("first", "chevron.first", "First page", M.page === 0) + fb("prev", "chevron.left", "Previous page", M.page === 0) +
          '<span class="pn">Page ' + (M.page + 1) + " of " + pages + "</span>" +
          fb("next", "chevron.right", "Next page", M.page === pages - 1) + fb("last", "chevron.last", "Last page", M.page === pages - 1) + "</span>" : "") + "</div>";
    }
    panel.innerHTML = html;
  }
  function choose(k) {
    var it = shownItems[k];
    if (!it || (it.disabled && it.disabled())) return;
    if (it.items) {
      if (!M.stack.length) M.backPage = M.page; else M.stack[M.stack.length - 1].page = M.page;
      M.stack.push({title: typeof it.text === "function" ? it.text() : it.text, items: it.items}); M.page = 0; drawPanel(); return;
    }
    if (it.keep) { it.fn(); drawPanel(); return; }
    bars(false);
    it.fn();
  }
  // a tick-box row, and a row that's one of several choices
  function tog(text, isOn, set, hint, sep) { return {text: text, hint: hint, sep: sep, keep: true, checked: isOn, fn: function () { set(!isOn()); }}; }
  function pick(text, isOn, set, hint) { return {text: text, hint: hint, keep: true, checked: isOn, fn: function () { if (!isOn()) set(); }}; }
  // leave the music for Home, then do something there
  function fromReader(fn) { return function () { closeReader(); showHome(); if (fn) fn(); }; }

  var CORNER_ACTIONS = [["contents", "Table of contents"], ["previous", "Previous setlist"], ["draw", "Draw on the music"],
                        ["menu", "Show the menu"], ["none", "Nothing (turns the page as usual)"]];
  function cornerName(v) { var a = CORNER_ACTIONS.filter(function (x) { return x[0] === v; })[0]; return a ? a[1] : ""; }
  function cornerMenu(key, label) {
    return {text: label, value: function () { return cornerName(gestSet()[key]); }, items: function () {
      return CORNER_ACTIONS.map(function (a) {
        return pick(a[1], function () { return gestSet()[key] === a[0]; }, function () { setGest(key, a[0]); });
      });
    }};
  }
  var FITS = [["page", "Whole page", "The whole page fits on the screen (as the band's Kobos)."],
              ["width", "Page width", "The page fills the screen's width. Turns move down the page before the next one."],
              ["height", "Page height", "The page fills the screen's height. Turns move across a wide page."]];
  var ZONES = [["normal", "Left goes back, right goes on"], ["swapped", "Left goes on, right goes back"],
               ["forward", "Both sides go on"]];
  var LOCKS = [["free", "Follow the device"], ["landscape", "Always landscape"], ["portrait", "Always portrait"]];

  function tabItems(tab) {
    var R = S.reader, v = viewSet(), g = gestSet();
    if (tab === "nav") return [
      {text: "Table of contents", fn: showContents},
      {text: "Go to page…", fn: function () {
        var n = parseInt(prompt("Go to page (1 to " + R.items.length + "):", String(R.at + 1)), 10);
        if (n) goTo(n - 1);
      }},
      {text: "Previous setlist", hint: "The setlist you had open before this one.", fn: openPrevious, sep: true},
      {text: "Start of the setlist", fn: function () { goTo(0); }},
      {text: "End of the setlist", fn: function () { goTo(R.items.length - 1); }}];
    if (tab === "doc") return [
      {text: "Zoom", value: function () { return FITS.filter(function (f) { return f[0] === viewSet().fit; })[0][1]; }, items: function () {
        return FITS.map(function (f) { return pick(f[1], function () { return viewSet().fit === f[0]; }, function () { setView("fit", f[0]); }, f[2]); });
      }},
      tog("Half page turns", function () { return viewSet().half; }, function (on) { setView("half", on); },
        "The pages run on one after another and each turn moves half a page (half a screen when the page is bigger than the screen), so you see the end of one page above the start of the next."),
      tog("Two pages side by side", function () { return viewSet().spread; }, function (on) { setView("spread", on); },
        "When the device is held landscape. Each turn moves two pages."),
      {text: "Split wide pages in two", value: function () { return SPLITS.filter(function (l) { return l[0] === viewSet().split; })[0][1]; },
        hint: "For two pages joined side by side on one landscape page: each half shown as its own page.", items: function () {
          return SPLITS.map(function (l) {
            return pick(l[1], function () { return viewSet().split === l[0]; }, function () { setView("split", l[0]); });
          });
        }},
      {text: "Screen rotation", value: function () { return LOCKS.filter(function (l) { return l[0] === viewSet().lock; })[0][1]; },
        hint: "Not every device allows this (iPads and iPhones don't).", sep: true, items: function () {
          return LOCKS.map(function (l) {
            return pick(l[1], function () { return viewSet().lock === l[0]; }, function () { setView("lock", l[0]); applyRotation(true); });
          });
        }},
      {text: "Put back the band's view settings", fn: function () { put("view", null); applyRotation(); if (S.reader) { S.reader.off = null; show(); } }}];
    if (tab === "set") return [
      {text: "Taps and gestures", items: function () { return [
        {text: "Corner taps", items: function () { return [cornerMenu("tl", "Top left"), cornerMenu("tr", "Top right"), cornerMenu("br", "Bottom right")]; }},
        {text: "Tap zones", value: function () { return ZONES.filter(function (z) { return z[0] === gestSet().zones; })[0][1]; }, items: function () {
          return ZONES.map(function (z) { return pick(z[1], function () { return gestSet().zones === z[0]; }, function () { setGest("zones", z[0]); }); });
        }, sep: true},
        tog("Swipe left or right to turn pages", function () { return gestSet().swipe; }, function (on) { setGest("swipe", on); }),
        tog("Swipe up or down to turn pages", function () { return gestSet().vswipe; }, function (on) { setGest("vswipe", on); },
          "Up goes on, down goes back."),
        tog("Reverse the swipe direction", function () { return gestSet().swipe_rev; }, function (on) { setGest("swipe_rev", on); },
          "Swipe right (or down) to go on.", true),
        tog("Drag to move the page", function () { return gestSet().drag; }, function (on) { setGest("drag", on); },
          "When the page is bigger than the screen (Document → Zoom)."),
        pinchItem(),
        tog("Swipe along the top edge to lock touch", function () { return gestSet().edge_lock; }, function (on) { setGest("edge_lock", on); },
          "Pedals still turn pages while it's locked.", true),
        {text: "Put back the band's gestures", keep: true, fn: function () { put("gest", null); flash("The band's gestures are back"); }}];
      }, sep: true},
      tog("Show annotations", function () { return get("show_ann", true); },
        function (on) { put("show_ann", on); if (S.reader) { S.reader.renders = {}; show(); } })];
    if (tab === "tools") {
      var list = [{text: "Draw on the music", hint: "Annotations: pen, line, arrow, text, rub out.", fn: function () { drawMode(true); }, sep: true}];
      if (window.WRGames && WRGames.tile()) list.push({text: "Tools & Games", fn: fromReader(function () { WRGames.open(); })});
      list.push({text: "New cloud setlist", hint: "Shared with the band (needs a signal).", fn: fromReader(function () { showBuilder(null, true); })});
      list.push({text: "New device setlist", hint: "Just for you, from the music on this device.", fn: fromReader(function () { showBuilder(); }), sep: true});
      list.push({text: "Sync now", fn: fromReader(function () { syncNow(); })});
      list.push({text: "Who are you", value: function () { return player() || ""; }, fn: fromReader(showWho)});
      list.push({text: "Part", value: function () { return R.part || ""; }, fn: fromReader(showParts)});
      return list;
    }
    if (tab === "main") return [
      {text: "About", fn: showAbout},
      {text: "Sign this device out…", fn: signOutAsk, sep: true},
      {text: "Exit", fn: exitApp}];
    return [];
  }

  function cornerAction(a) {
    if (a === "contents") showContents();
    else if (a === "previous") openPrevious();
    else if (a === "draw") drawMode(true);
    else if (a === "menu") bars(true);
    else return false;
    return true;
  }

  // Taps: left third back, right third on (Tap zones), the middle shows or hides the menus. Swipes turn too (left/right
  // on by default, up/down off). A page bigger than the screen can be dragged; two fingers zoom when chosen.
  // (12 Dec, John on Android: a tap in the middle opened a plugin) A tap is handled when the finger lifts; the browser
  // then sends the same tap again as a "click", which landed on whatever had just opened under the finger (a menu
  // row, the contents list). So the click that follows a tap handled here is swallowed.
  var tapQuietUntil = 0;
  document.addEventListener("click", function (ev) {
    if (Date.now() < tapQuietUntil) { tapQuietUntil = 0; ev.stopPropagation(); ev.preventDefault(); }
  }, true);
  function bindTouches(rd) {
    var start = null, pts = new Map(), pinch = null, drag = null, pw = null;
    function twoDist() { var p = Array.from(pts.values()); return p.length < 2 ? 0 : Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y); }
    function blocked(ev) { return S.drawing || ev.target.closest(".rd-bar, .rd-menu, .rd-contents, .rd-tools, .rd-warn, .rd-lock"); }
    function beginPinch() {
      var p = Array.from(pts.values()), w = S.reader && S.reader.wrap;
      if (!w) return;
      var r = w.getBoundingClientRect(), mid = {x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2};
      pinch = {d: Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y) || 1, s: RZ.s, base: {x: r.left - RZ.x, y: r.top - RZ.y},
               local: {x: (mid.x - r.left) / RZ.s, y: (mid.y - r.top) / RZ.s}};
    }
    function movePinch() {
      var p = Array.from(pts.values());
      if (p.length < 2 || !pinch) return;
      var mid = {x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2}, d = Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y);
      var s2 = Math.max(1, Math.min(5, pinch.s * d / pinch.d));
      RZ = s2 <= 1.01 ? {s: 1, x: 0, y: 0} : {s: s2, x: mid.x - pinch.base.x - s2 * pinch.local.x, y: mid.y - pinch.base.y - s2 * pinch.local.y};
      applyReadZoom();
    }
    rd.addEventListener("pointerdown", function (ev) {
      if (blocked(ev)) { start = null; return; }
      pts.set(ev.pointerId, {x: ev.clientX, y: ev.clientY});
      if (pts.size === 2 && pinchMode() === "width" && !S.locked) { start = null; drag = null; pw = {d0: twoDist() || 1, d: 0}; return; }
      if (pts.size === 2 && pinchMode() === "free" && !S.locked) { start = null; drag = null; beginPinch(); return; }
      if (pts.size > 1) { start = null; return; }
      start = {x: ev.clientX, y: ev.clientY, t: Date.now(), id: ev.pointerId}; drag = null;
    });
    rd.addEventListener("pointermove", function (ev) {
      if (pts.has(ev.pointerId)) pts.set(ev.pointerId, {x: ev.clientX, y: ev.clientY});
      if (pinch) { movePinch(); return; }
      if (pw) { if (pts.size === 2) pw.d = twoDist(); return; }
      if (!start || ev.pointerId !== start.id || S.locked) return;
      var dx = ev.clientX - start.x, dy = ev.clientY - start.y, R = S.reader, v = R && R.view;
      if (!drag && Math.hypot(dx, dy) > 12 && v && R.off) {
        var g = gestSet(), horiz = Math.abs(dx) > Math.abs(dy), zoomedIn = RZ.s > 1.01;
        var edge = horiz && g.edge_lock && start.y < rd.clientHeight * TOP_EDGE;
        var can = zoomedIn || (g.drag && (horiz ? v.W > v.bw + 1 : v.H > v.bh + 1));
        if (can && !edge) drag = {ox: R.off.x, oy: R.off.y, rx: RZ.x, ry: RZ.y, zoom: zoomedIn};
      }
      if (!drag) return;
      if (drag.zoom) { RZ.x = drag.rx + dx; RZ.y = drag.ry + dy; applyReadZoom(); }
      else { R.off = {x: drag.ox - dx, y: drag.oy - dy}; place(); }
    });
    rd.addEventListener("pointerup", function (ev) {
      pts.delete(ev.pointerId);
      if (pinch) { if (pts.size < 2) pinch = null; start = null; return; }
      if (pw) {
        start = null;
        if (pts.size === 0) {
          var r = pw.d ? pw.d / pw.d0 : 1;
          pw = null;
          tapQuietUntil = Date.now() + 600;
          if (r > 1.25) setWidthZoom(true); else if (r < 0.8) setWidthZoom(false);
        }
        return;
      }
      if (!start || ev.pointerId !== start.id) return;
      var dx = ev.clientX - start.x, dy = ev.clientY - start.y, s = start, g = gestSet();
      start = null;
      if (drag) { drag = null; return; }
      // (9 Dec) a swipe along the top edge locks or unlocks touch, as the band's Kobo gesture does
      if ((g.edge_lock || S.locked) && s.y < rd.clientHeight * TOP_EDGE && Math.abs(dx) > 60 && Math.abs(dx) > Math.abs(dy) * 1.5) { touchLock(!S.locked); return; }
      if (S.locked) { lockHint(); return; }
      var rev = g.swipe_rev ? -1 : 1;
      if (g.swipe && Math.abs(dx) > 40 && Math.abs(dx) > Math.abs(dy) * 1.2) { bars(false); turn((dx < 0 ? 1 : -1) * rev); return; }
      if (g.vswipe && Math.abs(dy) > 40 && Math.abs(dy) > Math.abs(dx) * 1.2) { bars(false); turn((dy < 0 ? 1 : -1) * rev); return; }
      if (Math.abs(dx) > 20 || Math.abs(dy) > 20 || Date.now() - s.t > 800) return;
      tapQuietUntil = Date.now() + 600;
      var w = rd.clientWidth, h = rd.clientHeight;
      if (barsShown()) { bars(false); return; }
      // the band's Kobo corner taps (changeable): top left the contents, top right the setlist before, bottom right draw
      var right = s.x > w * CORNER, left = s.x < w * (1 - CORNER), top = s.y < h * (1 - CORNER), bottom = s.y > h * CORNER;
      if (left && top && cornerAction(g.tl)) return;
      if (right && top && cornerAction(g.tr)) return;
      if (right && bottom && cornerAction(g.br)) return;
      var side = s.x < w / 3 ? -1 : s.x > w * 2 / 3 ? 1 : 0;
      if (!side) { bars(true); return; }
      turn(g.zones === "forward" ? 1 : g.zones === "swapped" ? -side : side);
    });
    rd.addEventListener("pointercancel", function (ev) { pts.delete(ev.pointerId); start = null; drag = null; if (pts.size < 2) pinch = null; if (!pts.size) pw = null; });
  }


  // (9 Dec) Annotations made on an older copy of this music (replaced since) may not line up: a note on the page, and
  // They're fine tells the website (ack, as the Annotate page's) so it isn't shown again here, on the website or Kobos.
  function musicChanged(sheet) {
    if (!sheet || !sheet._ink || !A || !get("show_ann", true)) return false;
    var rec = mine().records[sheet._ann], it = sheet._it;
    if (!rec || !rec.hash || !it.hash || rec.hash === it.hash) return false;
    if (A.pending[sheet._ann] && A.pending[sheet._ann].ack) return false;
    return Object.keys(rec.pages || {}).some(function (pg) { return (rec.pages[pg] || []).length; });
  }
  function musicChangedNote(el) {
    var old = document.querySelector(".rd-warn"); if (old) old.remove();
    if (!musicChanged(el)) return;
    var rd = document.getElementById("rd"), n = document.createElement("div");
    n.className = "rd-warn";
    n.innerHTML = "<span>This music has changed since your annotations on it were made, so they may not line up.</span>" +
      '<button class="wr-btn" type="button">They\'re fine</button>';
    n.querySelector("button").onclick = function () {
      var c = A.pending[el._ann] || (A.pending[el._ann] = emptyChange());
      c.ack = true; c.size = el._it.size; c.hash = el._it.hash;
      saveAnn(true); n.remove();
      if (navigator.onLine) pushAnnotations().catch(function () {});
    };
    rd.appendChild(n);
  }

  // ------------------------------------------------------------------ draw mode (9 Dec)
  // As Band PDF Annotator on a Kobo: the bottom-right corner (or ✎ Annotate) starts it; every touch on the music then
  // draws, until Done. With an Apple Pencil (or any pen), fingers stop drawing so a resting hand leaves no marks.
  var CORNER = 0.8;               // the bottom-right fifth of the screen, both ways
  var D = {tool: "pen", width: 2, undo: [], penSeen: false, zoom: {s: 1, x: 0, y: 0}};
  function currentSheet() { var el = document.querySelector("#rd-page .rd-sheet"); return el && el._ink ? el : null; }
  function drawMode(on) {
    var rd = document.getElementById("rd");
    if (!rd) { S.drawing = false; return; }
    if (!on) {
      if (!S.drawing) return;
      S.drawing = false;
      var old = document.querySelector(".rd-tools"); if (old) old.remove();
      rd.classList.remove("drawing");
      resetZoom(false);
      saveAnn(true);
      show();                                     // the page fills the screen again
      if (pendingCount() && navigator.onLine) pushAnnotations().then(function () { var x = currentSheet(); if (x) drawInk(x); }, function () {});
      return;
    }
    if (S.drawing) {                              // a new page shown while drawing
      var sh = currentSheet();
      if (sh) { applyZoom(sh); drawInk(sh); }
      return;
    }
    var Rs = S.reader;
    if (Rs && stripOn()) {                        // Half page turns: draw on the page filling most of the screen
      if ((Rs.sf || 0) > 0.5 && !(Rs.items[Rs.at]._split && Rs.sub === 0) && Rs.at + 1 < Rs.items.length) Rs.at++;
      Rs.sf = 0;
      if (Rs.items[Rs.at].t !== "pdf") { flash("Annotations go on the music pages"); show(); return; }
    } else if (!currentSheet()) { flash("Annotations go on the music pages"); return; }
    // two pages side by side: draw on the left one if it's music, else the right one (draw mode shows one page)
    var R0 = S.reader;
    if (R0 && spreadOn() && R0.items[R0.at].t !== "pdf" && R0.items[R0.at + 1] && R0.items[R0.at + 1].t === "pdf") R0.at++;
    S.drawing = true; D.undo = [];
    rd.classList.add("drawing");
    var t = document.createElement("div");
    t.className = "rd-tools";
    t.innerHTML = [["pen", "✎ Pen"], ["thick", "▬ Thick"], ["line", "╱ Line"], ["arrow", "↗ Arrow"], ["text", "T Text"], ["erase", "⌫ Rub out"]]
      .map(function (x) { return '<button class="wr-btn tool" data-t="' + x[0] + '">' + x[1] + "</button>"; }).join("") +
      '<button class="wr-btn" data-a="undo">↶ Undo</button><button class="wr-btn" data-a="fit" hidden>⤢ Fit page</button>' +
      '<span class="grow"></span>' +
      '<button class="wr-btn" data-a="prev" aria-label="Previous page">◀</button><button class="wr-btn" data-a="next" aria-label="Next page">▶</button>' +
      '<button class="wr-btn go" data-a="done">Done</button>';
    t.addEventListener("click", function (ev) {
      var btn = ev.target.closest("button");
      if (!btn) return;
      if (btn.dataset.t) { setTool(btn.dataset.t); return; }
      var a = btn.dataset.a;
      if (a === "done") drawMode(false);
      else if (a === "undo") undoDraw();
      else if (a === "fit") resetZoom(true);
      else if (a === "prev") turn(-1);
      else if (a === "next") turn(1);
    });
    rd.appendChild(t);
    setTool(D.tool === "pen" && D.width > 2 ? "thick" : D.tool);
    show();                                       // the page fitted above the tools
  }
  function setTool(t) {
    D.tool = t === "thick" ? "pen" : t;
    D.width = t === "thick" ? 6 : 2;
    Array.prototype.forEach.call(document.querySelectorAll(".rd-tools .tool"), function (b) {
      b.classList.toggle("on", b.dataset.t === t);
    });
  }
  function newId() { return "w" + Date.now().toString(36) + Math.random().toString(36).slice(2, 8); }
  function change(sheet) {
    var c = A.pending[sheet._ann];
    if (!c) c = A.pending[sheet._ann] = emptyChange();
    c.size = sheet._it.size; c.hash = sheet._it.hash;
    return c;
  }
  function addOp(sheet, op) {
    var c = change(sheet), pg = String(sheet._page);
    (c.add[pg] = c.add[pg] || []).push(op);
    D.undo.push({kind: "add", ann: sheet._ann, page: pg, op: op});
    saveAnn(); drawInk(sheet);
  }
  // Rubbing out: an op drawn here and not sent is just taken back; one already on the website is removed by its id.
  function eraseAt(sheet, p, done) {
    var pg = String(sheet._page), c = change(sheet);
    pageOps(sheet._ann, pg).forEach(function (x) {
      if (done[x.op.id] || !opHit(x.op, p)) return;
      done[x.op.id] = 1;
      var list = c.add[pg] || [], i = list.indexOf(x.op);
      if (i >= 0) { list.splice(i, 1); D.undo.push({kind: "unadd", ann: sheet._ann, page: pg, op: x.op}); }
      else { c.remove.push(x.op.id); D.undo.push({kind: "remove", ann: sheet._ann, page: pg, op: x.op}); }
    });
  }
  function undoDraw() {
    var u = D.undo.pop(), sheet = currentSheet();
    if (!u) { flash("Nothing to undo"); return; }
    var c = A.pending[u.ann] || (A.pending[u.ann] = emptyChange());
    if (u.kind === "add") {
      var list = c.add[u.page] || [], i = list.indexOf(u.op);
      if (i >= 0) list.splice(i, 1); else c.remove.push(u.op.id);    // already sent: take it off the website too
    } else if (u.kind === "unadd") {
      (c.add[u.page] = c.add[u.page] || []).push(u.op);
    } else if (u.kind === "remove") {
      var j = c.remove.indexOf(u.op.id);
      if (j >= 0) c.remove.splice(j, 1);
      else (c.add[u.page] = c.add[u.page] || []).push(Object.assign({}, u.op, {id: newId()}));  // gone already: drawn again
    }
    saveAnn();
    if (sheet) drawInk(sheet);
  }
  function askText(done) {
    var d = dialog('<h1>Text</h1><textarea class="wr-input" id="tx" rows="3" style="width:100%"></textarea>' +
      '<div class="actions"><button class="wr-btn" data-x>Cancel</button><button class="wr-btn go" data-ok>Add</button></div>');
    var ta = d.querySelector("#tx");
    setTimeout(function () { ta.focus(); }, 50);
    d.querySelector("[data-x]").onclick = function () { d.remove(); };
    d.querySelector("[data-ok]").onclick = function () { var v = ta.value; d.remove(); if (v.trim()) done(v); };
  }
  // Touches on the page while drawing (bound once to the page area, so a zoomed page can be moved from anywhere):
  // one finger or the Pencil draws, two fingers pinch to zoom and move the page (Fit page or a turn puts it back).
  var MAX_ZOOM = 5;
  function zoomed() { return D.zoom && D.zoom.s > 1.01; }
  function applyZoom(sheet) {
    sheet = sheet || currentSheet();
    if (!sheet) return;
    var z = D.zoom || {s: 1, x: 0, y: 0};
    sheet.style.transformOrigin = "0 0";
    sheet.style.transform = z.s > 1.01 ? "translate(" + z.x + "px," + z.y + "px) scale(" + z.s + ")" : "";
    var fitBtn = document.querySelector('.rd-tools [data-a="fit"]');
    if (fitBtn) fitBtn.hidden = !(z.s > 1.01);
  }
  // Back to the whole page: the sharper copy made for zooming is dropped so the page is drawn again at its usual size.
  function resetZoom(redraw) {
    var R = S.reader, sh = currentSheet();
    D.zoom = {s: 1, x: 0, y: 0};
    if (sh) applyZoom(sh);
    if (sh && sh._sharp && R) { delete R.renders[R.at]; if (redraw) show(); }
  }
  // After a pinch the page is drawn again at the zoomed size (within what the browser will draw), so it stays sharp.
  var sharpTimer = null;
  function sharpenSoon() { clearTimeout(sharpTimer); sharpTimer = setTimeout(sharpen, 250); }
  async function sharpen() {
    var sheet = currentSheet();
    if (!sheet || !zoomed()) return;
    var music = sheet.querySelector("canvas:not(.rd-ink)"), cssW = parseFloat(sheet.style.width), cssH = parseFloat(sheet.style.height);
    var dpr = Math.min(window.devicePixelRatio || 1, 3), want = cssW * dpr * D.zoom.s;
    var area = want * want * cssH / cssW;
    if (area > 16e6) want = Math.sqrt(16e6 * cssW / cssH);
    if (music.width >= want * 0.9) return;
    var pg = await sheet._it.doc.getPage(sheet._it.n), v = pg.getViewport({scale: want / sheet._pw});
    var c = document.createElement("canvas");
    c.width = Math.floor(v.width); c.height = Math.floor(v.height);
    var ctx = c.getContext("2d");
    ctx.fillStyle = "#fff"; ctx.fillRect(0, 0, c.width, c.height);
    await pg.render({canvasContext: ctx, viewport: v}).promise;
    if (currentSheet() !== sheet || !zoomed()) return;
    sheet.replaceChild(c, music);
    sheet._ink.width = c.width; sheet._ink.height = c.height;
    sheet._k = c.width / sheet._pw; sheet._sharp = true;
    drawInk(sheet);
  }
  function bindDrawing(host) {
    var touches = new Map(), pinch = null, live = null, liveAt = 0, erased = null, who = null, liveSheet = null;
    function at(sheet, ev) {
      var r = sheet._ink.getBoundingClientRect();
      return [Math.round((ev.clientX - r.left) / r.width * sheet._pw * 100) / 100,
              Math.round((ev.clientY - r.top) / r.height * sheet._ph * 100) / 100];
    }
    function startPinch() {
      if (live) {                                   // a second finger arrived: the first wasn't drawing after all
        var op = live, quick = performance.now() - liveAt < 350;
        live = null; who = null;
        if (op.t !== "erase" && !quick) addOp(liveSheet, op); else drawInk(liveSheet);
      }
      var p = Array.from(touches.values()), sh = currentSheet(), r = sh.getBoundingClientRect(), z = D.zoom || {s: 1, x: 0, y: 0};
      var mid = {x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2};
      pinch = {d: Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y) || 1, s: z.s,
               base: {x: r.left - z.x, y: r.top - z.y}, local: {x: (mid.x - r.left) / z.s, y: (mid.y - r.top) / z.s}};
    }
    function movePinch() {
      var p = Array.from(touches.values());
      if (p.length < 2 || !pinch) return;
      var mid = {x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2}, d = Math.hypot(p[0].x - p[1].x, p[0].y - p[1].y);
      var s2 = Math.max(1, Math.min(MAX_ZOOM, pinch.s * d / pinch.d));
      D.zoom = {s: s2, x: mid.x - pinch.base.x - s2 * pinch.local.x, y: mid.y - pinch.base.y - s2 * pinch.local.y};
      if (s2 <= 1.01) D.zoom = {s: 1, x: 0, y: 0};
      applyZoom();
    }
    host.addEventListener("pointerdown", function (ev) {
      if (!S.drawing) return;
      var sheet = currentSheet();
      if (!sheet) return;
      ev.preventDefault();
      if (ev.pointerType === "touch") {
        touches.set(ev.pointerId, {x: ev.clientX, y: ev.clientY});
        try { host.setPointerCapture(ev.pointerId); } catch (e) {}
        if (touches.size === 2) { startPinch(); return; }
        if (touches.size > 2 || pinch) return;
      }
      if (ev.pointerType === "pen") D.penSeen = true;
      if (D.penSeen && ev.pointerType === "touch") return;     // a hand resting on the screen
      if (live) return;
      if (!ev.target.closest(".rd-sheet")) return;            // outside the music: only for moving a zoomed page
      try { host.setPointerCapture(ev.pointerId); } catch (e) {}
      who = ev.pointerId; liveSheet = sheet; liveAt = performance.now();
      var p = at(sheet, ev);
      if (D.tool === "text") {
        askText(function (text) { addOp(sheet, {t: "text", id: newId(), x: p[0], y: p[1] - 12, size: 20, text: text}); });
        who = null; return;
      }
      if (D.tool === "erase") { erased = {}; live = {t: "erase", id: "x", w: ERASER * 2, pts: [p]}; eraseAt(sheet, p, erased); }
      else if (D.tool === "pen") live = {t: "path", id: newId(), w: D.width, pts: [p]};
      else live = {t: "line", id: newId(), w: D.width, a: p, b: p, arrow: D.tool === "arrow"};
      drawInk(sheet, live);
    });
    host.addEventListener("pointermove", function (ev) {
      if (touches.has(ev.pointerId)) {
        touches.set(ev.pointerId, {x: ev.clientX, y: ev.clientY});
        if (pinch) { movePinch(); return; }
      }
      if (!live || ev.pointerId !== who) return;
      var evs = ev.getCoalescedEvents ? ev.getCoalescedEvents() : [ev];
      if (!evs.length) evs = [ev];
      evs.forEach(function (e2) {
        var p = at(liveSheet, e2);
        if (live.t === "line") { live.b = p; return; }
        var last = live.pts[live.pts.length - 1];
        if (Math.hypot(p[0] - last[0], p[1] - last[1]) < 0.75 / (D.zoom ? D.zoom.s : 1)) return;
        live.pts.push(p);
        if (live.t === "erase") eraseAt(liveSheet, p, erased);
      });
      drawInk(liveSheet, live);
    });
    function end(ev) {
      if (touches.has(ev.pointerId)) {
        touches.delete(ev.pointerId);
        if (pinch) { if (touches.size < 2) { pinch = null; sharpenSoon(); } return; }
      }
      if (!live || ev.pointerId !== who) return;
      var op = live, sheet = liveSheet; live = null; who = null;
      if (op.t === "erase") { saveAnn(); drawInk(sheet); return; }
      if (op.t === "line" && Math.hypot(op.b[0] - op.a[0], op.b[1] - op.a[1]) < 2) { drawInk(sheet); return; }
      addOp(sheet, op);
    }
    host.addEventListener("pointerup", end);
    host.addEventListener("pointercancel", end);
  }

  document.addEventListener("keydown", function (ev) {
    if (!S.reader || ev.altKey || ev.ctrlKey || ev.metaKey) return;
    if (S.drawing) {
      if (ev.target && /INPUT|TEXTAREA/.test(ev.target.tagName)) return;
      if ((ev.key === "z" || ev.key === "Z") && (ev.ctrlKey || ev.metaKey)) return;
      if (ev.key === "Escape") { ev.preventDefault(); drawMode(false); }
      return;                    // pedals don't turn pages while drawing
    }
    if (S.locked && (ev.key === "Escape" || ev.key === "Home" || ev.key === "End")) return;
    if (document.querySelector(".rd-contents")) { if (ev.key === "Escape") document.querySelector(".rd-contents").remove(); return; }
    var k = ev.key;
    // page-turn pedals send these (most as arrows or Page Up / Page Down)
    if (k === "ArrowRight" || k === "ArrowDown" || k === "PageDown" || k === " " || k === "Enter") { ev.preventDefault(); turn(1); }
    else if (k === "ArrowLeft" || k === "ArrowUp" || k === "PageUp" || k === "Backspace") { ev.preventDefault(); turn(-1); }
    else if (k === "Home") { ev.preventDefault(); goTo(0); }
    else if (k === "End") { ev.preventDefault(); goTo(S.reader.items.length - 1); }
    else if (k === "Escape") { if (barsShown()) { if (M.stack.length) menuBack(); else bars(false); } else { closeReader(); showHome(); } }
  });

  var resizeTimer = null;
  window.addEventListener("resize", function () {
    if (!S.reader) return;
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(function () { show(); if (barsShown()) drawPanel(); }, 150);   // the device turned: fitted again
  });

  // Keep the screen on while the music is showing (where the browser allows it).
  var lock = null;
  async function wakeLock(on) {
    try {
      if (on && navigator.wakeLock && !lock) { lock = await navigator.wakeLock.request("screen"); lock.addEventListener("release", function () { lock = null; }); }
      if (!on && lock) { await lock.release(); lock = null; }
    } catch (e) { lock = null; }
  }
  document.addEventListener("visibilitychange", function () {
    if (document.visibilityState === "visible" && S.reader) wakeLock(true);
  });

  window.addEventListener("online", function () { S.online = true; if (S.view === "home") showHome(); });
  window.addEventListener("offline", function () { S.online = false; if (S.view === "home") showHome(); });

  // ------------------------------------------------------------------ start
  async function start() {
    if ("serviceWorker" in navigator && W.sw) {
      try { navigator.serviceWorker.register(W.sw, {scope: W.base}); } catch (e) {}
    }
    if (window.pdfjsLib) pdfjsLib.GlobalWorkerOptions.workerSrc = W.pdfWorker;
    if (!window.pdfjsLib) { S.msg = "Part of the Web Reader didn't load. Open it once with a signal."; S.msgKind = "bad"; }
    if (!hasCaches()) { S.msg = "This browser can't keep the music, so the Web Reader needs a signal here."; S.msgKind = "warn"; }
    var urlCode = (new URLSearchParams(location.search).get("code") || "").trim();
    if (!installed()) { showInstall(urlCode); return; }
    if (!get("key", "")) {
      if (urlCode) { autoSignIn(urlCode); return; }
      showSignIn(); return;
    }
    if (urlCode) { try { history.replaceState(null, "", W.base); } catch (e) {} }
    S.sync = await loadSync();
    if (!player()) { showWho(); if (!get("names", []).length) syncNames(); return; }
    showHome();
    if (askPartsIfNone()) return;
    if (navigator.onLine && Date.now() - get("last_sync", 0) > AUTO_SYNC_AFTER) syncNow(true);
  }
  async function syncNames() {
    try { var d = await api("kobo/hello"); put("names", d.names || []); if (S.pop === "who") showWho(); } catch (e) {}
  }

  // the games (games.js) use these
  window.WRKit = {S: S, api: api, esc: esc, get: get, put: put, player: player, screen: screen, dialog: dialog,
    showHome: showHome, showWho: showWho, msgHtml: msgHtml, wakeLock: wakeLock,
    setMsg: function (text, kind) { S.msg = text || ""; S.msgKind = kind || ""; }};
  if (window.WRGames && installed()) WRGames.init(window.WRKit);

  // for tests
  window.__wr = {S: S, turn: turn, goTo: goTo, syncNow: syncNow, showBuilder: showBuilder, view: viewSet, gest: gestSet,
    zoom: function () { return RZ; }};
  start();
})();
