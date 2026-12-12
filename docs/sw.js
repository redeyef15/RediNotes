// Keeps the app itself on the device so it opens with no internet.
// Your notes are not stored here; they live in your RediNotes folder or the browser copy.
const VERSION = "redinotes-v17";
const FILES = [
  "./", "index.html", "app.css", "manifest.webmanifest",
  "js/app.js", "js/db.js", "js/fs.js", "js/store.js", "js/search.js", "js/media.js", "js/sync.js",
  "vendor/pdf.min.mjs", "vendor/pdf.worker.min.mjs", "vendor/heic2any.min.js",
  "icons/icon-192.png", "icons/icon-512.png", "icons/apple-touch-icon.png",
];

self.addEventListener("install", (e) => {
  e.waitUntil(caches.open(VERSION).then((c) => c.addAll(FILES)).then(() => self.skipWaiting()));
});

self.addEventListener("activate", (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== VERSION).map((k) => caches.delete(k))))
      .then(() => self.clients.claim())
  );
});

// Use the network when it's there (so updates show up), and the saved copy when it isn't.
self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (e.request.method !== "GET" || url.origin !== location.origin) return;
  // "no-cache" makes the browser check GitHub for a newer copy every time,
  // instead of reusing its own 10-minute copy.
  e.respondWith(
    fetch(e.request.url, { cache: "no-cache" })
      .then((res) => {
        if (res.ok) {
          const copy = res.clone();
          caches.open(VERSION).then((c) => c.put(e.request, copy));
        }
        return res;
      })
      .catch(() => caches.match(e.request, { ignoreSearch: true }).then((r) => r || caches.match("index.html")))
  );
});
