/* Part downloads put together in this browser, so the music never passes through the website.

   A setlist page's "Download PDF" forms (data-download, with data-sources and data-pages) are
   handled here:
   1. the website gives Dropbox temporary links for the part's music (part-sources);
   2. this browser fetches each piece straight from Dropbox (4 at a time), checks its size and
      Dropbox content hash, and opens it with pdf-lib (loaded from cdnjs on the first download);
   3. with each file's page count and the first page's size, the website sends the pages it draws
      (title, index, dividers, "not in the music yet", annotation overlays) and the running order
      (part-pages: bmm/build.py part_pages, the same rules as the website's own builder);
   4. everything is copied into one PDF, with the index links, bookmarks and title, and saved.
   If anything goes wrong on the way, the form is sent as before and the website builds the part.
   The Pieces page's Download… form (data-piece-plan) works the same way: buildPiece below. */
(function () {
  "use strict";
  var PDFLIB = "https://cdnjs.cloudflare.com/ajax/libs/pdf-lib/1.17.1/pdf-lib.min.js";
  var libLoading = null;

  function loadLib() {
    if (window.PDFLib) return Promise.resolve(window.PDFLib);
    if (!libLoading) {
      libLoading = new Promise(function (ok, fail) {
        var s = document.createElement("script");
        s.src = PDFLIB;
        s.crossOrigin = "anonymous";
        s.onload = function () { window.PDFLib ? ok(window.PDFLib) : fail(new Error("pdf-lib didn't start")); };
        s.onerror = function () { libLoading = null; fail(new Error("pdf-lib didn't load")); };
        document.head.appendChild(s);
      });
    }
    return libLoading;
  }

  function say(text) { if (window.bmmBusyText) window.bmmBusyText("Making the PDF…", text); }

  async function postJSON(url, body) {
    var r = await fetch(url, { method: "POST", credentials: "same-origin", headers: { "Content-Type": "application/json" },
                              body: JSON.stringify(body) });
    if (r.redirected || (r.headers.get("Content-Type") || "").indexOf("json") < 0) throw new Error("login");
    var data = await r.json();
    if (!r.ok || data.status !== "success") throw new Error(data.message || ("The website answered " + r.status));
    return data;
  }

  async function contentHash(bytes) {   // Dropbox's content hash: SHA-256 of each 4 MB block's SHA-256
    var BLOCK = 4194304, n = Math.max(1, Math.ceil(bytes.length / BLOCK)), all = new Uint8Array(32 * n);
    for (var b = 0; b < n; b++) {
      all.set(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes.subarray(b * BLOCK, (b + 1) * BLOCK))), 32 * b);
    }
    var h = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes.length ? all : new Uint8Array(0)));
    return Array.prototype.map.call(h, function (x) { return ("0" + x.toString(16)).slice(-2); }).join("");
  }

  async function fetchPiece(f) {
    for (var tries = 1; ; tries++) {
      try {
        var r = await fetch(f.url, { cache: "no-store", credentials: "same-origin" });   // Dropbox: another site, no cookies
        if (!r.ok) throw new Error("Dropbox answered " + r.status);
        var bytes = new Uint8Array(await r.arrayBuffer());
        if (f.size != null && bytes.length !== f.size) throw new Error("wrong size");
        if (f.hash && (await contentHash(bytes)) !== f.hash) throw new Error("didn't download properly");
        return bytes;
      } catch (e) {
        if (tries >= 3) throw new Error(f.file + ": " + e.message);
        await new Promise(function (ok) { setTimeout(ok, 1500 * tries); });
      }
    }
  }

  // From "as shown" points (y up, from the shown page's bottom-left) to the page's own space,
  // allowing for /Rotate and the crop box: the same sums as bmm/build.py _shown_to_page.
  function shownToPage(page) {
    var box = page.getCropBox(), llx = box.x, lly = box.y, W = Math.abs(box.width), H = Math.abs(box.height);
    var rot = ((page.getRotation().angle % 360) + 360) % 360;
    var m = { 0: [1, 0, 0, 1, llx, lly], 90: [0, 1, -1, 0, llx + W, lly],
              180: [-1, 0, 0, -1, llx + W, lly + H], 270: [0, -1, 1, 0, llx, lly + H] }[rot] || [1, 0, 0, 1, llx, lly];
    return { m: m, h: (rot === 90 || rot === 270) ? W : H };
  }

  function shownSize(page) {   // bmm/build.py _shown_size: the media box, turned for /Rotate
    var box = page.getMediaBox(), w = Math.abs(box.width), h = Math.abs(box.height);
    return (((page.getRotation().angle % 180) + 180) % 180) === 90 ? [h, w] : [w, h];
  }

  function addOverlay(L, out, page, embedded, side) {
    // The overlay is drawn on a side x side page with y measured down from its top: move it up by
    // (shown height - side), then into the page's own space.
    var t = shownToPage(page), m = t.m, ty = t.h - side;
    var name = page.node.newXObject("BmmAnn", embedded.ref);
    page.pushOperators(L.pushGraphicsState(),
      L.concatTransformationMatrix(m[0], m[1], m[2], m[3], m[4] + ty * m[2], m[5] + ty * m[3]),
      L.drawObject(name), L.popGraphicsState());
  }

  function addLinks(L, out, links) {
    var ctx = out.context;
    links.forEach(function (k) {
      var target = out.getPage(k.to).ref;
      var annot = ctx.register(ctx.obj({ Type: "Annot", Subtype: "Link", Rect: k.rect, Border: [0, 0, 0],
                                         Dest: [target, "Fit"] }));
      out.getPage(k.page).node.addAnnot(annot);
    });
  }

  function addOutline(L, out, items) {
    if (!items.length) return;
    var ctx = out.context, root = ctx.nextRef();
    var refs = items.map(function () { return ctx.nextRef(); });
    items.forEach(function (it, i) {
      var d = { Title: L.PDFHexString.fromText(it.label), Parent: root, Dest: [out.getPage(it.page).ref, "Fit"] };
      if (i > 0) d.Prev = refs[i - 1];
      if (i < items.length - 1) d.Next = refs[i + 1];
      ctx.assign(refs[i], ctx.obj(d));
    });
    ctx.assign(root, ctx.obj({ Type: "Outlines", First: refs[0], Last: refs[refs.length - 1], Count: items.length }));
    out.catalog.set(L.PDFName.of("Outlines"), root);
  }

  function save(bytes, name) {
    var url = URL.createObjectURL(new Blob([bytes], { type: "application/pdf" }));
    var a = document.createElement("a");
    a.href = url; a.download = name; a.style.display = "none";
    document.body.appendChild(a); a.click(); a.remove();
    setTimeout(function () { URL.revokeObjectURL(url); }, 60000);
  }

  async function build(form) {
    var title = form.querySelector("input[name=title]").value, folder = form.querySelector("input[name=folder]").value;
    var playerInput = form.querySelector("input[name=player]"), player = playerInput ? playerInput.value : "";
    say("Getting ready…");
    var lib = loadLib();
    lib.catch(function () {});   // awaited below; this only stops an early failure being reported twice
    var src = await postJSON(form.getAttribute("data-sources"), { title: title, folder: folder });
    var L = await lib;
    var files = src.files, real = files.filter(Boolean), done = 0, byHash = {};
    say("Getting the music: 0 of " + real.length);
    // Fetch the pieces straight from Dropbox, 4 at a time (the same file twice is fetched once).
    var bytes = new Array(files.length), next = 0;
    async function worker() {
      while (next < files.length) {
        var i = next++, f = files[i];
        if (!f) continue;
        var key = f.hash || f.url;
        if (!byHash[key]) byHash[key] = fetchPiece(f);
        bytes[i] = await byHash[key];
        done++;
        say("Getting the music: " + done + " of " + real.length);
      }
    }
    await Promise.all([worker(), worker(), worker(), worker()]);
    say("Putting the pages together…");
    var docs = [], counts = [], size = null;
    for (var i = 0; i < files.length; i++) {
      if (!files[i]) { docs.push(null); counts.push(null); continue; }
      var doc = await L.PDFDocument.load(bytes[i], { updateMetadata: false });
      docs.push(doc);
      counts.push(doc.getPageCount());
      if (!size && doc.getPageCount()) size = shownSize(doc.getPage(0));
    }
    bytes = null;
    var plan = await postJSON(form.getAttribute("data-pages"), {
      title: title, folder: folder, player: player, counts: counts, size: size || [595.2755905511812, 419.52755905511816],
      hashes: files.map(function (f) { return f ? f.hash : null; }) });
    var made = await L.PDFDocument.load(plan.made, { updateMetadata: false });
    var out = await L.PDFDocument.create({ updateMetadata: false });
    var madeIdx = made.getPageIndices();
    var madeCopies = madeIdx.length ? await out.copyPages(made, madeIdx) : [];
    var fileCopies = {};
    for (var k = 0; k < plan.pages.length; k++) {
      var p = plan.pages[k];
      if (p.made != null) { out.addPage(madeCopies[p.made]); continue; }
      if (!fileCopies[p.file]) fileCopies[p.file] = await out.copyPages(docs[p.file], docs[p.file].getPageIndices());
      var page = out.addPage(fileCopies[p.file][p.page]);
      if (p.overlay != null) addOverlay(L, out, page, await out.embedPage(made.getPage(p.overlay)), plan.overlay_side);
    }
    addLinks(L, out, plan.links);
    addOutline(L, out, plan.outline);
    out.setTitle(plan.title);
    out.setProducer("Band Music Manager");
    out.setCreator("Band Music Manager");
    say("Saving…");
    save(await out.save(), plan.name);
  }

  // Manage music → Pieces → Download…: every file of a piece in folder order, each followed (when
  // asked) by a copy per player with their annotations on (overlays drawn by the website, as above).
  async function buildPiece(form) {
    var title = form.querySelector("input[name=title]").value;
    var ann = form.querySelector("input[name=annotations]"), withAnn = !!(ann && ann.checked);
    say("Getting ready…");
    var lib = loadLib();
    lib.catch(function () {});   // awaited below; this only stops an early failure being reported twice
    var plan = await postJSON(form.getAttribute("data-piece-plan"), { title: title, annotations: withAnn });
    var L = await lib;
    var files = plan.files, done = 0, docs = new Array(files.length), next = 0;
    say("Getting the music: 0 of " + files.length);
    async function worker() {
      while (next < files.length) {
        var i = next++;
        docs[i] = await fetchPiece(files[i]);
        done++;
        say("Getting the music: " + done + " of " + files.length);
      }
    }
    await Promise.all([worker(), worker(), worker(), worker()]);
    say("Putting the pages together…");
    var overlay = Object.keys(files.reduce(function (o, f) { f.copies.forEach(function (c) { Object.assign(o, c.overlays); }); return o; }, {})).length
      ? await L.PDFDocument.load(plan.overlay, { updateMetadata: false }) : null;
    var out = await L.PDFDocument.create({ updateMetadata: false }), outline = [];
    for (var i = 0; i < files.length; i++) {
      var doc = await L.PDFDocument.load(docs[i], { updateMetadata: false });
      docs[i] = null;
      var copies = [{ label: files[i].label, overlays: {} }].concat(files[i].copies);
      for (var c = 0; c < copies.length; c++) {
        var pages = await out.copyPages(doc, doc.getPageIndices());
        if (!pages.length) continue;
        outline.push({ label: copies[c].label, page: out.getPageCount() });
        for (var j = 0; j < pages.length; j++) {
          var page = out.addPage(pages[j]), k = copies[c].overlays[String(j)];
          if (k != null && overlay) addOverlay(L, out, page, await out.embedPage(overlay.getPage(k)), plan.overlay_side);
        }
      }
    }
    if (!out.getPageCount()) throw new Error("no pages");
    addOutline(L, out, outline);
    out.setTitle(plan.title);
    out.setProducer("Band Music Manager");
    out.setCreator("Band Music Manager");
    say("Saving…");
    save(await out.save(), plan.name);
  }

  // Before busy.js and the page's other submit handlers (capture), so the form isn't sent.
  document.addEventListener("submit", function (e) {
    var form = e.target;
    if (!form.hasAttribute || form.getAttribute("data-built") === "website") return;
    if (form.hasAttribute("data-piece-plan")) {
      if (!window.fetch || !window.crypto || !crypto.subtle || !window.Promise) return;   // the website makes it
      e.preventDefault();
      var pjob = buildPiece(form);
      if (window.bmmBusy) window.bmmBusy(pjob, "Making the PDF…", "Getting ready…");
      pjob.catch(function (err) {
        console.warn("Piece download in the browser didn't work; the website will make it:", err);
        form.setAttribute("data-built", "website");
        try { if (form.requestSubmit) form.requestSubmit(); else form.submit(); }
        finally { setTimeout(function () { form.removeAttribute("data-built"); }, 1000); }
      });
      return;
    }
    if (!form.hasAttribute("data-sources")) return;
    if (!window.fetch || !window.crypto || !crypto.subtle || !window.Promise) return;   // the website builds it
    e.preventDefault();
    var sel = document.getElementById("annotations-player"), input = form.querySelector("input.annotations-of");
    if (sel && input) input.value = sel.value;
    var job = build(form);
    if (window.bmmBusy) window.bmmBusy(job, "Making the PDF…", "Getting ready…");
    job.catch(function (err) {
      console.warn("Part download in the browser didn't work; the website will make it:", err);
      form.setAttribute("data-built", "website");
      try { if (form.requestSubmit) form.requestSubmit(); else form.submit(); }
      finally { setTimeout(function () { form.removeAttribute("data-built"); }, 1000); }
    });
  }, true);
})();
