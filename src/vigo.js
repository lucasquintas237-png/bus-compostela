/**
 * Vigo (Vitrasa) — datos abiertos del Concello de Vigo, en la forma de la API de TUSSA.
 *   Tiempo real: datos.vigo.org/vci_api_app/api2.jsp · Paradas: /data/transporte/paradas.json
 *   Avisos: /data/avisos/avisos_transporte_{es,ga}.json · Líneas/trayectos/horarios: GTFS → /data/vigo/*.json
 * Fuente de los datos: Ayuntamiento de Vigo (https://datos.vigo.org), CC BY 4.0.
 */
import { UA, ID, TTL, json, normLine, title, cached, localTime, commonStopRoutes } from "./common.js";

const OPEN = "https://datos.vigo.org";
export const inVigo = (lat, lon) => lat > 42.05 && lat < 42.35 && lon > -8.95 && lon < -8.55;

async function upstream(path, latin1 = false) {
  const r = await fetch(OPEN + path, { headers: { "User-Agent": UA, Accept: "application/json" }, signal: AbortSignal.timeout(10000) });
  if (!r.ok) throw new Error("upstream " + r.status);
  if (!latin1) return r.json();
  return JSON.parse(new TextDecoder("iso-8859-1").decode(await r.arrayBuffer()));
}

let STATIC = null;
async function staticData(env) {
  if (STATIC) return STATIC;
  const get = async f => (await env.ASSETS.fetch(new Request("https://assets.local/data/vigo/" + f))).json();
  const [lineas, trayectos, horarios] = await Promise.all([get("lineas.json"), get("trayectos.json"), get("horarios.json")]);
  const bySin = {};
  for (const l of lineas) bySin[normLine(l.sinoptico)] = l;
  const trayById = {};
  for (const [lid, ts] of Object.entries(trayectos)) for (const t of ts) trayById[t.id] = { ...t, lineaId: +lid };
  return (STATIC = { lineas, trayectos, horarios, bySin, trayById });
}
const lineOf = (S, sin) => S.bySin[normLine(sin)] || null;
const lineRef = (S, sin) => { const l = lineOf(S, sin); return { sinoptico: l ? l.sinoptico : String(sin).trim(), estilo: l ? l.estilo : "#607d8b" }; };

async function allStops(env, ctx) {
  const S = await staticData(env);
  return cached("vigo-paradas-v1", TTL.day, ctx, async () => (await upstream("/data/transporte/paradas.json")).map(p => ({
    id: p.id, codigo: String(p.id), nombre: String(p.nombre || "").replace(/\s{2,}/g, " ").trim(), zona: "",
    coordenadas: { latitud: p.lat, longitud: p.lon },
    lineas: String(p.lineas || "").split(",").map(s => s.trim()).filter(Boolean).map(s => lineRef(S, s)),
  })));
}

async function liveStop(env, ctx, id) {
  const S = await staticData(env);
  const raw = await cached("vigo-est-" + id, TTL.live, ctx, () => upstream(`/vci_api_app/api2.jsp?id=${id}&ttl=5&tipo=TRANSPORTE-ESTIMACION-PARADA`, true));
  const p = raw.parada && raw.parada[0];
  if (!p) return null;
  const now = Date.now(), groups = new Map();
  for (const e of raw.estimaciones || []) {
    const key = normLine(e.linea) + "|" + e.ruta, g = groups.get(key);
    if (!g) groups.set(key, { e, more: [] }); else if (e.minutos < g.e.minutos) { g.more.push(g.e.minutos); g.e = e; } else g.more.push(e.minutos);
  }
  const lineas = [...groups.values()].map(({ e, more }) => {
    const l = lineOf(S, e.linea);
    return { id: l ? l.id : 0, sinoptico: l ? l.sinoptico : String(e.linea).trim(), nombre: title(e.ruta), estilo: l ? l.estilo : "#607d8b",
      proximoPaso: localTime(now + e.minutos * 60000), minutosProximoPaso: Math.max(0, e.minutos), metros: e.metros, siguientes: more.sort((a, b) => a - b) };
  }).sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso);
  return { id: p.stop_vitrasa, codigo: String(p.stop_vitrasa), nombre: String(p.nombre || "").replace(/\s{2,}/g, " ").trim(), zona: "",
    coordenadas: { latitud: p.latitud, longitud: p.longitud }, lineas };
}

async function incidents(env, ctx, lang) {
  const S = await staticData(env);
  const file = lang === "gl" ? "ga" : "es";
  const raw = await cached("vigo-avisos-" + file, TTL.short, ctx, () => upstream(`/data/avisos/avisos_transporte_${file}.json`));
  const today = new Date().toISOString().slice(0, 10);
  return raw.filter(a => !a.fecha_fin || a.fecha_fin >= today).map(a => ({
    id: a.id, stamp: Date.parse(a.fecha_inicio) || null, titulo: title(a.titulo || ""), descripcion: a.resumen || "", inicio: a.fecha_inicio, fin: a.fecha_fin,
    lineas: String(a.lineas_afectadas || "").split(",").map(s => s.trim()).filter(Boolean).map(s => lineRef(S, s)), paradas: [],
  })).sort((a, b) => (b.stamp || 0) - (a.stamp || 0));
}

/** Devuelve la respuesta para /vigo/api/<p…>, o null si la ruta no existe. */
export async function vigoApi(p, q, env, ctx) {
  const S = await staticData(env);
  const common = await commonStopRoutes(p, q, () => allStops(env, ctx), inVigo);
  if (common) return common;
  if (p[0] === "paradas" && p.length === 2 && ID.test(p[1])) {
    const s = await liveStop(env, ctx, p[1]);
    return s ? json(s, 200, TTL.live) : json({ error: "No existe" }, 404);
  }
  if (p[0] === "lineas") {
    if (p.length === 1) return json(S.lineas.map(l => ({ ...l, empresa: "Vitrasa", incidencias: 0 })), 200, TTL.day);
    const l = S.lineas.find(x => String(x.id) === p[1]);
    if (!l) return json({ error: "No existe" }, 404);
    if (p.length === 2) return json({ ...l, informacion: S.horarios[l.id] || "", trayectos: [], incidencias: [] }, 200, TTL.day);
    if (p.length === 3 && p[2] === "trayectos") return json((S.trayectos[l.id] || []).map(({ id, nombre, sentido }) => ({ id, nombre, sentido })), 200, TTL.day);
    if (p.length === 4 && p[2] === "parada" && ID.test(p[3])) {
      const s = await liveStop(env, ctx, p[3]);
      return s ? json({ ...s, lineas: s.lineas.filter(x => x.id === l.id) }, 200, TTL.live) : json({ error: "No existe" }, 404);
    }
  }
  if (p[0] === "trayectos" && p.length === 3 && ID.test(p[1]) && p[2] === "paradas") {
    const t = S.trayById[p[1]];
    if (!t) return json({ error: "No existe" }, 404);
    const m = {}; for (const s of await allStops(env, ctx)) m[s.id] = s;
    return json(t.paradas.map(id => m[id]).filter(Boolean), 200, TTL.day);
  }
  if (p[0] === "incidencias" && p.length === 1) return json(await incidents(env, ctx, q.get("lang")), 200, TTL.short);
  if (p[0] === "lugares-interes") return json([], 200, TTL.day);
  return null;
}
