/**
 * Santiago (STELA · A/BUS, desde el 15/12/2026) — datos públicos de la web oficial bus.stela.gal,
 * devueltos en la misma forma que la antigua API de TUSSA (así la web y la app no cambian).
 *
 *   Red (líneas, trayectos en orden con su minuto y trazado, paradas): /wp-content/uploads/timebus-web/red/red.json
 *   Tiempo real por parada:  POST /wp-json/timebus/v1/proxy/buskbus/TiempoRealParadas  {codigoEmpresa, codigoParada}
 *   Posición de los buses:    GET  /wp-json/timebus/v1/proxy/buskbus/TiempoRealVehiculosLineas
 *   Incidencias:              GET  /wp-json/timebus/v1/incidencias?lang=es|gl|en
 *   Buscador de sitios:      GET  /wp-json/timebus/v1/direcciones?texto=…
 *   Token del proxy público:  GET  /wp-json/timebus/v1/token  (lo genera la propia web para cualquier visitante)
 *
 * Los números de parada son los mismos que tenía TUSSA ("000661" = parada 661), así que las favoritas siguen valiendo.
 */
import { PARADAS_CORREGIDAS } from "./paradas-corregidas.js";
import { registrar as registrarPuntualidad, api as puntualidadApi } from "./puntualidad.js";
import { UA, TTL, json, localTime, cached, commonStopRoutes, store, doFetch, haversine } from "./common.js";

const WEB = "https://bus.stela.gal";
const RED_URL = WEB + "/wp-content/uploads/timebus-web/red/red.json";
const API = WEB + "/wp-json/timebus/v1";
// Desde el 16/12/2026 la web usa este puente sin token (el endpoint /token ya da 404)
const RT = WEB + "/wp-content/plugins/abus-santiago-plugin/tiempo-real.php?ruta=";
const EMPRESA = "0001";
const ID = /^\d{1,6}$/;
const LANGS = new Set(["es", "gl", "en"]);
export const inSantiago = (lat, lon) => lat > 42.7 && lat < 43.05 && lon > -8.75 && lon < -8.35;

const pad = id => String(id).replace(/\D/g, "").padStart(6, "0");      // 661 → "000661"
const short = code => String(Number(code)).padStart(3, "0");           // "000661" → "661", "000001" → "001" (como TUSSA)
const hex = c => /^#[0-9a-f]{6}$/i.test(c || "") ? c.toLowerCase() : "#607d8b";
// orden de las líneas: urbanas (L1…L12), circulares (C1…C6) y luego las demás (1A, 5A, 8A)
const rank = s => /^L\d/i.test(s) ? 0 : /^C\d/i.test(s) ? 1 : 2;
const byLine = (a, b) => rank(a.sinoptico) - rank(b.sinoptico) || (parseInt(a.sinoptico.replace(/^\D+/, ""), 10) || 0) - (parseInt(b.sinoptico.replace(/^\D+/, ""), 10) || 0) || a.sinoptico.localeCompare(b.sinoptico);

async function getJson(url, opt = {}, timeout = 20000) {
  const r = await doFetch(url, { ...opt, headers: { "User-Agent": UA, Accept: "application/json", ...(opt.headers || {}) }, signal: AbortSignal.timeout(timeout) });
  if (!r.ok) throw new Error("STELA respondió " + r.status);
  return r.json();
}

/* ---------- token del proxy público (se reutiliza mientras no caduque, también entre instancias) ---------- */
let TOKEN = null, TOKEN_EXP = 0;
const TOKEN_KEY = new Request("https://cache.bus-galicia/stela-token");
async function token(force) {
  if (!force && TOKEN && Date.now() < TOKEN_EXP) return TOKEN;
  if (!force) {
    const hit = await store().match(TOKEN_KEY);
    if (hit) { const c = await hit.json(); if (c.exp > Date.now()) { TOKEN = c.token; TOKEN_EXP = c.exp; return TOKEN; } }
  }
  const j = await getJson(API + "/token", {}, 20000);
  TOKEN = j.token;
  let exp = Date.now() + 4 * 60e3;
  try {
    let s = TOKEN.split(".")[1].replace(/-/g, "+").replace(/_/g, "/");
    s += "===".slice((s.length + 3) % 4);
    const p = JSON.parse(atob(s));
    if (p.exp) exp = Math.min(p.exp * 1000 - 30e3, Date.now() + 30 * 60e3);
  } catch {}
  TOKEN_EXP = exp;
  await store().put(TOKEN_KEY, new Response(JSON.stringify({ token: TOKEN, exp }), { headers: { "Cache-Control": `s-maxage=${Math.max(30, Math.floor((exp - Date.now()) / 1000))}` } }));
  return TOKEN;
}
async function authed(url, opt = {}, timeout = 20000) {
  for (let i = 0; i < 2; i++) {
    const t = await token(i > 0);
    const r = await doFetch(url, { ...opt, headers: { "User-Agent": UA, Accept: "application/json", Authorization: "Bearer " + t, ...(opt.headers || {}) }, signal: AbortSignal.timeout(timeout) });
    if (r.status === 401 && i === 0) continue;   // token caducado: pedir otro y repetir una vez
    if (!r.ok) throw new Error("STELA respondió " + r.status);
    return r.json();
  }
  throw new Error("STELA no acepta el token");
}

/* ---------- red: líneas, trayectos y paradas (se recarga cada 6 h) ---------- */
let RED = null, RED_T = 0;
function build(raw) {
  const lineas = (raw.lineas || []).map(l => ({
    id: Number(l.codigo), codigo: l.codigo, sinoptico: String(l.codigoPublico || l.codigo).trim(), nombre: l.nombre || "",
    estilo: hex(l.colorFondo), texto: hex(l.colorTexto), tipo: l.tipo,
    trayectos: (l.trayectos || []).map(t => ({ id: t.id, nombre: t.nombre || "", paradas: t.paradas || [], recorrido: t.recorrido || [] })),
  })).sort(byLine);
  const byCode = {}, byId = {};
  for (const l of lineas) { byCode[l.codigo] = l; byId[l.id] = l; }
  const ref = l => ({ sinoptico: l.sinoptico, estilo: l.estilo });
  const stops = Object.entries(raw.paradas || {}).filter(([, p]) => Array.isArray(p.posicion)).map(([code, p]) => ({
    id: Number(code), codigo: short(code), nombre: String(p.nombre || "").replace(/\s{2,}/g, " ").trim(), zona: "",
    // algunas paradas STELA las pone lejos de su marquesina: posición corregida con OpenStreetMap (ver paradas-corregidas.js)
    coordenadas: PARADAS_CORREGIDAS[Number(code)] ? { latitud: PARADAS_CORREGIDAS[Number(code)][0], longitud: PARADAS_CORREGIDAS[Number(code)][1] }
      : { latitud: p.posicion[1], longitud: p.posicion[0] },
    lineas: (p.lineas || []).map(c => byCode[c]).filter(Boolean).sort(byLine).map(ref),
  }));
  const stopById = {};
  for (const s of stops) stopById[s.id] = s;
  const trayById = {};
  for (const l of lineas) for (const t of l.trayectos) trayById[t.id] = { ...t, linea: l };
  return { lineas, byCode, byId, stops, stopById, trayById, fecha: raw.fecha };
}
async function red(ctx) {
  if (RED && Date.now() - RED_T < 6 * 3600e3) return RED;
  try {
    const raw = await cached("stela-red-v1", 6 * 3600, ctx, () => getJson(RED_URL));
    RED = build(raw); RED_T = Date.now();
  } catch (e) { if (!RED) throw e; }   // si falla, seguir con la que había
  return RED;
}

/* ---------- tiempo real ----------
   STELA puede tardar más de 10 s en contestar. Para no hacer esperar:
   - tiempos de hace menos de 15 s: se devuelven tal cual;
   - de hace menos de 1 min: se devuelven al momento y se piden los nuevos por detrás (alguien está mirando esa parada);
   - de hace menos de 10 min: se intenta STELA unos segundos; si no contesta, los guardados (descontando los minutos)
     con el aviso de que STELA no responde, y se siguen pidiendo por detrás;
   - sin nada guardado (primera vez que alguien abre esa parada): se espera a STELA. */
const FRESH_MS = 15e3, WARM_MS = 60e3, STALE_MS = 10 * 60e3, TRY_MS = 5000;
const LAST = new Map(), INFLIGHT = new Map();
const lastKey = id => new Request("https://cache.bus-galicia/stela-tr-last-" + id);
async function readLast(id) {
  let rec = LAST.get(id);
  if (!rec) { const hit = await store().match(lastKey(id)); if (hit) { rec = await hit.json(); LAST.set(id, rec); } }
  return rec;
}
function fetchLive(id) {
  if (INFLIGHT.has(id)) return INFLIGHT.get(id);   // una sola petición a STELA por parada a la vez
  const p = (async () => {
    const j = await getJson(RT + "paradas", {
      method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json" },
      body: JSON.stringify({ codigosParada: [pad(id)], tipoLinea: "U" }),
    });
    const list = (j && j.data && (Array.isArray(j.data) ? j.data : j.data.tiempos)) || [];
    const rec = { t: Date.now(), data: list.filter(x => x.esEmpresaPropia !== false && (!x.codigoParada || x.codigoParada === pad(id))) };
    LAST.set(id, rec);
    await store().put(lastKey(id), new Response(JSON.stringify(rec), { headers: { "Cache-Control": "s-maxage=600" } }));
    return rec;
  })().finally(() => INFLIGHT.delete(id));
  INFLIGHT.set(id, p);
  return p;
}
/* Cuándo llega un bus, en milisegundos. STELA da los minutos contados desde SU hora de cálculo (fechaTiempos), que puede
   ser de hace un rato, y a veces en negativo cuando el bus ya pasó (-2 = pasó hace 2 min). Antes se redondeaban a 0 y
   salía "Ya" en paradas por las que el bus ya había pasado (el L6 en tres paradas seguidas del Restollal). */
const llegadaMs = (e, fetchT) => (madridMs(e.fechaTiempos) || fetchT) + (Number(e.minutos) || 0) * 60000;
const PASADO_MS = 45e3;   // más de 45 s después de su hora: ya pasó, no se enseña
// Al acabar el servicio STELA da a cada línea unas 23 h de espera (el mismo bus "mañana por la noche", no el primero de
// la mañana: el L5 de Praza de Galicia a las 00:20 salía a las 22:33). Más de 3 h no es tiempo real: no se enseña.
const FUTURO_MS = 3 * 3600e3;
const minutoRedondo = ms => Math.round(ms / 60000) * 60000;
async function arrivals(ctx, id) {
  const last = await readLast(id);
  const age = last ? Date.now() - last.t : Infinity;
  if (age < FRESH_MS) return { t: last.t, data: last.data, stale: false };
  const live = fetchLive(id);
  ctx.waitUntil(live.catch(() => {}));   // que termine aunque ya se haya contestado
  // los guardados van tal cual: los minutos se recalculan desde la hora de cada estimación (llegadaMs)
  if (age < WARM_MS) return { t: last.t, data: last.data, stale: false };
  if (age < STALE_MS) {
    const rec = await Promise.race([live.catch(() => null), new Promise(r => setTimeout(() => r(null), TRY_MS))]);
    if (rec) return { t: rec.t, data: rec.data, stale: false };
    // STELA no ha contestado a tiempo: los guardados, avisando solo si ya tienen más de 3 min
    return { t: last.t, data: last.data, stale: age > 3 * 60e3 };
  }
  const rec = await live;
  return { t: rec.t, data: rec.data, stale: false };
}
async function liveStop(ctx, id) {
  const R = await red(ctx);
  const s = R.stopById[Number(id)];
  if (!s) return null;
  const { data: raw, stale, t } = await arrivals(ctx, Number(id));
  // la hora de paso sale de la estimación de STELA (igual en todas las pantallas) y los minutos, de esa hora menos ahora
  const now = Date.now(), groups = new Map();
  for (const e of raw) {
    const ll = llegadaMs(e, t);
    if (ll < now - PASADO_MS || ll > now + FUTURO_MS) continue;   // ya pasó, o es la estimación absurda de la noche
    const m = Math.max(0, Math.round((ll - now) / 60000)), g = groups.get(e.codigoLinea);
    if (!g) groups.set(e.codigoLinea, { e, m, ll, more: [] });
    else if (m < g.m) { g.more.push(g.m); g.e = e; g.m = m; g.ll = ll; } else g.more.push(m);
  }
  const lineas = [...groups.values()].map(({ e, m, ll, more }) => {
    const l = R.byCode[e.codigoLinea];
    return {
      id: l ? l.id : Number(e.codigoLinea) || 0, sinoptico: l ? l.sinoptico : String(e.codigoLineaPanel || "").trim(),
      nombre: l ? l.nombre : e.descripcionLinea || "", estilo: l ? l.estilo : "#607d8b",
      proximoPaso: localTime(Math.max(minutoRedondo(now), minutoRedondo(ll))), minutosProximoPaso: m, siguientes: more.sort((a, b) => a - b),
    };
  });
  // a veces STELA da la vuelta siguiente (23 min) a un bus que está llegando: se corrige con su GPS
  const vs = await vehicles(ctx).catch(() => []);
  for (const x of lineas) {
    const mBus = minutosPorGPS(R, s, x.id, vs, now);
    if (mBus != null && x.minutosProximoPaso >= mBus + 5) {
      x.siguientes = [x.minutosProximoPaso, ...x.siguientes].sort((a, b) => a - b);
      x.minutosProximoPaso = mBus; x.proximoPaso = localTime(minutoRedondo(now + mBus * 60000)); x.porGPS = true;
    }
  }
  lineas.sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso);
  return { ...s, lineas, actualizado: localTime(t), ...(stale ? { desfasado: true } : {}) };
}
/* Minutos que le faltan a un bus de la línea que viene hacia la parada (a menos de 250 m, en marcha y con el morro
   apuntando a la parada), o null si no hay ninguno así. Sirve para corregir a STELA cuando, con el bus casi en la
   parada, da la hora de la vuelta siguiente (pasó en la rotonda de rúa Canfranc: 23 min y el bus llegó en 1). */
/* Solo cuenta un bus que va POR UN RECORRIDO de esa línea que pasa por esta parada, en el sentido del recorrido
   y a menos de 400 m antes de ella: así no se confunde con la parada gemela de la otra acera ni con otra variante. */
const M_LAT = 111320, M_LON = 111320 * Math.cos(42.88 * Math.PI / 180), FORMAS = new Map();
function forma(t) {
  let f = FORMAS.get(t.id);
  if (!f) {
    const xy = (t.recorrido || []).map(([lon, lat]) => [lon * M_LON, lat * M_LAT]), cum = [0];
    for (let i = 1; i < xy.length; i++) cum.push(cum[i - 1] + Math.hypot(xy[i][0] - xy[i - 1][0], xy[i][1] - xy[i - 1][1]));
    FORMAS.set(t.id, f = { xy, cum });
  }
  return f;
}
// mejores encajes de un punto en el trazado: [{s, d, rumboTramo}] de los tramos a menos de maxD
function encajes(f, lat, lon, maxD) {
  const px = lon * M_LON, py = lat * M_LAT, out = [];
  for (let i = 1; i < f.xy.length; i++) {
    const [ax, ay] = f.xy[i - 1], [bx, by] = f.xy[i], dx = bx - ax, dy = by - ay, l2 = dx * dx + dy * dy;
    const k = l2 ? Math.max(0, Math.min(1, ((px - ax) * dx + (py - ay) * dy) / l2)) : 0;
    const d = Math.hypot(px - ax - k * dx, py - ay - k * dy);
    if (d <= maxD) out.push({ s: f.cum[i - 1] + k * (f.cum[i] - f.cum[i - 1]), d, rumbo: (Math.atan2(dx, dy) * 180 / Math.PI + 360) % 360 });
  }
  return out;
}
const difAng = (a, b) => Math.abs(((a - b) % 360 + 540) % 360 - 180);
function minutosPorGPS(R, s, lineaId, vs, now) {
  const l = R.byId[lineaId], c = s && s.coordenadas;
  if (!l || !c) return null;
  const buses = vs.filter(v => v.lineaId === lineaId && (v.velocidad || 0) >= 5 && !(v.t && now - v.t > 90e3));
  if (!buses.length) return null;
  let mejor = null;
  for (const t of l.trayectos) {
    if (!t.paradas.some(x => Number(x.codigo) === s.id) || (t.recorrido || []).length < 2) continue;
    const f = forma(t), en = encajes(f, c.latitud, c.longitud, 60);
    if (!en.length) continue;
    for (const v of buses) {
      for (const b of encajes(f, v.lat, v.lon, 35)) {
        if (difAng(b.rumbo, v.rumbo || 0) > 60) continue;           // va en el otro sentido
        for (const p of en) {
          const falta = p.s - b.s;
          if (falta <= 0 || falta > 400) continue;                  // ya la pasó, o aún está lejos
          const m = Math.max(0, Math.round(falta / Math.max(2, v.velocidad / 3.6 * 0.6) / 60));
          if (mejor == null || m < mejor) mejor = m;
        }
      }
    }
  }
  return mejor;
}
/* STELA da las horas en hora de España y sin zona ("2026-12-15T19:45:17"): se pasan a milisegundos exactos */
const MAD = new Intl.DateTimeFormat("en-GB", { timeZone: "Europe/Madrid", hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit" });
function madridMs(s) {
  const asUtc = Date.parse(String(s || "") + "Z");
  if (!asUtc) return null;
  const p = Object.fromEntries(MAD.formatToParts(asUtc).map(x => [x.type, x.value]));
  const shown = Date.UTC(+p.year, +p.month - 1, +p.day, +p.hour, +p.minute, +p.second);
  return asUtc - (shown - asUtc);   // quitar el desfase de Madrid en ese momento (1 h en invierno, 2 en verano)
}
async function vehicles(ctx) {
  const R = await red(ctx);
  const raw = await cached("stela-veh", 4, ctx, async () => {
    const j = await getJson(RT + "vehiculos");
    return (j && j.data && j.data.vehiculos) || [];
  });
  return raw.filter(v => v.latitud && v.longitud).map(v => {
    const l = R.byCode[v.codigoLinea];
    return { lineaId: l ? l.id : Number(v.codigoLinea) || 0, sinoptico: l ? l.sinoptico : String(v.codigoLineaPanel || "").trim(),
      estilo: l ? l.estilo : hex(v.colorFondo), lat: v.latitud, lon: v.longitud, rumbo: v.rumbo, velocidad: v.velocidad, fecha: v.fechaPosicion,
      t: madridMs(v.fechaPosicion) };
  });
}

/* ---------- incidencias (se aceptan varios nombres de campo: la web aún no ha publicado ninguna) ---------- */
async function incidents(ctx, lang) {
  const R = await red(ctx);
  const j = await cached("stela-inc-" + lang, TTL.short, ctx, () => getJson(API + "/incidencias?lang=" + lang));
  const list = Array.isArray(j) ? j : (j && (j.incidencias || j.data)) || [];
  return list.map((a, i) => {
    const pick = (...k) => { for (const x of k) if (a[x] != null && a[x] !== "") return a[x]; return ""; };
    const ini = pick("fechaInicio", "inicio", "desde", "fecha", "fechaPublicacion");
    const lin = [].concat(pick("lineas", "codigosLinea", "lineasAfectadas") || []);
    const lineas = lin.map(x => {
      const c = typeof x === "object" && x ? (x.codigo || x.codigoLinea || x.codigoPublico) : x;
      return R.byCode[pad(c)] || R.lineas.find(l => l.sinoptico === String(c).trim());
    }).filter(Boolean).map(l => ({ sinoptico: l.sinoptico, estilo: l.estilo }));
    return {
      id: pick("id", "codigo") || i, stamp: Date.parse(ini) || null,
      titulo: String(pick("titulo", "asunto", "nombre", "resumen") || "Aviso del servicio"),
      descripcion: String(pick("descripcion", "texto", "contenido", "detalle", "resumen") || ""),
      inicio: ini, fin: pick("fechaFin", "fin", "hasta"), lineas, paradas: [],
    };
  }).sort((a, b) => (b.stamp || 0) - (a.stamp || 0));
}

/* ---------- horario programado ----------
   /horarios da las salidas del día de cada trayecto (hora de cabecera, en minutos desde las 00:00) y la red trae los
   minutos de cada parada desde la salida: la hora de paso es la suma (comprobado con /horas-paso: coinciden). Algunas
   variantes (el L1 por Sionlla los laborables) no vienen en la red: para esas se piden las horas de paso de un viaje. */
const HOR = new Map();
async function memo(key, ttlMs, ctx, fn) {
  const h = HOR.get(key);
  if (h && Date.now() - h.t < ttlMs) return h.v;
  const v = await cached(key, ttlMs / 1000, ctx, fn);
  HOR.set(key, { t: Date.now(), v });
  if (HOR.size > 400) HOR.delete(HOR.keys().next().value);
  return v;
}
const madridFecha = ms => { const p = Object.fromEntries(MAD.formatToParts(ms).map(x => [x.type, x.value])); return `${p.year}-${p.month}-${p.day}`; };
async function offsetsTrayecto(ctx, R, l, tr, fecha) {
  const t = R.trayById[tr.idTrayecto];
  if (t && t.linea.codigo === l.codigo && t.paradas.length) return t.paradas.map(p => [Number(p.codigo), Number(p.minuto) || 0]);
  const s = (tr.servicios || [])[0];
  if (!s) return [];
  const j = await memo(`stela-hp-${l.codigo}-${tr.idTrayecto}`, 24 * 3600e3, ctx,
    () => getJson(`${API}/horas-paso?linea=${l.codigo}&fecha=${fecha}&servicio=${s.id}`));
  return ((j && j.paradas) || []).map(p => {
    const [h, mi] = String(p.hora).split(":").map(Number);
    let m = h * 60 + mi - (Number(s.minutos) || 0);
    if (m < -720) m += 1440;   // viaje que cruza la medianoche
    return [Number(p.codigo), m];
  });
}
async function pasosDelDia(ctx, R, l, id, fecha) {
  const j = await memo(`stela-hor-${l.codigo}-${fecha}`, 6 * 3600e3, ctx, () => getJson(`${API}/horarios?linea=${l.codigo}&fecha=${fecha}`));
  const base = madridMs(fecha + "T00:00:00"), out = [];
  for (const tr of (j && j.trayectos) || []) {
    const offs = (await offsetsTrayecto(ctx, R, l, tr, fecha).catch(() => [])).filter(([c]) => c === id);
    if (!offs.length) continue;
    const destino = String(tr.nombre || "").split(" - ").pop().trim();
    for (const s of tr.servicios || []) for (const [, off] of offs) out.push({ ms: base + ((Number(s.minutos) || 0) + off) * 60000, destino });
  }
  return out;
}
async function horarioParada(ctx, id) {
  const R = await red(ctx);
  const s = R.stopById[Number(id)];
  if (!s) return null;
  const now = Date.now(), hoy = madridFecha(now), manana = madridFecha(now + 86400e3);
  const lineas = R.lineas.filter(l => s.lineas.some(x => x.sinoptico === l.sinoptico));
  const res = await Promise.all(lineas.map(async l => {
    let ps = [];
    for (const f of [hoy, manana]) {
      ps = ps.concat((await pasosDelDia(ctx, R, l, s.id, f).catch(() => [])).filter(p => p.ms >= now - 60e3));
      if (ps.length >= 3) break;
    }
    ps.sort((a, b) => a.ms - b.ms);
    const prox = ps.filter(p => p.ms <= now + 20 * 3600e3).slice(0, 3);
    return prox.length ? { id: l.id, sinoptico: l.sinoptico, estilo: l.estilo, destino: prox[0].destino,
      pasos: prox.map(p => ({ hora: localTime(p.ms), min: Math.max(0, Math.round((p.ms - now) / 60000)) })) } : null;
  }));
  return { parada: s.id, lineas: res.filter(Boolean).sort((a, b) => a.pasos[0].min - b.pasos[0].min) };
}

/* ---------- ficha de línea ---------- */
function lineInfo(l) {
  const ts = l.trayectos.filter(t => t.paradas.length);
  const parts = ts.map(t => {
    const mins = Math.max(0, ...t.paradas.map(p => Number(p.minuto) || 0));
    return `<p><b>${esc(t.nombre)}</b><br>${t.paradas.length} paradas${mins ? ` · unos ${mins} min de punta a punta` : ""}</p>`;
  });
  return parts.join("") + `<p>Los horarios completos están en la web oficial de STELA (bus.stela.gal), en la página de la línea ${esc(l.sinoptico)}.</p>`;
}
/* ---------- cómo ir de A a B (lo mismo que «Cómo ir» de la app de iPhone, para el widget de Casa y Trabajo) ----------
   Directas o con un transbordo (en la misma parada o a menos de 150 m), andando a 75 m/min en línea recta × 1,3,
   y con el tiempo real de STELA: en cada parada, el primer bus al que te da tiempo a llegar. */
const andarMin = m => Math.max(1, Math.ceil(m * 1.3 / 75));
async function planIr(ctx, o, d) {
  const R = await red(ctx);
  const dist = (a, b) => haversine(a[0], a[1], b[0], b[1]);
  const pos = s => [s.coordenadas.latitud, s.coordenadas.longitud];
  const total = dist(o, d);
  const andando = { total: andarMin(total), salirEn: 0, conTiempoReal: false, tramos: [{ tipo: "pie", min: andarMin(total), metros: Math.round(total) }] };
  if (total < 350) return [andando];
  const cerca = c => new Map(R.stops.map(s => [s.id, dist(c, pos(s))]).filter(([, m]) => m < 800).sort((a, b) => a[1] - b[1]).slice(0, 14));
  const O = cerca(o), D = cerca(d);
  if (!O.size || !D.size) return [];
  const trs = [];
  for (const l of R.lineas) for (const t of l.trayectos) {
    const ps = t.paradas.map(x => [Number(x.codigo), Number(x.minuto) || 0]).filter(([id]) => R.stopById[id]);
    if (ps.length > 1) trs.push({ l, t, ps, ids: ps.map(x => x[0]) });
  }
  const viaje = (tr, i, j) => Math.max(j - i, tr.ps[j][1] - tr.ps[i][1]);
  const bus = (tr, i, j) => ({ tipo: "bus", linea: tr.l.id, sinoptico: tr.l.sinoptico, estilo: tr.l.estilo, trayecto: tr.t.id,
    sube: { id: tr.ids[i], nombre: R.stopById[tr.ids[i]].nombre }, baja: { id: tr.ids[j], nombre: R.stopById[tr.ids[j]].nombre }, paradas: j - i, viaje: viaje(tr, i, j) });
  const cands = [];
  // 1) directas
  for (const tr of trs) tr.ids.forEach((so, i) => {
    if (!O.has(so)) return;
    for (let j = i + 1; j < tr.ids.length; j++) {
      if (!D.has(tr.ids[j])) continue;
      const a1 = andarMin(O.get(so)), a2 = andarMin(D.get(tr.ids[j])), v = viaje(tr, i, j);
      cands.push({ coste: a1 + v + a2 + 5, clave: String(tr.l.id), tramos: [{ tipo: "pie", min: a1, metros: Math.round(O.get(so)) }, bus(tr, i, j), { tipo: "pie", min: a2, metros: Math.round(D.get(tr.ids[j])) }] });
    }
  });
  // 2) con un transbordo
  const llegan = new Map();   // parada → [trayecto, índice] que desde ella llegan al destino
  for (const tr of trs) {
    let ultima = -1; tr.ids.forEach((id, k) => { if (D.has(id)) ultima = k; });
    for (let k = 0; k < ultima; k++) { if (!llegan.has(tr.ids[k])) llegan.set(tr.ids[k], []); llegan.get(tr.ids[k]).push([tr, k]); }
  }
  const vecinos = new Map();
  const cercanas = id => {
    if (vecinos.has(id)) return vecinos.get(id);
    const p = R.stopById[id]; const v = [id, ...R.stops.filter(s => s.id !== id && dist(pos(s), pos(p)) < 150).map(s => s.id)];
    vecinos.set(id, v); return v;
  };
  for (const t1 of trs) t1.ids.forEach((so, i) => {
    if (!O.has(so)) return;
    for (let x = i + 1; x < t1.ids.length; x++) {
      const px = t1.ids[x];
      for (const y of cercanas(px)) for (const [t2, k] of llegan.get(y) || []) {
        if (t2.l.id === t1.l.id) continue;
        let j = -1; for (let z = t2.ids.length - 1; z > k; z--) if (D.has(t2.ids[z])) { j = z; break; }
        if (j < 0) continue;
        const a1 = andarMin(O.get(so)), a2 = andarMin(D.get(t2.ids[j])), v1 = viaje(t1, i, x), v2 = viaje(t2, k, j);
        const mm = y === px ? 0 : dist(pos(R.stopById[px]), pos(R.stopById[y])), mt = y === px ? 0 : andarMin(mm);
        const tramos = [{ tipo: "pie", min: a1, metros: Math.round(O.get(so)) }, bus(t1, i, x)];
        if (mt) tramos.push({ tipo: "pie", min: mt, metros: Math.round(mm) });
        tramos.push(bus(t2, k, j), { tipo: "pie", min: a2, metros: Math.round(D.get(t2.ids[j])) });
        cands.push({ coste: a1 + v1 + mt + v2 + a2 + 12, clave: t1.l.id + "-" + t2.l.id, tramos });
      }
    }
  });
  // la mejor de cada combinación de líneas
  const mejor = new Map();
  for (const c of cands) if (!mejor.has(c.clave) || mejor.get(c.clave).coste > c.coste) mejor.set(c.clave, c);
  let elegidas = [...mejor.values()].sort((a, b) => a.coste - b.coste);
  if (elegidas.length) { const b = elegidas[0].coste; elegidas = elegidas.filter(c => c.coste <= b * 1.8 + 10); }
  // 3) tiempo real: el primer bus al que te da tiempo a llegar andando
  const out = await Promise.all(elegidas.slice(0, 8).map(async c => {
    let t = 0, real = true, primera = null;
    const tramos = [];
    for (const tr of c.tramos) {
      if (tr.tipo === "pie") { t += tr.min; tramos.push(tr); continue; }
      let pasa = null;
      try {
        const st = await liveStop(ctx, tr.sube.id);
        const ln = st && st.lineas.find(x => x.id === tr.linea);
        if (ln) pasa = [ln.minutosProximoPaso, ...(ln.siguientes || [])].sort((a, b) => a - b).find(m => m >= t) ?? null;
      } catch {}
      if (pasa == null) {
        // sin tiempo real (de noche, o líneas que STELA no da): el horario oficial de esa parada
        real = false;
        try {
          const h = await horarioParada(ctx, tr.sube.id);
          const ln = h && h.lineas.find(x => x.id === tr.linea);
          if (ln) pasa = ln.pasos.map(x => x.min).find(m => m >= t) ?? null;
        } catch {}
        if (pasa == null || pasa > t + 120) return null;   // ya no pasa ninguno: esta opción no vale
      }
      const espera = Math.max(0, pasa - t);
      if (primera == null) primera = espera;
      t += espera + tr.viaje;
      tramos.push({ ...tr, espera, pasaEn: pasa });
    }
    return { total: t, salirEn: primera ?? 0, conTiempoReal: real, tramos };
  })).then(xs => xs.filter(Boolean));
  const nb = o => o.tramos.filter(x => x.tipo === "bus").length;
  out.sort((a, b) => a.total - b.total || nb(a) - nb(b) || b.conTiempoReal - a.conTiempoReal);
  // fuera las que no aportan nada: otra llega igual o antes con menos buses (p. ej. "L1" y "L1 + L5" a la misma hora)
  const utiles = [];
  for (const op of out) if (!utiles.some(u => u.total <= op.total && nb(u) < nb(op))) utiles.push(op);
  out.length = 0; out.push(...utiles);
  if (total < 1500) out.push(andando);
  return out.slice(0, 4);
}

/* ---------- sitios: el buscador de direcciones de bus.stela.gal ([{nombre, detalle, posicion: [lon, lat]}]) ---------- */
async function lugares(ctx, texto) {
  const key = texto.toLowerCase().normalize("NFD").replace(/[\u0300-\u036f]/g, "");
  return cached("stela-lugares-" + key, TTL.day, ctx, async () => {
    const raw = await getJson(`${API}/direcciones?texto=${encodeURIComponent(texto)}`, {}, 10000);
    const out = [], vistos = new Set();
    for (const r of Array.isArray(raw) ? raw : []) {
      const [lon, lat] = (r && r.posicion) || [];
      if (!Number.isFinite(lat) || !Number.isFinite(lon) || !inSantiago(lat, lon)) continue;
      // los cruces vienen como "Rúa A;Rúa B 1"
      const nombre = String(r.nombre || "").split(";").map(x => x.trim()).filter(Boolean).join(" / ");
      const detalle = String(r.detalle || "").replace(/,?\s*Santiago de Compostela$/i, "").trim();
      const k = (nombre + "|" + detalle).toLowerCase();
      // el mismo sitio repetido (p. ej. "Praza de Galicia" y "Plaza de Galicia", a 25 m)
      if (!nombre || vistos.has(k) || out.some(o => haversine(o.lat, o.lon, lat, lon) < 40)) continue;
      vistos.add(k);
      out.push({ nombre, detalle, lat: Number(lat.toFixed(5)), lon: Number(lon.toFixed(5)) });
    }
    return out.slice(0, 8);
  });
}

const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const lineOut = l => ({ id: l.id, sinoptico: l.sinoptico, nombre: l.nombre, estilo: l.estilo, empresa: "STELA · Monbus" });

/** Devuelve la respuesta para /api/<p…> (Santiago), o null si la ruta no existe. */
export async function stelaApi(p, q, env, ctx) {
  const R = await red(ctx);
  const lang = LANGS.has(q.get("lang")) ? q.get("lang") : "es";
  const common = await commonStopRoutes(p, q, async () => R.stops, inSantiago);
  if (common) return common;

  if (p[0] === "paradas" && p.length === 2 && ID.test(p[1])) {
    const s = await liveStop(ctx, p[1]);
    return s ? json(s, 200, TTL.live) : json({ error: "No existe" }, 404);
  }
  // horario programado de la parada: los 3 próximos pasos de cada línea (de hoy o, si ya no quedan, de mañana)
  if (p[0] === "horarios" && p.length === 2 && ID.test(p[1])) {
    const h = await horarioParada(ctx, p[1]);
    return h ? json(h, 200, 60) : json({ error: "No existe" }, 404);
  }
  if (p[0] === "lineas") {
    if (p.length === 1) {
      let inc = [];
      try { inc = await incidents(ctx, lang); } catch {}
      return json(R.lineas.map(l => ({ ...lineOut(l), incidencias: inc.filter(i => i.lineas.some(x => x.sinoptico === l.sinoptico)).length })), 200, TTL.hour);
    }
    const l = ID.test(p[1] || "") ? R.byId[Number(p[1])] : null;
    if (!l) return json({ error: "No existe" }, 404);
    if (p.length === 2) return json({ ...lineOut(l), informacion: lineInfo(l), web: `${WEB}/${lang === "gl" ? "" : lang + "/"}lineas/${l.codigo}/`,
      trayectos: l.trayectos.map(({ id, nombre }) => ({ id, nombre, sentido: "" })), incidencias: [] }, 200, TTL.hour);
    if (p.length === 3 && p[2] === "trayectos") return json(l.trayectos.filter(t => t.paradas.length).map(({ id, nombre }) => ({ id, nombre, sentido: "" })), 200, TTL.day);
    if (p.length === 4 && p[2] === "parada" && ID.test(p[3])) {
      const s = await liveStop(ctx, p[3]);
      return s ? json({ ...s, lineas: s.lineas.filter(x => x.id === l.id) }, 200, TTL.live) : json({ error: "No existe" }, 404);
    }
    return null;
  }
  // red compacta para planificar rutas en el móvil: cada trayecto con sus paradas en orden y el minuto de paso
  if (p[0] === "red" && p.length === 1) {
    const out = [];
    for (const l of R.lineas) for (const t of l.trayectos) {
      const ps = t.paradas.map(x => [Number(x.codigo), Number(x.minuto) || 0]).filter(([id]) => R.stopById[id]);
      if (ps.length > 1) out.push({ id: t.id, linea: l.id, sinoptico: l.sinoptico, estilo: l.estilo, nombre: t.nombre, paradas: ps });
    }
    return json(out, 200, TTL.day);
  }
  if (p[0] === "trayectos" && p.length === 3 && ID.test(p[1])) {
    const t = R.trayById[Number(p[1])];
    if (!t) return json({ error: "No existe" }, 404);
    // paradas en el orden del recorrido, con el minuto de paso desde la salida
    if (p[2] === "paradas") return json(t.paradas.map(x => R.stopById[Number(x.codigo)] && { ...R.stopById[Number(x.codigo)], minuto: Number(x.minuto) || 0 }).filter(Boolean), 200, TTL.day);
    // trazado del recorrido por las calles ([lat, lon])
    if (p[2] === "recorrido") return json({ linea: t.linea.sinoptico, estilo: t.linea.estilo, coordinates: t.recorrido.map(([lon, lat]) => [lat, lon]) }, 200, TTL.day);
    return null;
  }
  // cómo ir de A a B ahora mismo: /api/ir?desde=lat,lon&hasta=lat,lon (el widget de Casa y Trabajo)
  if (p[0] === "ir" && p.length === 1) {
    const pt = v => { const m = /^(-?\d{1,3}\.\d+),(-?\d{1,3}\.\d+)$/.exec(v || ""); return m && inSantiago(+m[1], +m[2]) ? [+m[1], +m[2]] : null; };
    const o = pt(q.get("desde")), d = pt(q.get("hasta"));
    if (!o || !d) return json({ error: "desde/hasta deben ser lat,lon dentro de Santiago" }, 400);
    return json(await planIr(ctx, o, d), 200, 30);
  }
  // buscar sitios (calles, plazas, hospitales…) con el buscador de direcciones de la web de STELA
  if (p[0] === "lugares" && p.length === 1) {
    const t = String(q.get("q") || "").replace(/\s+/g, " ").trim();
    if (t.length < 2 || t.length > 60) return json({ error: "q no válido" }, 400);
    return json(await lugares(ctx, t), 200, TTL.day);
  }
  if (p[0] === "vehiculos" && p.length === 1) return json(await vehicles(ctx), 200, 4);
  // tiempos de muchas paradas a la vez (la web de STELA acepta hasta 50 por petición): {parada: [{lineaId, min}]}
  if (p[0] === "tiempos" && p.length === 1) {
    const ids = [...new Set(String(q.get("paradas") || "").split(",").filter(x => ID.test(x)).map(Number))].sort((a, b) => a - b).slice(0, 150);
    if (!ids.length) return json({}, 200, 10);
    // se guardan las horas de llegada (no los minutos) y los minutos se calculan al contestar, quitando los buses que ya pasaron
    const raw = await cached("stela-multi2-" + ids.join("."), 10, ctx, async () => {
      const res = {}, ft = Date.now();
      for (let i = 0; i < ids.length; i += 50) {
        const j = await getJson(RT + "paradas", { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json" },
          body: JSON.stringify({ codigosParada: ids.slice(i, i + 50).map(pad), tipoLinea: "U" }) });
        for (const x of (j && j.data && j.data.tiempos) || []) {
          if (x.esEmpresaPropia === false) continue;
          const l = R.byCode[x.codigoLinea];
          (res[Number(x.codigoParada)] ||= []).push({ lineaId: l ? l.id : Number(x.codigoLinea), ll: llegadaMs(x, ft) });
        }
      }
      return res;
    });
    const now = Date.now(), out = {}, vs = await vehicles(ctx).catch(() => []);
    for (const [id, xs] of Object.entries(raw)) {
      const v = xs.filter(x => x.ll >= now - PASADO_MS && x.ll <= now + FUTURO_MS).map(x => ({ lineaId: x.lineaId, min: Math.max(0, Math.round((x.ll - now) / 60000)) }));
      // el mismo arreglo que en la ficha de la parada: un bus llegando que STELA manda a la vuelta siguiente
      for (const lid of new Set(v.map(x => x.lineaId))) {
        const mBus = minutosPorGPS(R, R.stopById[Number(id)], lid, vs, now), primero = Math.min(...v.filter(x => x.lineaId === lid).map(x => x.min));
        if (mBus != null && primero >= mBus + 5) v.push({ lineaId: lid, min: mBus });
      }
      if (v.length) out[id] = v;
    }
    return json(out, 200, 10);
  }
  // puntualidad real (se mide en el Worker; dentro de la app Android no hay base de datos: se le pregunta al Worker)
  if (p[0] === "puntualidad" && p.length <= 2) {
    if (env && env.PUNT) return puntualidadApi(p, env, R);
    const r = await doFetch("https://bus-compostela.lucasquintas237.workers.dev/api/" + p.join("/"), { headers: { Accept: "application/json" } });
    return json(r.ok ? await r.json() : [], r.ok ? 200 : 502, 600);
  }
  if (p[0] === "incidencias" && p.length === 1) return json(await incidents(ctx, lang), 200, TTL.short);
  if (p[0] === "lugares-interes") return json([], 200, TTL.day);
  return null;
}

/** Cron (cada 2 min): mide lo que STELA promete frente a cuándo llega de verdad (ver puntualidad.js). */
export async function cronPuntualidad(env, ctx) {
  const R = await red(ctx);
  return registrarPuntualidad(env, R, async ids => {
    const out = [];
    for (let i = 0; i < ids.length; i += 50) {
      const ft = Date.now();
      const j = await getJson(RT + "paradas", { method: "POST", headers: { "Content-Type": "application/json", Accept: "application/json" },
        body: JSON.stringify({ codigosParada: ids.slice(i, i + 50).map(pad), tipoLinea: "U" }) });
      for (const x of (j && j.data && j.data.tiempos) || []) {
        if (x.esEmpresaPropia === false) continue;
        const l = R.byCode[x.codigoLinea];
        out.push({ parada: Number(x.codigoParada), lineaId: l ? l.id : Number(x.codigoLinea), ll: llegadaMs(x, ft) });
      }
    }
    return out;
  });
}
