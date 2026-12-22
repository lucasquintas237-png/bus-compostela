/**
 * Bus Compostela — Cloudflare Worker
 *
 * - Sirve la web estática (carpeta /public) mediante Workers Static Assets.
 * - Expone /api/* (Santiago): desde el 15/12/2026 lee los datos públicos de STELA (bus.stela.gal, la web
 *   oficial del nuevo bus urbano) y los devuelve en la forma de la antigua API de TUSSA, con caché en el edge.
 *   Así la web, la app y el widget no cambian, y se reduce mucho el número de peticiones a su servidor.
 *
 * API no oficial: puede cambiar sin aviso.
 */

import { vigoApi } from "./vigo.js";
import { corunaApi } from "./coruna.js";
import { xuntaApi } from "./xunta.js";
import { stelaApi, cronPuntualidad } from "./stela.js";
import { json as cjson } from "./common.js";

const UA = "bus-compostela-worker/1.0 (unofficial client)";

// Tiempos de caché (segundos)
const TTL = { live: 15, short: 300, hour: 3600, day: 86400 };

const ENDPOINTS = [
  ["GET /api/paradas", "Todas las paradas (≈750) con coordenadas y líneas", "day"],
  ["GET /api/paradas/{id}", "Parada + próximos pasos en tiempo real", "live"],
  ["GET /api/paradas/buscar?q=texto", "Buscar paradas por nombre", "hour"],
  ["GET /api/cerca?lat=..&lon=..", "Paradas cercanas con distancia en metros", "short"],
  ["GET /api/lineas", "Todas las líneas", "hour"],
  ["GET /api/lineas/{id}?lang=es|gl|en", "Ficha de línea (trayectos y enlace a los horarios oficiales)", "hour"],
  ["GET /api/lineas/{id}/trayectos", "Trayectos de una línea", "day"],
  ["GET /api/lineas/{id}/parada/{idParada}", "Próximo paso de una línea en una parada", "live"],
  ["GET /api/trayectos/{id}/paradas", "Paradas de un trayecto, en orden y con su minuto de paso", "day"],
  ["GET /api/trayectos/{id}/recorrido", "Trazado del trayecto por las calles", "day"],
  ["GET /api/ir?desde=lat,lon&hasta=lat,lon", "Cómo ir de un sitio a otro ahora: bus directo o con un transbordo, con el tiempo real", "live"],
  ["GET /api/lugares?q=texto", "Buscar sitios de Santiago (calles, plazas, hospitales…) con su posición", "day"],
  ["GET /api/vehiculos", "Posición GPS de los buses (se actualiza cada 30–60 s)", "live"],
  ["GET /api/incidencias?lang=es|gl|en", "Avisos e incidencias del servicio", "short"],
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

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "GET, OPTIONS",
  "Access-Control-Allow-Headers": "Content-Type",
  "X-Content-Type-Options": "nosniff",
};

/* ---------- límite de peticiones por IP (binding de Cloudflare; sin él, p. ej. en `wrangler dev`, no se limita) ----------
   GENERAL: todo /api. CARAS: las que llaman a STELA, a la Xunta o a OSRM con lo que manda el usuario
   (la caché no las frena: basta con cambiar un poco la petición). */
const CARAS = /^\/(?:(?:santiago|vigo|coruna)\/)?api\/(?:tiempos|lugares|ir|ruta)\/?$|^\/xunta\/api\/(?:buscar|viajes|salidas)\/?$/;
async function limitado(request, env) {
  const ip = request.headers.get("cf-connecting-ip");
  if (!ip || request.method === "OPTIONS") return null;
  const caro = CARAS.test(new URL(request.url).pathname);
  for (const [lim, si, k] of [[env.LIMITE_API, true, "api"], [env.LIMITE_CARAS, caro, "caras"]]) {
    if (!lim || !si) continue;
    const { success } = await lim.limit({ key: k + ":" + ip });
    if (!success) return new Response(JSON.stringify({ error: "Demasiadas peticiones seguidas. Espera un minuto." }), {
      status: 429, headers: { "Content-Type": "application/json; charset=utf-8", "Retry-After": "60", ...CORS },
    });
  }
  return null;
}

function json(data, status = 200, extra = {}) {
  return new Response(JSON.stringify(data, null, status === 200 && Array.isArray(data?.endpoints) ? 2 : 0), {
    status,
    headers: { "Content-Type": "application/json; charset=utf-8", ...CORS, ...extra },
  });
}

async function handleApi(request, env, ctx) {
  const url = new URL(request.url);
  if (request.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (request.method !== "GET") return json({ error: "Solo se permite GET" }, 405, { Allow: "GET, OPTIONS" });

  if (url.pathname === "/api" || url.pathname === "/api/") {
    return json({
      name: "Bus Compostela API (no oficial)",
      source: "Datos públicos de STELA, el bus urbano de Santiago de Compostela (bus.stela.gal)",
      note: "Adaptador de solo lectura con caché, en la forma de la antigua API de TUSSA. Puede cambiar sin aviso.",
      endpoints: ENDPOINTS.map(([route, description, ttl]) => ({ route, description, cacheSeconds: TTL[ttl] })),
    });
  }

  if (url.pathname.replace(/\/+$/, "") === "/api/ruta") return handleRoute(url, ctx);

  const p = url.pathname.replace(/\/+$/, "").split("/").slice(2); // quita "", "api"
  try {
    const res = await stelaApi(p, url.searchParams, env, ctx);
    return res || json({ error: "Ruta no encontrada o parámetros no válidos", docs: "/api" }, 404);
  } catch (e) {
    return json({ error: "No se pudo contactar con el servidor de STELA", detalle: String(e && e.message || e).slice(0, 160) }, 502);
  }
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
    if (/^\/((santiago|vigo|coruna|xunta)\/)?api(\/|$)/.test(url.pathname)) {
      const no = await limitado(request, env);
      if (no) return no;
    }
    // Santiago (STELA): /api/… (compatibilidad con las apps ya instaladas) y /santiago/api/…
    if (url.pathname === "/api" || url.pathname.startsWith("/api/")) return handleApi(request, env, ctx);
    const m = /^\/(santiago|vigo|coruna|xunta)\/api(\/.*)?$/.exec(url.pathname);
    if (m) {
      if (m[1] === "santiago") {
        const u = new URL(request.url); u.pathname = "/api" + (m[2] || "");
        return handleApi(new Request(u.toString(), request), env, ctx);
      }
      return handleCity(m[1], m[2] || "", request, env, ctx);
    }
    return env.ASSETS.fetch(request);
  },
  // cada 2 min: puntualidad real de STELA
  async scheduled(event, env, ctx) {
    ctx.waitUntil(cronPuntualidad(env, ctx).then(r => console.log("puntualidad", JSON.stringify(r))).catch(e => console.log("puntualidad error", String(e))));
  },
};
