/**
 * Autobuses interurbanos de la Xunta (Transporte Público de Galicia) — servidor de la app oficial (tpgal-ws.xunta.gal).
 * API no oficial: puede cambiar sin aviso. Solo horarios programados (el tiempo real SIRI usa una clave de la app oficial y no se usa).
 *
 *   /xunta/api/buscar?q=texto                      → paradas y concellos
 *   /xunta/api/viajes?o=id&ot=tipo&d=id&dt=tipo&fecha=AAAA-MM-DD → buses de ese día entre dos sitios
 *   /xunta/api/salidas?parada=id&fecha=AAAA-MM-DD&desde=HH:MM     → próximas salidas desde una parada
 */
import { UA, TTL, json, cached } from "./common.js";

const BASE = "https://tpgal-ws.xunta.gal/tpgal_ws/rest";
const TYPES = new Set(["busstop", "municipality"]);
const NUM = /^\d{1,12}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const TIME = /^\d{2}:\d{2}$/;

async function tp(path) {
  const r = await fetch(BASE + path, { headers: { "User-Agent": UA, Accept: "application/json", "Accept-Language": "es-ES,es;q=0.9,gl;q=0.8" }, signal: AbortSignal.timeout(12000) });
  if (!r.ok) throw new Error("xunta " + r.status);
  return r.json();
}

/** Medianoche de esa fecha en Madrid, en milisegundos (lo que espera el servidor). */
function madridMidnight(ymd) {
  const [y, m, d] = ymd.split("-").map(Number);
  const utc = Date.UTC(y, m - 1, d, 12);
  const off = new Intl.DateTimeFormat("en-US", { timeZone: "Europe/Madrid", timeZoneName: "shortOffset" }).formatToParts(new Date(utc))
    .find(p => p.type === "timeZoneName").value;              // "GMT+1" / "GMT+2"
  const h = parseInt(off.replace("GMT", "") || "0", 10);
  return Date.UTC(y, m - 1, d) - h * 3600000;
}
const toMin = t => { const [h, m] = String(t || "0:0").split(":").map(Number); return h * 60 + m; };
const clean = s => String(s || "").replace(/\s{2,}/g, " ").trim();

export async function xuntaApi(p, q, env, ctx) {
  if (p[0] === "buscar" && p.length === 1) {
    const t = (q.get("q") || "").trim();
    if (t.length < 2 || t.length > 60) return json({ error: "q no válido" }, 400);
    const r = await cached("xunta-ac-" + t.toLowerCase(), TTL.hour, ctx, () => tp(`/busstops/autocomplete?text=${encodeURIComponent(t)}&num_results=20`));
    return json((r.results || []).filter(x => TYPES.has(x.type)).map(x => ({
      id: x.id, tipo: x.type, nombre: clean(x.text), lat: x.location ? x.location.latitude : null, lon: x.location ? x.location.longitude : null,
    })), 200, TTL.hour);
  }

  if (p[0] === "viajes" && p.length === 1) {
    const o = q.get("o"), d = q.get("d"), ot = q.get("ot"), dt = q.get("dt"), fecha = q.get("fecha");
    if (!NUM.test(o || "") || !NUM.test(d || "") || !TYPES.has(ot) || !TYPES.has(dt) || !DATE.test(fecha || "")) return json({ error: "parámetros no válidos" }, 400);
    const r = await cached(`xunta-v-${o}-${ot}-${d}-${dt}-${fecha}`, 600, ctx,
      () => tp(`/service/search?origin_id=${o}&origin_type=${ot}&destination_id=${d}&destination_type=${dt}&date=${madridMidnight(fecha)}&page_number=1&page_size=300`));
    const out = (r.results || []).map(x => ({
      id: x.id, linea: clean(x.line_name), codigo: x.line_code, operador: clean(x.operator),
      sale: x.origin && x.origin.time, llega: x.destination && x.destination.time,
      desde: clean(x.origin && x.origin.busstop), hasta: clean(x.destination && x.destination.busstop),
      desdeId: x.origin && x.origin.id, hastaId: x.destination && x.destination.id,
      frecuencia: clean(x.week_frequency), temporada: clean(x.anual_frequency),
      demanda: !!x.on_demand, escolar: !!x.school_integration, avisos: x.warnings || null,
    })).filter(x => x.sale).sort((a, b) => toMin(a.sale) - toMin(b.sale));
    return json(out, 200, 600);
  }

  if (p[0] === "salidas" && p.length === 1) {
    const id = q.get("parada"), fecha = q.get("fecha"), desde = q.get("desde") || "00:00";
    if (!NUM.test(id || "") || !DATE.test(fecha || "") || !TIME.test(desde)) return json({ error: "parámetros no válidos" }, 400);
    const [y, m, d] = fecha.split("-");
    const r = await cached(`xunta-s-${id}-${fecha}-${desde}`, TTL.short, ctx,
      () => tp(`/public/expedition/from?stopId=${id}&tripDate=${encodeURIComponent(`${d}/${m}/${y} ${desde}`)}`));
    const out = (r.results || [])
      .filter(x => x.destination_line_stop && String(x.destination_line_stop.stop_id) !== String(id))   // fuera los que terminan aquí
      .map(x => ({
        hora: x.passing_time, linea: clean(x.line_name), operador: clean(x.operator && x.operator.text),
        destino: clean(x.destination_line_stop.stop_name), destinoConcello: clean(x.destination_line_stop.town_name), llega: x.destination_line_stop.departure_time,
        origen: clean(x.origin_line_stop && x.origin_line_stop.stop_name), frecuencia: clean(x.week_frecuency), temporada: clean(x.anual_frecuency),
        demanda: !!x.on_demand, escolar: !!x.scholar,
      })).slice(0, 80);
    return json({ parada: clean(r.text), resultados: out }, 200, TTL.short);
  }
  return null;
}
