/* Bus Compostela — service worker (solo en la web; la app Android no lo usa).
 * - La interfaz (HTML, CSS, JS, fuentes, iconos, Leaflet) se sirve desde caché y se actualiza en segundo plano.
 * - Datos que cambian poco (paradas, líneas, trayectos, avisos): red primero y, sin conexión, la última copia.
 * - Tiempos en tiempo real: siempre de la red (una copia vieja daría minutos falsos).
 */
const VERSION = "v1";
const SHELL = `shell-${VERSION}`, DATA = `data-${VERSION}`;
const SHELL_FILES = ["./", "index.html", "css/app.css", "js/app.js", "fonts/fonts.css",
  "fonts/material-symbols-rounded.woff2", "fonts/roboto-flex-latin.woff2", "fonts/roboto-flex-latin-ext.woff2",
  "icons/icon-192.png", "manifest.webmanifest"];

self.addEventListener("install", e => {
  e.waitUntil(caches.open(SHELL).then(c => c.addAll(SHELL_FILES)).then(() => self.skipWaiting()));
});
self.addEventListener("activate", e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== SHELL && k !== DATA).map(k => caches.delete(k))))
    .then(() => self.clients.claim()));
});

const LIVE = /\/api\/(paradas\/\d+|lineas\/\d+\/parada\/\d+|cerca|estado|ruta)(\/|$|\?)/;

async function staleWhileRevalidate(req) {
  const cache = await caches.open(SHELL);
  const hit = await cache.match(req, { ignoreSearch: req.mode === "navigate" });
  const net = fetch(req).then(r => { if (r.ok || r.type === "opaque") cache.put(req, r.clone()); return r; }).catch(() => null);
  return hit || (await net) || (req.mode === "navigate" ? cache.match("index.html") : Response.error());
}
async function networkFirst(req) {
  const cache = await caches.open(DATA);
  try {
    const r = await fetch(req);
    if (r.ok) cache.put(req, r.clone());
    return r;
  } catch {
    return (await cache.match(req)) || new Response(JSON.stringify({ error: "Sin conexión" }), { status: 503, headers: { "Content-Type": "application/json" } });
  }
}

self.addEventListener("fetch", e => {
  const req = e.request;
  if (req.method !== "GET") return;
  const url = new URL(req.url);
  if (/\/(api|santiago\/api|xunta\/api)(\/|$)/.test(url.pathname)) {
    if (LIVE.test(url.pathname + url.search)) return;      // tiempo real: directo a la red
    e.respondWith(networkFirst(req));
    return;
  }
  if (url.origin === location.origin || url.hostname === "unpkg.com") e.respondWith(staleWhileRevalidate(req));
});
