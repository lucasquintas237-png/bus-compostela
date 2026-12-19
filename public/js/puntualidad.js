/**
 * Puntualidad real de STELA: cuánto se equivoca lo que STELA promete con unos 10 minutos de antelación.
 *
 * Cada 2 minutos (cron) se miran los tiempos de las ~150 paradas con más líneas, en 3 peticiones de 50 (las mismas
 * que hace la web oficial). Para cada parada y línea se apunta la hora que STELA promete cuando al bus le faltan
 * 8–15 min y se sigue ese mismo bus hasta que llega: la diferencia entre lo prometido y la llegada es una muestra.
 *
 * En D1 solo se guardan sumas por parada, línea y hora del día (pocas escrituras y lecturas baratas):
 *   punt(parada, linea, hora, n, suma, puntual, tarde, pronto)    suma = segundos de diferencia acumulados
 * Lo que se está siguiendo (buses aún de camino) va en una fila de la tabla estado (la caché del edge no guarda nada en workers.dev).
 */
import { json } from "./common.js";

const MARGEN = 90;              // ±90 s: "a su hora"
const MIN_N = 5;                // por debajo no se enseña nada
const HORA = new Intl.DateTimeFormat("en-GB", { timeZone: "Europe/Madrid", hour: "2-digit", hourCycle: "h23" });
const horaMadrid = ms => Number(HORA.format(new Date(ms)));

export const ESQUEMA = `CREATE TABLE IF NOT EXISTS punt (
  parada INTEGER NOT NULL, linea INTEGER NOT NULL, hora INTEGER NOT NULL,
  n INTEGER NOT NULL DEFAULT 0, suma INTEGER NOT NULL DEFAULT 0,
  puntual INTEGER NOT NULL DEFAULT 0, tarde INTEGER NOT NULL DEFAULT 0, pronto INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (parada, linea, hora));
CREATE TABLE IF NOT EXISTS estado (k TEXT PRIMARY KEY, v TEXT NOT NULL)`;

/** Paradas que se vigilan: las que más líneas tienen (cubren casi todos los recorridos). */
function panel(R) {
  return R.stops.filter(s => s.lineas.length).sort((a, b) => b.lineas.length - a.lineas.length || a.id - b.id).slice(0, 150).map(s => s.id);
}

/** Una pasada del cron. `tiempos(ids)` devuelve [{parada, lineaId, ll}] (ll = hora de llegada prometida, ms). */
export async function registrar(env, R, tiempos) {
  if (!env || !env.PUNT) return { ok: false, motivo: "sin base de datos" };
  const now = Date.now();
  const vistos = await tiempos(panel(R));
  // por parada y línea, las llegadas ordenadas
  const porPar = new Map();
  for (const x of vistos) {
    const k = x.parada + ":" + x.lineaId;
    if (!porPar.has(k)) porPar.set(k, []);
    porPar.get(k).push(x.ll);
  }
  for (const v of porPar.values()) v.sort((a, b) => a - b);

  const fila = await env.PUNT.prepare("SELECT v FROM estado WHERE k = ?1").bind("seguimiento").first();
  const seg = fila ? JSON.parse(fila.v) : {};
  const cerradas = [];
  for (const [k, s] of Object.entries(seg)) {
    const lls = porPar.get(k) || [];
    // el mismo bus: la llegada que más se parece a la última que se vio
    let mejor = null;
    // (entre dos pasadas, 2 min, la hora prometida casi nunca se mueve más de 3 min: con más margen se cogía el bus anterior)
    for (const ll of lls) if (Math.abs(ll - s.l) <= 3 * 60e3 && (mejor == null || Math.abs(ll - s.l) < Math.abs(mejor - s.l))) mejor = ll;
    if (mejor != null) {
      s.l = mejor; s.lt = now;
      if (mejor <= now) { cerradas.push([k, s, mejor]); delete seg[k]; }
    } else if (s.l <= now + 2 * 60e3 && now - s.lt <= 5 * 60e3) {
      cerradas.push([k, s, s.l]); delete seg[k];      // desapareció justo al llegar: llegó cuando decía la última vez
    } else if (now - s.lt > 10 * 60e3 || s.l < now - 10 * 60e3) {
      delete seg[k];                                   // se le perdió la pista
    }
  }
  // empezar a seguir buses a los que les faltan 8–15 min
  for (const [k, lls] of porPar) {
    if (seg[k]) continue;
    const ll = lls.find(x => x - now >= 8 * 60e3 && x - now <= 15 * 60e3);
    if (ll) seg[k] = { p: ll, l: ll, lt: now };
  }
  await env.PUNT.prepare("INSERT INTO estado (k, v) VALUES (?1, ?2) ON CONFLICT (k) DO UPDATE SET v = ?2").bind("seguimiento", JSON.stringify(seg)).run();

  if (cerradas.length) {
    const st = env.PUNT.prepare(`INSERT INTO punt (parada, linea, hora, n, suma, puntual, tarde, pronto) VALUES (?1, ?2, ?3, 1, ?4, ?5, ?6, ?7)
      ON CONFLICT (parada, linea, hora) DO UPDATE SET n = n + 1, suma = suma + ?4, puntual = puntual + ?5, tarde = tarde + ?6, pronto = pronto + ?7`);
    await env.PUNT.batch(cerradas.map(([k, s, real]) => {
      const [parada, linea] = k.split(":").map(Number), err = Math.round((real - s.p) / 1000);
      return st.bind(parada, linea, horaMadrid(s.p), err, Math.abs(err) <= MARGEN ? 1 : 0, err > MARGEN ? 1 : 0, err < -MARGEN ? 1 : 0);
    }));
  }
  return { ok: true, siguiendo: Object.keys(seg).length, nuevas: cerradas.length };
}

const fila = (R, r) => {
  const l = R.byId[r.linea];
  return {
    lineaId: r.linea, sinoptico: l ? l.sinoptico : String(r.linea), estilo: l ? l.estilo : "#607d8b", n: r.n,
    retraso: Math.round(r.suma / r.n / 6) / 10,                    // minutos, con un decimal (+ = llega más tarde de lo prometido)
    puntual: Math.round(100 * r.puntual / r.n), tarde: Math.round(100 * r.tarde / r.n), pronto: Math.round(100 * r.pronto / r.n),
  };
};

/** /api/puntualidad            → cada línea en toda la red
    /api/puntualidad/{parada}   → cada línea en esa parada, en total y a esta hora (±1 h) */
export async function api(p, env, R) {
  if (!env || !env.PUNT) return null;
  if (p.length === 1) {
    const { results } = await env.PUNT.prepare(`SELECT linea, SUM(n) n, SUM(suma) suma, SUM(puntual) puntual, SUM(tarde) tarde, SUM(pronto) pronto
      FROM punt GROUP BY linea HAVING SUM(n) >= ${MIN_N}`).all();
    const lineas = results.map(r => fila(R, r)).sort((a, b) => b.puntual - a.puntual);
    const t = results.reduce((a, r) => ({ n: a.n + r.n, puntual: a.puntual + r.puntual }), { n: 0, puntual: 0 });
    return json({ muestras: t.n, puntual: t.n ? Math.round(100 * t.puntual / t.n) : null, margenSegundos: MARGEN, lineas }, 200, 1800);
  }
  if (p.length === 2 && /^\d{1,6}$/.test(p[1])) {
    const h = horaMadrid(Date.now()), horas = [(h + 23) % 24, h, (h + 1) % 24];
    const { results } = await env.PUNT.prepare(`SELECT linea, hora, n, suma, puntual, tarde, pronto FROM punt WHERE parada = ?1`).bind(Number(p[1])).all();
    const por = new Map();
    for (const r of results) {
      const a = por.get(r.linea) || { linea: r.linea, n: 0, suma: 0, puntual: 0, tarde: 0, pronto: 0, ahora: { linea: r.linea, n: 0, suma: 0, puntual: 0, tarde: 0, pronto: 0 } };
      for (const o of horas.includes(r.hora) ? [a, a.ahora] : [a]) { o.n += r.n; o.suma += r.suma; o.puntual += r.puntual; o.tarde += r.tarde; o.pronto += r.pronto; }
      por.set(r.linea, a);
    }
    const out = [...por.values()].filter(a => a.n >= MIN_N).map(a => ({ ...fila(R, a), ahora: a.ahora.n >= MIN_N ? fila(R, a.ahora) : null }));
    return json(out, 200, 600);
  }
  return null;
}
