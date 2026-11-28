/**
 * Bus Compostela — Cloudflare Worker
 *
 * - Sirve la web estática (carpeta /public) mediante Workers Static Assets.
 * - Expone /api/*: un proxy de solo lectura, con lista blanca de rutas y caché en el edge,
 *   sobre la API interna de MáisBus (TUSSA). Así la web no depende del CORS de TUSSA
 *   y se reduce mucho el número de peticiones a su servidor.
 *
 * API no oficial: puede cambiar sin aviso.
 */

import { vigoApi } from "./vigo.js";
import { corunaApi } from "./coruna.js";
import { xuntaApi } from "./xunta.js";
import { json as cjson } from "./common.js";

const UPSTREAM = "https://app.tussa.org/tussa/api";
const UA = "bus-compostela-worker/1.0 (unofficial client)";

const ID = /^\d{1,6}$/;
const LANGS = new Set(["es", "gl", "en"]);

// Tiempos de caché (segundos)
const TTL = { live: 15, short: 300, hour: 3600, day: 86400 };

const ENDPOINTS = [
  ["GET /api/paradas", "Todas las paradas (≈700) con coordenadas y líneas", "day"],
  ["GET /api/paradas/{id}", "Parada + próximos pasos en tiempo real", "live"],
  ["GET /api/paradas/buscar?q=texto", "Buscar paradas por nombre", "hour"],
  ["GET /api/cerca?lat=..&lon=..", "Paradas cercanas con distancia en metros", "short"],
  ["GET /api/lineas", "Todas las líneas", "hour"],
  ["GET /api/lineas/{id}?lang=es|gl|en", "Ficha de línea con horarios (HTML)", "hour"],
  ["GET /api/lineas/{id}/trayectos", "Trayectos de una línea", "day"],
  ["GET /api/lineas/{id}/parada/{idParada}", "Próximo paso de una línea en una parada", "live"],
  ["GET /api/trayectos/{id}/paradas", "Paradas de un trayecto", "day"],
  ["GET /api/incidencias?lang=es|gl|en", "Avisos e incidencias del servicio", "short"],
  ["GET /api/lugares-interes", "Puntos de interés de la ciudad", "day"],
  ["GET /api/ruta?from=lat,lon&to=lat,lon", "Ruta a pie (OSRM de FOSSGIS / OpenStreetMap)", "hour"],
];

const ROUTER = "https://routing.openstreetmap.de/routed-foot/route/v1/driving";
const inSantiago = (lat, lon) => lat > 42.7 && lat < 43.05 && lon > -8.75 && lon < -8.35;
// rutas a pie: dentro de Galicia (Santiago, Vigo, A Coruña)
const inGalicia = (lat, lon) => lat > 41.8 && lat < 43.85 && lon > -9.4 && lon < -6.7;
const parsePoint = s => {
  const m = /^(-?\d{1,3}\.\d+),(-?\d{1,3}\.\d+)$/.exec(s || "");
  if (!m) return null;
  const lat = Number(m[1]), lon = Number(m[2]);
  return inGalicia(lat, lon) ? [Number(lat.toFixed(5)), Number(lon.toFixed(5))] : null;
};

/** Ruta a pie: se piden solo los datos necesarios y se devuelve una versión reducida. */
async function handleRoute(url, ctx) {
  const from = parsePoint(url.searchParams.get("from")), to = parsePoint(url.searchParams.get("to"));
  if (!from || !to) return json({ error: "from/to deben ser lat,lon dentro de Santiago" }, 400);
  const keyUrl = new URL(url.origin + "/api/ruta");
  keyUrl.searchParams.set("from", from.join(",")); keyUrl.searchParams.set("to", to.join(","));
  const cacheKey = new Request(keyUrl.toString());
  const hit = await caches.default.match(cacheKey);
  if (hit) return hit;
  let r;
  try {
    r = await fetch(`${ROUTER}/${from[1]},${from[0]};${to[1]},${to[0]}?overview=full&geometries=geojson&steps=true`, {
      headers: { "User-Agent": UA, Accept: "application/json" },
      signal: AbortSignal.timeout(10000),
    });
  } catch { return json({ error: "No se pudo calcular la ruta" }, 502); }
  if (!r.ok) return json({ error: `El servidor de rutas respondió ${r.status}` }, 502);
  const data = await r.json();
  const route = data.routes && data.routes[0];
  if (!route) return json({ error: "No hay ruta a pie" }, 404);
  const out = {
    distance: Math.round(route.distance),
    duration: Math.round(route.duration),
    coordinates: route.geometry.coordinates.map(([lon, lat]) => [Number(lat.toFixed(6)), Number(lon.toFixed(6))]),
    steps: route.legs[0].steps.map(s => ({
      distance: Math.round(s.distance), duration: Math.round(s.duration), name: s.name || "",
      type: s.maneuver.type, modifier: s.maneuver.modifier || "",
      location: [s.maneuver.location[1], s.maneuver.location[0]],
    })),
    attribution: "Rutas © OpenStreetMap, OSRM (FOSSGIS)",
  };
  const res = new Response(JSON.stringify(out), {
    headers: { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "public, max-age=300, s-maxage=3600", ...CORS },
  });
  ctx.waitUntil(caches.default.put(cacheKey, res.clone()));
  return res;
}

/** Traduce una ruta pública a la petición equivalente en TUSSA, o null si no está permitida. */
function resolve(url) {
  const p = url.pathname.replace(/\/+$/, "").split("/").slice(2); // quita "", "api"
  const q = url.searchParams;
  const lang = LANGS.has(q.get("lang")) ? q.get("lang") : "es";
  const get = (path, ttl) => ({ method: "GET", path, ttl });
  const post = (path, body, ttl) => ({ method: "POST", path, body, ttl });

  switch (p[0]) {
    case "paradas":
      if (p.length === 1) return post("/paradas", { nombre: "" }, TTL.day);
      if (p.length === 2 && p[1] === "buscar") {
        const text = (q.get("q") || "").trim();
        if (!text || text.length > 60) return null;
        return post("/paradas", { nombre: text }, TTL.hour);
      }
      if (p.length === 2 && ID.test(p[1])) return get(`/paradas/${p[1]}`, TTL.live);
      return null;
    case "cerca": {
      const lat = Number(q.get("lat")), lon = Number(q.get("lon"));
      // Solo coordenadas razonables alrededor de Santiago de Compostela
      if (!(lat > 42.7 && lat < 43.05 && lon > -8.75 && lon < -8.35)) return null;
      return post(`/paradas/${lat.toFixed(5)}/${lon.toFixed(5)}`, {}, TTL.short);
    }
    case "lineas":
      if (p.length === 1) return get("/lineas", TTL.hour);
      if (!ID.test(p[1] || "")) return null;
      if (p.length === 2) return get(`/lineas/${p[1]}?lang=${lang}`, TTL.hour);
      if (p.length === 3 && p[2] === "trayectos") return get(`/lineas/${p[1]}/trayectos`, TTL.day);
      if (p.length === 4 && p[2] === "parada" && ID.test(p[3])) return get(`/lineas/${p[1]}/parada/${p[3]}`, TTL.live);
      return null;
    case "trayectos":
      if (p.length === 3 && ID.test(p[1]) && p[2] === "paradas") return get(`/trayectos/${p[1]}/paradas`, TTL.day);
      return null;
    case "incidencias":
      if (p.length === 1) return get(`/incidencias?lang=${lang}`, TTL.short);
      return null;
    case "lugares-interes":
      if (p.length === 1) return get("/lugares-interes", TTL.day);
      if (p.length === 2 && ID.test(p[1])) return get(`/lugares-interes/${p[1]}`, TTL.day);
      return null;
  }
  return null;
}

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
};

function json(data, status = 200, extra = {}) {
  return new Response(JSON.stringify(data, null, status === 200 && Array.isArray(data?.endpoints) ? 2 : 0), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...CORS, ...extra },
  });
}

async function handleApi(request, ctx) {
  const url = new URL(request.url);
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (request.method !== "GET") return json({ error: "Solo se permite GET" }, 405, { Allow: "GET, OPTIONS" });

  if (url.pathname === "/api" || url.pathname === "/api/") {
    return json({
      name: "Bus Compostela API (no oficial)",
      source: "API interna de la app MáisBus (TUSSA, Santiago de Compostela)",
      note: "Proxy de solo lectura con caché. Puede cambiar sin aviso.",
      endpoints: ENDPOINTS.map(([route, description, ttl]) => ({ route, description, cacheSeconds: TTL[ttl] })),
    });
  }

  if (url.pathname.replace(/\/+$/, "") === "/api/ruta") return handleRoute(url, ctx);

  const target = resolve(url);
  if (!target) return json({ error: "Ruta no encontrada o parámetros no válidos", docs: "/api" }, 404);

  // Clave de caché normalizada (solo los parámetros que usamos)
  const keyUrl = new URL(url.origin + url.pathname);
  for (const k of ["q", "lat", "lon", "lang"]) if (url.searchParams.has(k)) keyUrl.searchParams.set(k, url.searchParams.get(k));
  const cacheKey = new Request(keyUrl.toString(), { method: "GET" });
  const cache = caches.default;
  const hit = await cache.match(cacheKey);
  if (hit) return hit;

  let upstream;
  try {
    upstream = await fetch(UPSTREAM + target.path, {
      method: target.method,
      headers: { "User-Agent": UA, Accept: "application/json", ...(target.method === "POST" ? { "Content-Type": "application/json" } : {}) },
      body: target.method === "POST" ? JSON.stringify(target.body) : undefined,
      signal: AbortSignal.timeout(10000),
    });
  } catch {
    return json({ error: "No se pudo contactar con el servidor de TUSSA" }, 502);
  }
  if (upstream.status === 500) return json({ error: "No existe" }, 404);
  if (!upstream.ok) return json({ error: `TUSSA respondió ${upstream.status}` }, 502);

  const body = await upstream.text();
  const res = new Response(body || "null", {
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": `public, max-age=${Math.min(target.ttl, 60)}, s-maxage=${target.ttl}`,
      ...CORS,
    },
  });
  ctx.waitUntil(cache.put(cacheKey, res.clone()));
  return res;
}

/** /vigo/api/… y /coruna/api/…: adaptadores que devuelven la misma forma que TUSSA. */
async function handleCity(city, rest, request, env, ctx) {
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (request.method !== "GET") return cjson({ error: "Solo se permite GET" }, 405);
  const url = new URL(request.url);
  const p = rest.replace(/\/+$/, "").split("/").filter(Boolean);
  if (p[0] === "ruta" && p.length === 1) return handleRoute(url, ctx);
  if (!p.length) return cjson({ name: `Bus Galicia API (no oficial) · ${city}`, endpoints: ENDPOINTS.map(([route, description]) => ({ route: `/${city}` + route.slice(4), description })),
    source: ({ vigo: "Fuente de los datos: Ayuntamiento de Vigo — https://datos.vigo.org (CC BY 4.0)", coruna: "API interna de iTranvías (Cía. Tranvías de La Coruña)", xunta: "Servidor de la app Transporte Público de Galicia (Xunta)" })[city] });
  try {
    const res = await ({ vigo: vigoApi, coruna: corunaApi, xunta: xuntaApi })[city](p, url.searchParams, env, ctx);
    return res || cjson({ error: "Ruta no encontrada o parámetros no válidos", docs: `/${city}/api` }, 404);
  } catch (e) {
    return cjson({ error: ({ vigo: "No se pudo contactar con los datos abiertos de Vigo", coruna: "No se pudo contactar con iTranvías", xunta: "No se pudo contactar con el servidor de la Xunta" })[city], detalle: String(e && e.message || e).slice(0, 160) }, 502);
  }
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    // Santiago (TUSSA): /api/… (compatibilidad con las apps ya instaladas) y /santiago/api/…
    if (url.pathname === "/api" || url.pathname.startsWith("/api/")) return handleApi(request, ctx);
    const m = /^\/(santiago|vigo|coruna|xunta)\/api(\/.*)?$/.exec(url.pathname);
    if (m) {
      if (m[1] === "santiago") {
        const u = new URL(request.url); u.pathname = "/api" + (m[2] || "");
        return handleApi(new Request(u.toString(), request), ctx);
      }
      return handleCity(m[1], m[2] || "", request, env, ctx);
    }
    return env.ASSETS.fetch(request);
  },
};
