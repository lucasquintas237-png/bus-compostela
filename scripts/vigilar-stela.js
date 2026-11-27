// Vigila si la nueva red de bus de Santiago (STELA · A/BUS) ya tiene app, web en tiempo real o API/GTFS.
// Lo ejecuta GitHub Actions cada semana. Escribe un resumen en markdown en la salida estándar
// y, si hay novedades, deja "hallazgos=1" en $GITHUB_OUTPUT para que el workflow abra un issue.
const fs = require("fs");

const UA = "Mozilla/5.0 (compatible; bus-compostela-vigia/1.0; +https://github.com)";
const PAGES = [
  { name: "stela.gal", url: "https://stela.gal/" },
  { name: "tussa.gal", url: "https://tussa.gal/" },
];
// Señales de que ya hay algo utilizable
const SIGNALS = [
  { re: /play\.google\.com\/store\/apps\/details\?id=([\w.]+)/gi, what: "App en Google Play" },
  { re: /apps\.apple\.com\/[\w/-]*app\/[^"' ]+/gi, what: "App en App Store" },
  { re: /\bgtfs(?:[-_ ]?(?:rt|realtime|tempo real))?\b/gi, what: "Mención a GTFS" },
  { re: /\b(?:api|datos abertos|datos abiertos|open data)\b/gi, what: "Mención a API o datos abiertos" },
  { re: /\b(?:tempo real|tiempo real)\b/gi, what: "Mención a tiempo real" },
  { re: /https?:\/\/[\w.-]*(?:abus|stela)[\w.-]*\.[a-z]{2,}[^"' <]*/gi, what: "Enlace a un dominio A/BUS o STELA" },
];
// Lo que ya conocíamos (no avisar de esto)
const KNOWN = [/es\.tussa\.movilidad\.maisbus/i, /id978416649/i, /stela\.gal\/?$/i, /tempo real dos servizos/i];

(async () => {
  const found = [];
  let report = `## Vigilancia de STELA · ${new Date().toISOString().slice(0, 10)}\n\n`;
  for (const p of PAGES) {
    let html = "";
    try {
      const r = await fetch(p.url, { headers: { "User-Agent": UA }, signal: AbortSignal.timeout(20000) });
      html = await r.text();
      report += `- **${p.name}**: HTTP ${r.status}, ${html.length} caracteres\n`;
    } catch (e) { report += `- **${p.name}**: error (${e.message})\n`; continue; }
    const text = html.replace(/<script[\s\S]*?<\/script>|<style[\s\S]*?<\/style>/gi, " ");
    for (const s of SIGNALS) {
      for (const m of text.matchAll(s.re)) {
        const ctx = text.slice(Math.max(0, m.index - 80), m.index + 120).replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim();
        if (KNOWN.some(k => k.test(m[0]) || k.test(ctx))) continue;
        found.push({ page: p.name, what: s.what, match: m[0], ctx });
      }
    }
  }
  // quitar duplicados
  const uniq = [...new Map(found.map(f => [f.page + f.match.toLowerCase(), f])).values()];
  if (uniq.length) {
    report += `\n### Posibles novedades\n\n` + uniq.map(f => `- **${f.what}** en ${f.page}: \`${f.match}\`\n  > …${f.ctx}…`).join("\n") + "\n";
    report += `\nRevisa si ya hay una app o API de A/BUS para actualizar Bus Compostela (posiciones GPS reales, nueva red).\n`;
  } else {
    report += `\nSin novedades: todavía no hay app ni API públicas de A/BUS.\n`;
  }
  console.log(report);
  if (process.env.GITHUB_OUTPUT) fs.appendFileSync(process.env.GITHUB_OUTPUT, `hallazgos=${uniq.length ? 1 : 0}\n`);
  if (process.env.GITHUB_STEP_SUMMARY) fs.appendFileSync(process.env.GITHUB_STEP_SUMMARY, report);
  fs.writeFileSync("vigilancia.md", report);
})();
