/* The public "Put KOReader on a Kobo" page's service worker (12 Dec 2026), served as /koreader-setup-sw.js with the
   scope /koreader-setup, so it only looks after that page (never the band's own pages).
   The page's "Save everything on this device" fills CACHE (the page, its scripts and styles, the menu software, the
   public plugins, the KOReader settings files and KOReader itself); this answers from it when there's no internet,
   or when the website is too slow to answer (a free host waking up). Everything else goes to the network as usual.
   Keep CACHE in step with OFF.CACHE in templates/kobo_setup.html. */
"use strict";
var CACHE = "koreader-setup-v1";
var SLOW = 8000;   // ms: past this, a saved copy is used if there is one

self.addEventListener("install", function () { self.skipWaiting(); });
self.addEventListener("activate", function (e) { e.waitUntil(self.clients.claim()); });

function saved(key) {
  return caches.open(CACHE).then(function (c) { return c.match(key); });
}

// The network, but a saved copy if the network fails or takes longer than SLOW. A good answer from the network
// replaces the saved copy only if there was one (saving is the page's job).
function networkFirst(req, key) {
  var fresh = req.headers.get("X-Fresh") === "1";   // the page saving: never an old copy because it was slow
  return saved(key).then(function (hit) {
    return new Promise(function (resolve) {
      var done = false;
      var finish = function (r) { if (!done) { done = true; resolve(r); } };
      if (hit && !fresh) setTimeout(function () { finish(hit.clone()); }, SLOW);
      fetch(req).then(function (r) {
        if (r.ok && hit) caches.open(CACHE).then(function (c) { c.put(key, r.clone()); });
        finish(r);
      }).catch(function () { finish(hit || Response.error()); });
    });
  });
}

var KEPT = /^\/api\/kobo-setup\/(public-info|koreader-files\.zip|kfmon\.zip|koboroot\.tgz|public-plugin\.zip|offline-koreader\.zip)$/;

self.addEventListener("fetch", function (e) {
  var req = e.request;
  if (req.method !== "GET") return;
  var url = new URL(req.url);
  if (url.host === "fonts.googleapis.com" || url.host === "fonts.gstatic.com") {
    e.respondWith(saved(req.url).then(function (hit) { return hit || fetch(req); }));
    return;
  }
  if (url.origin !== self.location.origin) return;
  if (req.mode === "navigate" && url.pathname === "/koreader-setup") {
    e.respondWith(networkFirst(req, "/koreader-setup"));
    return;
  }
  if (KEPT.test(url.pathname) || url.pathname.indexOf("/static/") === 0 || url.pathname === "/site-logo.png" ||
      url.pathname.indexOf("/koreader-setup") === 0) {
    e.respondWith(networkFirst(req, url.pathname + url.search));
  }
});
