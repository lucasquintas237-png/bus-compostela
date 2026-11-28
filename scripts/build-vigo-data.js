#!/usr/bin/env node
/**
 * Descarga el GTFS de Vitrasa (datos abiertos del Concello de Vigo) y genera los JSON estáticos
 * que usa el Worker para imitar la forma de la API de TUSSA:
 *
 *   public/data/vigo/lineas.json     → [{ id, codigo, sinoptico, nombre, estilo }]
 *   public/data/vigo/trayectos.json  → { "<lineaId>": [{ id, nombre, sentido, paradas: [idParada…] }] }
 *   public/data/vigo/horarios.json   → { "<lineaId>": "<html con primeras/últimas salidas y frecuencia>" }
 *
 * Los id de parada son los del tiempo real (stop_code "P006930" → 6930).
 * Fuente de los datos: Ayuntamiento de Vigo (datos.vigo.org), licencia CC BY 4.0.
 *
 * Uso: node scripts/build-vigo-data.js [ruta-al-gtfs.zip]
 */
const fs = require("fs"), path = require("path"), zlib = require("zlib");

const GTFS_URL = "https://datos.vigo.org/data/transporte/gtfs_vigo.zip";
const OUT = path.join(__dirname, "..", "public", "data", "vigo");

// ---------- ZIP mínimo (sin dependencias) ----------
function unzip(buf) {
  let eocd = buf.length - 22;
  while (eocd >= 0 && buf.readUInt32LE(eocd) !== 0x06054b50) eocd--;
  if (eocd < 0) throw new Error("ZIP no válido");
  const n = buf.readUInt16LE(eocd + 10);
  let p = buf.readUInt32LE(eocd + 16);
  const files = {};
  for (let i = 0; i < n; i++) {
    const method = buf.readUInt16LE(p + 10), csize = buf.readUInt32LE(p + 20);
    const nameLen = buf.readUInt16LE(p + 28), extraLen = buf.readUInt16LE(p + 30), commLen = buf.readUInt16LE(p + 32);
    const local = buf.readUInt32LE(p + 42);
    const name = buf.toString("utf8", p + 46, p + 46 + nameLen);
    const lNameLen = buf.readUInt16LE(local + 26), lExtra = buf.readUInt16LE(local + 28);
    const data = buf.subarray(local + 30 + lNameLen + lExtra, local + 30 + lNameLen + lExtra + csize);
    files[path.basename(name)] = method === 8 ? zlib.inflateRawSync(data) : data;
    p += 46 + nameLen + extraLen + commLen;
  }
  return files;
}

// ---------- CSV ----------
function parseCsv(text) {
  text = text.replace(/^﻿/, "");
  const rows = [];
  let row = [], cell = "", q = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) { if (c === '"') { if (text[i + 1] === '"') { cell += '"'; i++; } else q = false; } else cell += c; }
    else if (c === '"') q = true;
    else if (c === ",") { row.push(cell); cell = ""; }
    else if (c === "\n" || c === "\r") { if (c === "\r" && text[i + 1] === "\n") i++; row.push(cell); rows.push(row); row = []; cell = ""; }
    else cell += c;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  const head = rows.shift().map(h => h.trim());
  return rows.filter(r => r.length > 1).map(r => Object.fromEntries(head.map((h, k) => [h, (r[k] ?? "").trim()])));
}

const toMin = t => { const [h, m] = t.split(":").map(Number); return h * 60 + m; };
const fmt = m => `${String(Math.floor(m / 60) % 24).padStart(2, "0")}:${String(m % 60).padStart(2, "0")}`;
const title = s => s.toLowerCase().replace(/(^|[\s(\/–-])(\p{L})/gu, (_, a, b) => a + b.toUpperCase())
  .replace(/\b(Da|De|Do|Das|Dos|E|A|O|Y|La|El)\b/g, w => w.toLowerCase()).replace(/^\p{L}/u, c => c.toUpperCase());
const norm = s => s.trim().replace(/[.\-\s]+$/, "");   // "15A." / "4A-" / "U1 " → variantes de la misma línea

async function main() {
  const zipPath = process.argv[2];
  let buf;
  if (zipPath) buf = fs.readFileSync(zipPath);
  else {
    console.log("Descargando", GTFS_URL);
    const r = await fetch(GTFS_URL, { headers: { "User-Agent": "bus-vigo-build/1.0 (unofficial)" } });
    if (!r.ok) throw new Error("GTFS: HTTP " + r.status);
    buf = Buffer.from(await r.arrayBuffer());
  }
  const z = unzip(buf);
  const csv = f => parseCsv(z[f].toString("utf8"));
  const routes = csv("routes.txt"), trips = csv("trips.txt"), stops = csv("stops.txt"), cal = csv("calendar_dates.txt");
  console.log(`GTFS: ${routes.length} rutas, ${trips.length} viajes, ${stops.length} paradas`);

  // paradas: stop_id GTFS → id tiempo real
  const rt = {}, stopName = {};
  for (const s of stops) { const id = parseInt((s.stop_code || "").replace(/\D/g, ""), 10); if (id) { rt[s.stop_id] = id; stopName[id] = s.stop_name.replace(/\s{2,}/g, " "); } }

  // líneas: se agrupan las variantes por nombre normalizado
  const groups = new Map();
  for (const r of routes) {
    const sn = norm(r.route_short_name);
    if (!sn) continue;
    if (!groups.has(sn)) groups.set(sn, { ids: [], names: [], color: r.route_color });
    const g = groups.get(sn);
    g.ids.push(r.route_id); g.names.push(r.route_long_name);
    if (r.route_short_name.trim() === sn) { g.main = r.route_id; g.color = r.route_color || g.color; g.long = r.route_long_name; }
  }
  const routeToLine = {}, lineas = [];
  for (const [sn, g] of groups) {
    const id = Math.min(...g.ids.map(Number).filter(Number.isFinite));
    for (const rid of g.ids) routeToLine[rid] = id;
    lineas.push({ id, codigo: String(id), sinoptico: sn, nombre: title(g.long || g.names[0] || sn).replace(/\s*–\s*/g, " – "), estilo: "#" + (g.color || "607d8b").toLowerCase() });
  }
  lineas.sort((a, b) => a.sinoptico.localeCompare(b.sinoptico, "es", { numeric: true }));

  // días de servicio: qué tipo de día es cada fecha
  const svcDays = {};
  for (const c of cal) if (c.exception_type === "1") (svcDays[c.service_id] ||= []).push(c.date);
  const dayType = d => { const w = new Date(+d.slice(0, 4), +d.slice(4, 6) - 1, +d.slice(6, 8)).getDay(); return w === 0 ? "dom" : w === 6 ? "sab" : "lab"; };

  // secuencias de paradas por viaje (solo hace falta el primer horario y el orden)
  const tripInfo = {};
  for (const t of trips) tripInfo[t.trip_id] = t;
  const seq = {}, first = {};
  const st = z["stop_times.txt"].toString("utf8").split(/\r?\n/);
  const h = st[0].replace(/^﻿/, "").split(",");
  const iT = h.indexOf("trip_id"), iS = h.indexOf("stop_id"), iQ = h.indexOf("stop_sequence"), iD = h.indexOf("departure_time");
  for (let k = 1; k < st.length; k++) {
    const r = st[k].split(","); if (r.length < 4) continue;
    (seq[r[iT]] ||= []).push([+r[iQ], rt[r[iS]] || null]);
    if (+r[iQ] === 1 || !(r[iT] in first) || +r[iQ] < first[r[iT]][0]) first[r[iT]] = [+r[iQ], toMin(r[iD])];
  }

  // por línea y sentido: el recorrido más frecuente + horas de salida por tipo de día
  const trayectos = {}, horarios = {};
  const byLineDir = {};
  for (const t of trips) {
    const lid = routeToLine[t.route_id]; if (lid == null || !seq[t.trip_id]) continue;
    const key = lid + "|" + (t.direction_id || "0");
    const stopsSeq = seq[t.trip_id].sort((a, b) => a[0] - b[0]).map(x => x[1]).filter(Boolean);
    const sig = stopsSeq.join(",");
    const e = (byLineDir[key] ||= { lid, dir: +(t.direction_id || 0), pats: {}, heads: {}, deps: { lab: new Set(), sab: new Set(), dom: new Set() } });
    e.pats[sig] = (e.pats[sig] || 0) + 1;
    e.heads[t.trip_headsign] = (e.heads[t.trip_headsign] || 0) + 1;
    const dep = first[t.trip_id] && first[t.trip_id][1];
    if (dep != null) for (const d of svcDays[t.service_id] || []) e.deps[dayType(d)].add(dep);
  }
  const top = o => Object.entries(o).sort((a, b) => b[1] - a[1])[0][0];
  const freq = arr => { if (arr.length < 3) return null; const g = []; for (let k = 1; k < arr.length; k++) g.push(arr[k] - arr[k - 1]); g.sort((a, b) => a - b); return g[Math.floor(g.length / 2)]; };
  for (const e of Object.values(byLineDir).sort((a, b) => a.lid - b.lid || a.dir - b.dir)) {
    const paradas = top(e.pats).split(",").map(Number);
    const head = title(top(e.heads) || "");
    const origen = stopName[paradas[0]] || "";
    const tray = { id: e.lid * 10 + e.dir, nombre: head ? `${origen} → ${head}` : origen, sentido: e.dir ? "VUELTA" : "IDA", paradas };
    (trayectos[e.lid] ||= []).push(tray);
    const rows = [["lab", "Laborables"], ["sab", "Sábados"], ["dom", "Domingos y festivos"]].map(([k, label]) => {
      const d = [...e.deps[k]].sort((a, b) => a - b);
      if (!d.length) return `<li><b>${label}:</b> sin servicio</li>`;
      const f = freq(d);
      return `<li><b>${label}:</b> de ${fmt(d[0])} a ${fmt(d[d.length - 1])} · ${d.length} salidas${f ? ` · cada ~${f} min` : ""}</li>`;
    }).join("");
    horarios[e.lid] = (horarios[e.lid] || "") + `<p><b>${tray.nombre}</b></p><ul>${rows}</ul>`;
  }
  for (const l of lineas) if (horarios[l.id]) horarios[l.id] += `<p>Salidas desde la cabecera según el GTFS oficial de Vitrasa. Fuente de los datos: Ayuntamiento de Vigo.</p>`;

  const dates = cal.map(c => c.date).sort();
  fs.mkdirSync(OUT, { recursive: true });
  fs.writeFileSync(path.join(OUT, "lineas.json"), JSON.stringify(lineas));
  fs.writeFileSync(path.join(OUT, "trayectos.json"), JSON.stringify(trayectos));
  fs.writeFileSync(path.join(OUT, "horarios.json"), JSON.stringify(horarios));
  fs.writeFileSync(path.join(OUT, "gtfs-info.json"), JSON.stringify({ generado: new Date().toISOString(), desde: dates[0], hasta: dates[dates.length - 1] }));
  console.log(`OK: ${lineas.length} líneas, ${Object.values(trayectos).flat().length} trayectos → ${OUT}`);
}
main().catch(e => { console.error(e); process.exit(1); });
