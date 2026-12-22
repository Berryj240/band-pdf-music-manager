/* The Web Reader's service worker (served as /reader/sw.js, so it looks after /reader/).
   It keeps the app itself (page, script, styles, pdf.js, icons, fonts) so the Web Reader opens with no signal.
   The music isn't handled here: reader.js keeps it in its own cache ("wr-music") and reads it directly.
   Page, script and styles: the network first (so updates arrive whenever there's a signal), the copy kept
   otherwise. pdf.js, fonts and the Lua engine (static/reader/vendor/<name>-<version>/) never change at their
   address: the copy kept first. */
"use strict";
var SHELL = "wr-shell-v6";
var PDFJS = "https://cdnjs.cloudflare.com/ajax/libs/pdf.js/3.11.174/";
var CORE = ["/reader/", "/static/reader/reader.js", "/static/reader/games.js", "/static/reader/tools.js", "/static/reader/kingdoms.js", "/static/reader/wrglue.lua", "/static/reader/reader.css", "/reader/manifest.webmanifest",
            "/reader/icon-180.png", "/reader/icon-192.png", "/reader/icon-512.png", PDFJS + "pdf.min.js", PDFJS + "pdf.worker.min.js",
            "/static/reader/vendor/wasmoon-1.16.0/index.js", "/static/reader/vendor/wasmoon-1.16.0/glue.wasm"]
  .concat(["appbar.navigation", "appbar.typeset", "appbar.settings", "appbar.tools", "appbar.menu", "chevron.left", "chevron.right",
           "chevron.first", "chevron.last", "check", "clef", "band80s.alto", "band80s.bass"].map(function (n) { return "/static/reader/icons/" + n + ".svg"; }));

self.addEventListener("install", function (e) {
  e.waitUntil(caches.open(SHELL).then(function (c) {
    // one at a time, so one missing file doesn't stop the rest being kept
    return Promise.all(CORE.concat(["/site-logo.png"]).map(function (u) {
      return fetch(u, {cache: "no-cache", mode: u.indexOf("http") === 0 ? "cors" : "same-origin"})
        .then(function (r) { if (r.ok) return c.put(u, r); }).catch(function () {});
    }));
  }).then(function () { return self.skipWaiting(); }));
});

self.addEventListener("activate", function (e) {
  e.waitUntil(caches.keys().then(function (keys) {
    return Promise.all(keys.filter(function (k) { return k.indexOf("wr-shell-") === 0 && k !== SHELL; })
      .map(function (k) { return caches.delete(k); }));
  }).then(function () { return self.clients.claim(); }));
});

function keepFirst(req) {          // the copy kept, else the network (and keep it)
  return caches.open(SHELL).then(function (c) {
    return c.match(req).then(function (hit) {
      return hit || fetch(req).then(function (r) { if (r.ok || r.type === "opaque") c.put(req, r.clone()); return r; });
    });
  });
}

function networkFirst(req, key) {  // the network, else the copy kept
  return caches.open(SHELL).then(function (c) {
    return fetch(req).then(function (r) {
      if (r.ok) c.put(key || req, r.clone());
      return r;
    }).catch(function () {
      return c.match(key || req).then(function (hit) { return hit || Response.error(); });
    });
  });
}

self.addEventListener("fetch", function (e) {
  var req = e.request;
  if (req.method !== "GET") return;
  var url = new URL(req.url);
  if (url.href.indexOf(PDFJS) === 0 || url.host === "fonts.googleapis.com" || url.host === "fonts.gstatic.com") {
    e.respondWith(keepFirst(req));
    return;
  }
  if (url.origin !== self.location.origin) return;
  if (url.pathname.indexOf("/static/reader/vendor/") === 0) {   // versioned in its address: never changes
    e.respondWith(keepFirst(req));
    return;
  }
  if (url.pathname === "/reader/" || url.pathname === "/reader") {
    e.respondWith(networkFirst(req, "/reader/"));       // ?code=… and the like are the same page
    return;
  }
  if (url.pathname.indexOf("/static/reader/") === 0 || url.pathname === "/site-logo.png" ||
      url.pathname === "/reader/manifest.webmanifest" || /^\/reader\/icon-\d+\.png$/.test(url.pathname)) {
    e.respondWith(networkFirst(req, url.pathname));
  }
  // everything else (the /api/ routes, Dropbox links) goes to the network as usual
});
