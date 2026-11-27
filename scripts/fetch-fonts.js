// Descarga las fuentes de Google Fonts (Roboto Flex y Material Symbols Rounded) para servirlas desde la app.
// Uso: node fetch_fonts.js <carpeta destino>  → crea fonts.css y los .woff2
const fs = require("fs"), path = require("path");
const out = process.argv[2];
fs.mkdirSync(out, { recursive: true });
const UA = "Mozilla/5.0 (Linux; Android 16) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0 Mobile Safari/537.36";
const SRC_HTML = process.argv[3];   // index.html para sacar los iconos que se usan
const CODEPOINTS = "https://raw.githubusercontent.com/google/material-design-icons/master/variablefont/MaterialSymbolsRounded%5BFILL%2CGRAD%2Copsz%2Cwght%5D.codepoints";
(async () => {
  // iconos usados: palabras del código que existen en la lista oficial de Material Symbols
  const valid = new Set((await (await fetch(CODEPOINTS)).text()).split("\n").map(l => l.split(" ")[0]).filter(Boolean));
  const words = new Set(fs.readFileSync(SRC_HTML, "utf8").match(/\b[a-z][a-z0-9_]{1,40}\b/g));
  const icons = [...words].filter(w => valid.has(w)).sort();
  console.log(`iconos detectados: ${icons.length}`);
  const FAMILIES = [
    { css: "https://fonts.googleapis.com/css2?family=Roboto+Flex:opsz,wdth,wght@8..144,25..151,100..1000&display=swap", keep: ["latin", "latin-ext"] },
    { css: "https://fonts.googleapis.com/css2?family=Inter:opsz,wght@14..32,100..900&display=swap", keep: ["latin", "latin-ext"], prefix: "inter-" },
    { css: "https://fonts.googleapis.com/css2?family=Material+Symbols+Rounded:opsz,wght,FILL,GRAD@20..48,100..700,0..1,-50..200&display=block&icon_names=" + icons.join(","), keep: null },
  ];
  let css = "/* Fuentes servidas desde la propia app (sin depender de la red al arrancar). Licencias: OFL / Apache 2.0 */\n";
  let n = 0;
  for (const f of FAMILIES) {
    const text = await (await fetch(f.css, { headers: { "User-Agent": UA } })).text();
    // bloques "/* subset */ @font-face {...}" (Material Symbols no lleva comentario)
    const blocks = text.split(/(?=\/\*)/).filter(b => b.includes("@font-face"));
    for (const b of blocks) {
      const subset = (b.match(/\/\*\s*([\w-]+)\s*\*\//) || [])[1] || "all";
      if (f.keep && !f.keep.includes(subset)) continue;
      const url = (b.match(/url\((https:[^)]+)\)\s*format\('woff2'\)/) || [])[1];
      if (!url) continue;
      const name = (b.includes("Material Symbols") ? "material-symbols-rounded" : (f.prefix || "roboto-flex-") + subset) + ".woff2";
      const buf = Buffer.from(await (await fetch(url, { headers: { "User-Agent": UA } })).arrayBuffer());
      fs.writeFileSync(path.join(out, name), buf);
      css += b.replace(url, name).trim() + "\n";
      console.log(`${name}  ${(buf.length / 1024).toFixed(0)} KB`);
      n++;
    }
  }
  fs.writeFileSync(path.join(out, "fonts.css"), css);
  console.log(`fonts.css con ${n} @font-face`);
})().catch(e => { console.error("error:", e.message); process.exit(1); });
