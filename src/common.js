/** Utilidades compartidas por los adaptadores de ciudad (todas devuelven la forma de la API de TUSSA). */

export const UA = "bus-galicia-worker/1.0 (unofficial client)";
export const ID = /^\d{1,6}$/;
export const TTL = { live: 15, short: 300, hour: 3600, day: 86400 };
export const CORS = { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Methods": "GET, OPTIONS", "Access-Control-Allow-Headers": "Content-Type", "X-Content-Type-Options": "nosniff" };

export const json = (data, status = 200, ttl = 0) => new Response(JSON.stringify(data), {
  status,
  headers: { "Content-Type": "application/json; charset=utf-8", ...CORS, ...(ttl ? { "Cache-Control": `public, max-age=${Math.min(ttl, 60)}, s-maxage=${ttl}` } : {}) },
});

export const normLine = s => String(s || "").toUpperCase().replace(/[\s.\-]+/g, "");
export const fold = s => String(s || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
export const title = s => String(s || "").toLowerCase().replace(/(^|[\s(\/–-])(\p{L})/gu, (_, a, b) => a + b.toUpperCase())
  .replace(/\b(Da|De|Do|Das|Dos|E|A|O|La|El|Y)\b/g, w => w.toLowerCase()).replace(/^\p{L}/u, c => c.toUpperCase());
export const haversine = (a, b, c, d) => { const R = 6371000, r = Math.PI / 180, x = (c - a) * r, y = (d - b) * r;
  const h = Math.sin(x / 2) ** 2 + Math.cos(a * r) * Math.cos(c * r) * Math.sin(y / 2) ** 2; return 2 * R * Math.asin(Math.sqrt(h)); };

/** Almacén de caché: el del edge en Cloudflare; dentro de la app (plan B sin Worker) uno en memoria. */
export const store = () => globalThis.__busCache || caches.default;
/** Peticiones: fetch normal en Cloudflare; dentro de la app, las nativas de Capacitor (sin CORS). */
export const doFetch = (url, opt) => (globalThis.__busFetch || fetch)(url, opt);

/** Caché en el edge de un JSON producido por `producer` (clave interna, no pública). */
export async function cached(key, ttl, ctx, producer) {
  const req = new Request("https://cache.bus-galicia/" + encodeURIComponent(key));
  const hit = await store().match(req);
  if (hit) return hit.json();
  const data = await producer();
  ctx.waitUntil(store().put(req, new Response(JSON.stringify(data), { headers: { "Cache-Control": `s-maxage=${ttl}` } })));
  return data;
}

export const localTime = ms => new Intl.DateTimeFormat("sv-SE", { timeZone: "Europe/Madrid", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" }).format(new Date(ms));

/** Rutas comunes a varias ciudades: todas las paradas, buscar y cercanas, a partir de allStops(). */
export async function commonStopRoutes(p, q, allStops, inCity) {
  if (p[0] === "paradas" && p.length === 1) return json(await allStops(), 200, TTL.day);
  if (p[0] === "paradas" && p.length === 2 && p[1] === "buscar") {
    const t = fold((q.get("q") || "").trim());
    if (!t || t.length > 60) return json({ error: "q no válido" }, 400);
    return json((await allStops()).filter(s => fold(s.nombre).includes(t) || s.codigo === t || String(s.id) === t).slice(0, 60), 200, TTL.hour);
  }
  if (p[0] === "cerca" && p.length === 1) {
    const lat = +q.get("lat"), lon = +q.get("lon");
    if (!inCity(lat, lon)) return json({ error: "Fuera de la ciudad" }, 400);
    return json((await allStops()).map(s => ({ ...s, distancia: haversine(lat, lon, s.coordenadas.latitud, s.coordenadas.longitud) }))
      .sort((a, b) => a.distancia - b.distancia).slice(0, 30), 200, TTL.short);
  }
  return null;
}
