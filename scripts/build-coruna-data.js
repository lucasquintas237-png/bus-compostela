#!/usr/bin/env node
/**
 * Descarga los datos generales de iTranvías (líneas, rutas, paradas y tarifas de A Coruña) y los guarda en
 * public/data/coruna/info.json para que el Worker los sirva sin pedírselos a iTranvías (que limita las IP de Cloudflare).
 * Uso: node scripts/build-coruna-data.js
 */
const fs = require("fs"), path = require("path");
const OUT = path.join(__dirname, "..", "public", "data", "coruna");

(async () => {
  const r = await fetch("https://itranvias.com/queryitr_v3.php?func=7&dato=20160101T000000_es_0_20160101T000000",
    { headers: { "User-Agent": "bus-galicia-build/1.0 (unofficial)", Accept: "application/json" } });
  if (!r.ok) throw new Error("iTranvías: HTTP " + r.status);
  const j = JSON.parse(await r.text());
  if (j.resultado !== "OK") throw new Error("iTranvías: " + (j.error || "error"));
  const a = j.iTranvias.actualizacion;
  fs.mkdirSync(OUT, { recursive: true });
  fs.writeFileSync(path.join(OUT, "info.json"), JSON.stringify({ fecha: a.fecha, lineas: a.lineas, paradas: a.paradas, precios: a.precios }));
  console.log(`OK: ${a.lineas.length} líneas, ${a.paradas.length} paradas (actualización ${a.fecha}) → ${OUT}`);
})().catch(e => { console.error(e); process.exit(1); });
