/**
 * A Coruña (Cía. de Tranvías de La Coruña) — API interna de la app iTranvías, en la forma de la API de TUSSA.
 *   func=7 → líneas, rutas (paradas en orden), paradas con coordenadas y tarifas (se cachea un día)
 *   func=0 → próximos buses de una parada: minutos ("tiempo", "<1" = llegando) y metros ("distancia")
 * API no oficial: puede cambiar sin aviso. Se cachea para no cargar su servidor.
 */
import { UA, ID, TTL, json, title, cached, localTime, commonStopRoutes } from "./common.js";

const ITR = "https://itranvias.com/queryitr_v3.php";
export const inCoruna = (lat, lon) => lat > 43.25 && lat < 43.42 && lon > -8.55 && lon < -8.25;

async function itr(func, dato) {
  const r = await fetch(`${ITR}?func=${func}&dato=${encodeURIComponent(dato)}`, {
    headers: { "User-Agent": UA, Accept: "application/json, text/javascript, */*", Referer: "https://itranvias.com/", "Accept-Language": "es-ES,es;q=0.9" },
    signal: AbortSignal.timeout(10000) });
  if (!r.ok) throw new Error("itranvias " + r.status);
  const j = JSON.parse(await r.text());
  if (j.resultado !== "OK") throw new Error("itranvias " + (j.error || "error"));
  return j;
}

/** Datos generales (líneas, rutas, paradas y tarifas) ya convertidos. Vienen de /data/coruna/info.json
 *  (scripts/build-coruna-data.js): iTranvías responde 429 a las IP de Cloudflare. */
let INFO = null;
async function info(env) {
  if (INFO) return INFO;
  {
    const a = await (await env.ASSETS.fetch(new Request("https://assets.local/data/coruna/info.json"))).json();
    const lineas = a.lineas.map(l => ({
      id: l.id, codigo: String(l.id), sinoptico: l.lin_comer, nombre: `${l.nombre_orig} / ${l.nombre_dest}`, estilo: "#" + String(l.color || "607d8b").toLowerCase(),
      orig: l.nombre_orig, dest: l.nombre_dest,
      rutas: l.rutas.map((r, i) => ({ id: r.ruta, paradas: r.paradas, sentido: i === 0 ? "IDA" : i === 1 ? "VUELTA" : "VARIANTE",
        nombre: (r.nombre_orig && r.nombre_dest) ? `${r.nombre_orig} → ${r.nombre_dest}` : i === 0 ? `${l.nombre_orig} → ${l.nombre_dest}` : i === 1 ? `${l.nombre_dest} → ${l.nombre_orig}` : `Variante ${i - 1}` })),
    }));
    const lid = {}; for (const l of lineas) lid[l.id] = l;
    const paradas = a.paradas.map(p => ({
      id: p.id, codigo: String(p.id), nombre: p.nombre, zona: "", coordenadas: { latitud: p.posy, longitud: p.posx },
      lineas: (p.enlaces || []).map(x => lid[x]).filter(Boolean).map(l => ({ sinoptico: l.sinoptico, estilo: l.estilo })),
    }));
    const t = a.precios && a.precios.tarifas || [];
    const tarifas = t.length ? `<p><b>Tarifas</b></p><ul>${t.map(x => `<li>${x.tarifa}: ${Number(x.precio).toFixed(2).replace(".", ",")} €</li>`).join("")}</ul>` : "";
    return (INFO = { lineas, paradas, tarifas });
  }
}

/** Tiempo real desde el Worker (puede fallar con 429; la app lo pide directamente desde el móvil). */
async function liveStop(env, ctx, id) {
  const I = await info(env);
  const stop = I.paradas.find(s => String(s.id) === String(id));
  if (!stop) return null;
  const raw = await cached("coruna-est-" + id, TTL.live, ctx, () => itr(0, id));
  const now = Date.now();
  const lineas = ((raw.buses && raw.buses.lineas) || []).map(x => {
    const l = I.lineas.find(y => y.id == x.linea);
    const buses = (x.buses || []).map(b => ({ min: String(b.tiempo).includes("<") ? 0 : Math.max(0, parseInt(b.tiempo, 10) || 0), m: b.distancia, estado: b.estado }))
      .sort((a, b) => a.min - b.min);
    if (!buses.length) return null;
    return { id: l ? l.id : +x.linea, sinoptico: l ? l.sinoptico : String(x.linea), nombre: l ? l.nombre : "", estilo: l ? l.estilo : "#607d8b",
      proximoPaso: localTime(now + buses[0].min * 60000), minutosProximoPaso: buses[0].min, metros: buses[0].m, siguientes: buses.slice(1).map(b => b.min) };
  }).filter(Boolean).sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso);
  return { ...stop, lineas };
}

/** Devuelve la respuesta para /coruna/api/<p…>, o null si la ruta no existe. */
export async function corunaApi(p, q, env, ctx) {
  const I = await info(env);
  const common = await commonStopRoutes(p, q, async () => I.paradas, inCoruna);
  if (common) return common;
  if (p[0] === "paradas" && p.length === 2 && ID.test(p[1])) {
    const s = await liveStop(env, ctx, p[1]);
    return s ? json(s, 200, TTL.live) : json({ error: "No existe" }, 404);
  }
  if (p[0] === "lineas") {
    if (p.length === 1) return json(I.lineas.map(({ rutas, orig, dest, ...l }) => ({ ...l, empresa: "Tranvías de A Coruña", incidencias: 0 })), 200, TTL.day);
    const l = I.lineas.find(x => String(x.id) === p[1]);
    if (!l) return json({ error: "No existe" }, 404);
    const { rutas, orig, dest, ...base } = l;
    if (p.length === 2) return json({ ...base, trayectos: [], incidencias: [],
      informacion: `<p>${l.orig} ↔ ${l.dest}</p><p>Los horarios completos de esta línea están en <a href="https://www.tranviascoruna.com" target="_blank" rel="noopener">tranviascoruna.com</a>.</p>${I.tarifas}` }, 200, TTL.day);
    if (p.length === 3 && p[2] === "trayectos") return json(rutas.map(({ id, nombre, sentido }) => ({ id, nombre, sentido })), 200, TTL.day);
    if (p.length === 4 && p[2] === "parada" && ID.test(p[3])) {
      const s = await liveStop(env, ctx, p[3]);
      return s ? json({ ...s, lineas: s.lineas.filter(x => x.id === l.id) }, 200, TTL.live) : json({ error: "No existe" }, 404);
    }
  }
  if (p[0] === "trayectos" && p.length === 3 && ID.test(p[1]) && p[2] === "paradas") {
    let r = null; for (const l of I.lineas) { r = l.rutas.find(x => String(x.id) === p[1]); if (r) break; }
    if (!r) return json({ error: "No existe" }, 404);
    const m = {}; for (const s of I.paradas) m[s.id] = s;
    return json(r.paradas.map(id => m[id]).filter(Boolean), 200, TTL.day);
  }
  if (p[0] === "incidencias" && p.length === 1) return json([], 200, TTL.short);   // iTranvías no publica avisos
  if (p[0] === "lugares-interes") return json([], 200, TTL.day);
  return null;
}
