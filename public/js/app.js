"use strict";
const API = "https://app.tussa.org/tussa/api";
let REFRESH_MS = 30000;          // se ajusta en "Ajustes → Actualizar tiempos cada"
const CENTER = [42.8782, -8.5448];
const $view = document.getElementById("view");
const $fab = document.getElementById("fabslot");
let reduced = matchMedia("(prefers-reduced-motion: reduce)").matches || document.documentElement.classList.contains("reduce-motion");
let timer = null, manualRefresh = null, routeToken = 0, lineasCache = null, allStops = null, map = null, prevMins = {};

/* =====================================================================
   Motion: curvas de muelle físicas (M3 Expressive motion physics)
   ===================================================================== */
(function springs() {
  if (!CSS.supports("transition-timing-function", "linear(0, 1)")) return;
  const spring = (k, c, T, N = 50) => {
    let x = 0, v = 0, t = 0; const dt = 1 / 1000, pts = [];
    for (let i = 0; i <= N; i++) { const target = (i / N) * T; while (t < target) { v += (-k * (x - 1) - c * v) * dt; x += v * dt; t += dt; } pts.push(+x.toFixed(4)); }
    pts[N] = 1; return `linear(${pts.join(",")})`;
  };
  const s = document.documentElement.style;
  s.setProperty("--ease-b", spring(240, 17, .6));  s.setProperty("--d-b", ".6s");   // bouncy spatial
  s.setProperty("--ease-f", spring(520, 28, .35)); s.setProperty("--d-f", ".35s");  // fast spatial
  s.setProperty("--ease-s", spring(220, 30, .45)); s.setProperty("--d-s", ".45s");  // effects (sin rebote)
})();

/* =====================================================================
   Formas M3 Expressive (polígonos de igual nº de puntos → animables)
   ===================================================================== */
(function makeShapes() {
  const N = 72;
  const poly = f => "polygon(" + Array.from({ length: N }, (_, i) => {
    const t = (i / N) * Math.PI * 2 - Math.PI / 2, r = f(t);
    return (50 + 50 * r * Math.cos(t)).toFixed(2) + "% " + (50 + 50 * r * Math.sin(t)).toFixed(2) + "%";
  }).join(",") + ")";
  const cookie = (n, a) => t => 1 - a + a * Math.cos(n * t);
  const se = p => t => Math.pow(Math.pow(Math.abs(Math.cos(t)), p) + Math.pow(Math.abs(Math.sin(t)), p), -1 / p);
  const shapes = { circle: () => 1, sq: se(4.5), pill: t => se(3)(t) * (Math.abs(Math.cos(t)) > .5 ? 1 : .8),
    c4: cookie(4, .09), c6: cookie(6, .07), c9: cookie(9, .055), c12: cookie(12, .04) };
  for (const [k, f] of Object.entries(shapes)) document.documentElement.style.setProperty("--shape-" + k, poly(f));
})();
const TILE_SHAPES = ["c4", "sq", "c9", "circle", "c6", "c12"];
const WAVE = (() => { let d = "M0 6"; for (let x = 0; x <= 1800; x += 2) d += ` L${x} ${(6 + 3.2 * Math.sin((x / 26) * Math.PI * 2)).toFixed(2)}`; return `<svg viewBox="0 0 1800 12" preserveAspectRatio="none"><path d="${d}"/></svg>`; })();

/* =====================================================================
   utilidades
   ===================================================================== */
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
const norm = s => String(s || "").normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase();
const color = c => /^#[0-9a-f]{6}$/i.test(c || "") ? c : /^#[0-9a-f]{3}$/i.test(c || "") ? "#" + [...c.slice(1)].map(x => x + x).join("") : "#777777";
function onColor(hex) {
  const [r, g, b] = [1, 3, 5].map(i => { const v = parseInt(hex.substr(i, 2), 16) / 255; return v <= .03928 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4; });
  const L = .2126 * r + .7152 * g + .0722 * b;
  return (1.05 / (L + .05)) >= ((L + .05) / .05) ? "#fff" : "#141414";
}
const lineVars = l => { const c = color(l.estilo); return `--c:${c};--oc:${onColor(c)}`; };
const badge = (l, size = "s") => `<span class="badge ${size}" style="${lineVars(l)}">${esc(l.sinoptico)}</span>`;
const hhmm = (d = new Date()) => d.toLocaleTimeString("es", { hour: "2-digit", minute: "2-digit" });
const sleep = ms => new Promise(r => setTimeout(r, ms));

/* Si la web la sirve el Worker, se usa su proxy /api (con caché). Si no (archivo local u otro
   servidor), se llama directamente a la API de TUSSA. */
/* Dentro de la app Android (Capacitor) la web se sirve desde el propio APK, así que se llama
   al Worker con su URL completa. */
const IN_APP = !!(window.Capacitor && window.Capacitor.isNativePlatform && window.Capacitor.isNativePlatform());
const WORKER_URL = "https://bus-compostela.lucasquintas237.workers.dev";
const ORIGIN = /^bus-compostela\.[a-z0-9-]+\.workers\.dev$/.test(location.host) ? "" : WORKER_URL;
let WORKER = ORIGIN + "/santiago";   // se ajusta a la ciudad elegida (applyCity)
/* Plugin nativo de avisos de llegada (solo existe dentro de la app Android) */
const BusAlerts = IN_APP
  ? (window.Capacitor.registerPlugin ? window.Capacitor.registerPlugin("BusAlerts") : (window.Capacitor.Plugins || {}).BusAlerts) || null
  : null;
let currentStop = null;
/* Barra "Liquid Glass" nativa con shader AGSL (opcional, Android 13+) */
const GlassNav = IN_APP ? (window.Capacitor.Plugins || {}).GlassNav || null : null;
let glassH = 0, currentTab = "inicio", avisosCount = 0;
/* Widget de Android: copia las favoritas (localStorage) al lado nativo */
function syncWidget() {
  if (!BusAlerts) return;
  try { BusAlerts.setFavorites({ favs: JSON.parse(localStorage.getItem(SK("favParadas")) || "[]"), apiBase: absBase() }).catch(() => {}); } catch {}
}
/* Desvíos de tus líneas: Android revisa cada ~2 h las incidencias de las líneas que pasan por tus favoritas */
async function syncWatch() {
  if (!BusAlerts) return;
  let lines = [];
  if (settings.watch) {
    try {
      const ids = new Set(favs.all().map(f => String(f.id)));
      const all = await getAllStops();
      lines = [...new Set(all.filter(s => ids.has(String(s.id))).flatMap(s => (s.lineas || []).map(l => l.sinoptico)))];
    } catch {}
  }
  return BusAlerts.setWatch({ enabled: !!settings.watch, lines, lang: settings.lang, apiBase: absBase() });
}
/* =====================================================================
   ajustes (se guardan en localStorage "ajustes")
   ===================================================================== */
const DEFAULTS = { theme: "system", dynamic: false, motion: "system", lang: "es", refresh: 30, start: "inicio", alertDefault: 5, navStyle: "glass", watch: false, simple: false,
  // lente Liquid Glass (por defecto, los de LiquidBottomTabs de Kyant0)
  glassA: 14, glassH: 10, glassDepth: 0, glassChroma: true, glassTint: 50 };
const LENS_DEFAULTS = { glassA: 14, glassH: 10, glassDepth: 0, glassChroma: true, glassTint: 50 };
const lensParams = () => ({ amount: +settings.glassA, height: +settings.glassH, depth: settings.glassDepth / 100, chroma: settings.glassChroma ? 1 : 0, tint: settings.glassTint / 100 });
const settings = Object.assign({}, DEFAULTS, (() => { try { return JSON.parse(localStorage.getItem("ajustes") || "{}"); } catch { return {}; } })());
const saveSettings = () => localStorage.setItem("ajustes", JSON.stringify(settings));

/* =====================================================================
   Santiago (única ciudad). Las claves de localStorage son las de siempre.
   ===================================================================== */
const CITY = { name: "Santiago", full: "Santiago de Compostela", op: "TUSSA", center: [42.8782, -8.5448], incid: "Incidencias de TUSSA",
  footer: "Web no oficial · datos en tiempo real de la API de MáisBus (TUSSA) · mapa © OpenStreetMap" };
const cityId = () => "santiago";
const cityCfg = () => CITY;
const SK = k => k;
const absBase = () => `${WORKER_URL}/santiago`;                       // para el lado nativo (avisos, widget)
function applyCity() {
  WORKER = ORIGIN + "/santiago";
  const f = document.getElementById("footer"); if (f) f.innerHTML = CITY.footer;
  const q = document.getElementById("q"); if (q) q.placeholder = "Buscar parada o número";
}
applyCity();
const darkMQ = matchMedia("(prefers-color-scheme: dark)"), motionMQ = matchMedia("(prefers-reduced-motion: reduce)");

function applyTheme() {
  const dark = settings.theme === "dark" || (settings.theme === "system" && darkMQ.matches);
  const r = document.documentElement;
  r.dataset.theme = dark ? "dark" : "light";
  r.style.colorScheme = dark ? "dark" : "light";

  return applyDynamic();
}
function applyMotion() {
  const r = document.documentElement;
  r.classList.toggle("reduce-motion", settings.motion === "reduced");
  r.classList.toggle("full-motion", settings.motion === "full");
  reduced = settings.simple || settings.motion === "reduced" || (settings.motion === "system" && motionMQ.matches);
  r.classList.toggle("simple", !!settings.simple);
  if (settings.simple) r.classList.add("reduce-motion");
}
darkMQ.addEventListener?.("change", () => { if (settings.theme === "system") applyTheme(); });
motionMQ.addEventListener?.("change", applyMotion);

/* Material You: tonos del sistema → tokens de M3 */
const DYN_KEYS = ["--primary", "--on-primary", "--primary-container", "--on-primary-container", "--secondary", "--secondary-container",
  "--on-secondary-container", "--tertiary", "--tertiary-container", "--on-tertiary-container", "--surface", "--sc-lowest", "--sc-low",
  "--sc", "--sc-high", "--sc-highest", "--on-surface", "--on-surface-variant", "--outline", "--outline-variant",
  "--inverse-surface", "--inverse-on-surface", "--inverse-primary"];
let sysColors = null;
const mixHex = (a, b, w) => "#" + [1, 3, 5].map(i => Math.round(parseInt(a.substr(i, 2), 16) * (1 - w) + parseInt(b.substr(i, 2), 16) * w).toString(16).padStart(2, "0")).join("");
// color de acento (el azul/primario del tema) para la barra Liquid Glass nativa: lo que tapa la píldora se tiñe de él
function primaryHex() {
  const e = document.createElement("i"); e.style.color = "var(--primary)"; document.body.appendChild(e);
  const m = (getComputedStyle(e).color.match(/\d+/g) || [0, 87, 74]).slice(0, 3); e.remove();
  return "#" + m.map(x => (+x).toString(16).padStart(2, "0")).join("");
}
function syncGlassTheme() {
  if (!GlassNav || !document.body.classList.contains("glassnav")) return;
  GlassNav.setDark({ dark: document.documentElement.dataset.theme === "dark", accent: primaryHex() }).catch(() => {});
}
async function applyDynamic() { try { await applyDynamicColors(); } finally { syncGlassTheme(); } }
async function applyDynamicColors() {
  const st = document.documentElement.style;
  const meta = () => { const m = document.getElementById("metatheme"); if (m) m.content = getComputedStyle(document.documentElement).getPropertyValue("--surface").trim(); };
  if (!settings.dynamic || !BusAlerts) { DYN_KEYS.forEach(k => st.removeProperty(k)); meta(); return; }
  if (!sysColors) {
    try { const r = await BusAlerts.getSystemColors(); if (!r.supported) { DYN_KEYS.forEach(k => st.removeProperty(k)); meta(); return; } sysColors = r.colors; }
    catch { return; }
  }
  const c = (p, t) => sysColors[`${p}_${t}`] || "#808080";
  const dark = document.documentElement.dataset.theme === "dark";
  const T = dark ? {
    "--primary": c("accent1", 200), "--on-primary": c("accent1", 800), "--primary-container": c("accent1", 700), "--on-primary-container": c("accent1", 100),
    "--secondary": c("accent2", 200), "--secondary-container": c("accent2", 700), "--on-secondary-container": c("accent2", 100),
    "--tertiary": c("accent3", 200), "--tertiary-container": c("accent3", 700), "--on-tertiary-container": c("accent3", 100),
    "--surface": mixHex(c("neutral1", 900), c("neutral1", 1000), .45), "--sc-lowest": mixHex(c("neutral1", 900), c("neutral1", 1000), .75),
    "--sc-low": c("neutral1", 900), "--sc": mixHex(c("neutral1", 900), c("neutral1", 800), .25), "--sc-high": mixHex(c("neutral1", 900), c("neutral1", 800), .55),
    "--sc-highest": mixHex(c("neutral1", 900), c("neutral1", 800), .85), "--on-surface": c("neutral1", 100), "--on-surface-variant": c("neutral2", 200),
    "--outline": c("neutral2", 400), "--outline-variant": c("neutral2", 700), "--inverse-surface": c("neutral1", 100),
    "--inverse-on-surface": c("neutral1", 800), "--inverse-primary": c("accent1", 600),
  } : {
    "--primary": c("accent1", 600), "--on-primary": "#ffffff", "--primary-container": c("accent1", 100), "--on-primary-container": c("accent1", 900),
    "--secondary": c("accent2", 600), "--secondary-container": c("accent2", 100), "--on-secondary-container": c("accent2", 900),
    "--tertiary": c("accent3", 600), "--tertiary-container": c("accent3", 100), "--on-tertiary-container": c("accent3", 900),
    "--surface": c("neutral1", 10), "--sc-lowest": "#ffffff", "--sc-low": mixHex(c("neutral1", 10), c("neutral1", 50), .5),
    "--sc": c("neutral1", 50), "--sc-high": mixHex(c("neutral1", 50), c("neutral1", 100), .5), "--sc-highest": c("neutral1", 100),
    "--on-surface": c("neutral1", 900), "--on-surface-variant": c("neutral2", 700), "--outline": c("neutral2", 500),
    "--outline-variant": c("neutral2", 200), "--inverse-surface": c("neutral1", 800), "--inverse-on-surface": c("neutral1", 50),
    "--inverse-primary": c("accent1", 200),
  };
  for (const [k, v] of Object.entries(T)) st.setProperty(k, v);
  meta();
}
REFRESH_MS = settings.refresh * 1000;
applyMotion();
applyTheme();

/* Si se abrió la app tocando una parada del widget, ir a ella */
function consumeWidgetRoute() {
  if (!BusAlerts) return;
  BusAlerts.consumeRoute().then(r => { if (r && r.route && location.hash !== r.route) location.hash = r.route; }).catch(() => {});
}
// En la app no tiene sentido el menú contextual del navegador (abrir/copiar enlace) al mantener pulsado
if (IN_APP) document.addEventListener("contextmenu", e => { if (!e.target.closest("input,textarea")) e.preventDefault(); });
let useProxy = IN_APP || location.protocol !== "file:";
function proxyUrl(path, body) {
  if (body !== undefined) {
    if (path === "/paradas") return WORKER + (body.nombre ? "/api/paradas/buscar?q=" + encodeURIComponent(body.nombre) : "/api/paradas");
    const m = path.match(/^\/paradas\/(-?[\d.]+)\/(-?[\d.]+)$/);
    return m ? `${WORKER}/api/cerca?lat=${m[1]}&lon=${m[2]}` : null;
  }
  return WORKER + "/api" + path;
}
async function api(path, body) {
  if (useProxy) {
    const u = proxyUrl(path, body);
    if (u) {
      try {
        const r = await fetch(u, { headers: { Accept: "application/json" } });
        if (r.ok && (r.headers.get("content-type") || "").includes("json")) return r.json();
        if (r.status === 404 && (r.headers.get("content-type") || "").includes("json")) throw Object.assign(new Error("Esa parada o línea no existe."), { final: true });
        if (r.status !== 404) throw Object.assign(new Error("El servidor respondió con un error (" + r.status + ")."), { final: true });
        if (!IN_APP) useProxy = false; // no hay Worker delante: usar TUSSA directamente
      } catch (e) { if (e.final) throw e; if (!IN_APP) useProxy = false; } // en la app, solo esta vez
    }
  }
  const opt = body === undefined ? {} : { method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) };
  let r;
  try { r = await fetch(API + path, opt); } catch { throw new Error("No se pudo conectar con el servidor de TUSSA. Revisa tu conexión."); }
  if (!r.ok) throw new Error(r.status === 500 ? "Esa parada o línea no existe." : "El servidor respondió con un error (" + r.status + ").");
  const t = await r.text();
  return t ? JSON.parse(t) : null;
}
const getLineas = async () => lineasCache ||= await api("/lineas");
async function getAllStops() {
  if (allStops) return allStops;
  try { const c = JSON.parse(localStorage.getItem(SK("allStops")) || "null"); if (c && Date.now() - c.t < 864e5) return allStops = c.d; } catch {}
  const d = await api("/paradas", { nombre: "" });
  allStops = d.filter(p => p.coordenadas).map(p => ({ id: p.id, codigo: p.codigo, nombre: p.nombre, zona: p.zona,
    lat: p.coordenadas.latitud, lon: p.coordenadas.longitud, lineas: (p.lineas || []).map(l => ({ sinoptico: l.sinoptico, estilo: l.estilo })) }));
  try { localStorage.setItem(SK("allStops"), JSON.stringify({ t: Date.now(), d: allStops })); } catch {}
  return allStops;
}

function cleanHtml(html) {
  const doc = new DOMParser().parseFromString(html || "", "text/html");
  const ok = new Set(["P","BR","B","STRONG","U","I","EM","UL","OL","LI","SPAN","DIV"]);
  (function walk(n) { [...n.children].forEach(el => { walk(el);
    if (!ok.has(el.tagName)) el.replaceWith(...el.childNodes); else [...el.attributes].forEach(a => el.removeAttribute(a.name)); }); })(doc.body);
  return doc.body.innerHTML.replace(/(<p>\s*(<br>)?\s*<\/p>\s*)+/g, "").trim();
}

const favs = {
  all: () => JSON.parse(localStorage.getItem(SK("favParadas")) || "[]"),
  has: id => favs.all().some(f => f.id == id),
  toggle(p) {
    let a = favs.all(); const had = favs.has(p.id);
    a = had ? a.filter(f => f.id != p.id) : [...a, { id: p.id, nombre: p.nombre }];
    localStorage.setItem(SK("favParadas"), JSON.stringify(a));
    syncWidget(); syncWatch().catch(() => {});
    navigator.vibrate?.(had ? 8 : [8, 40, 12]);
    snack(had ? "Quitada de favoritas" : "Guardada en favoritas", had ? "star" : "kid_star");
    return !had;
  }
};

let snackT;
function snack(msg, icon = "check_circle") {
  const s = document.getElementById("snack");
  s.querySelector(".ms").textContent = icon;
  document.getElementById("snacktxt").textContent = msg;
  s.classList.add("show"); clearTimeout(snackT); snackT = setTimeout(() => s.classList.remove("show"), 2400);
}

/* ripple en cualquier elemento .rip, .btn, .item, .favcard… */
document.addEventListener("pointerdown", e => {
  const el = e.target.closest(".rip,.btn,a.item,.favcard,.sug,.mchip,.sfab,.zoomgrp button,.seg button,.hero");
  if (!el || reduced) return;
  el.classList.add("rip");
  const r = el.getBoundingClientRect(), size = Math.hypot(r.width, r.height) * 2;
  const s = document.createElement("span");
  s.className = "ripple";
  s.style.cssText = `width:${size}px;height:${size}px;left:${e.clientX - r.left - size / 2}px;top:${e.clientY - r.top - size / 2}px`;
  el.appendChild(s); setTimeout(() => s.remove(), 700);
}, { passive: true });

/* =====================================================================
   piezas de UI
   ===================================================================== */
const loader = () => `<div class="loader-wrap"><div class="loader" role="progressbar" aria-label="Cargando"><i></i></div></div>`;
const state = (icon, msg, err) => `<div class="state${err ? " err" : ""}"><div class="shapebox"><span class="ms">${icon}</span></div><p class="title-m">${msg}</p></div>`;
const head = (title, sub, extra = "") => `<div class="page-head"><div style="flex:1;min-width:0"><h1 class="headline">${title}</h1>${sub ? `<div class="body-m">${sub}</div>` : ""}</div>${extra}</div>`;
const group = (items, emptyIcon, emptyMsg) => items.length ? `<div class="group">${items.map((h, i) => h.replace(/^(\s*<\w+)/, `$1 style="--i:${Math.min(i, 12)}"`)).join("")}</div>` : state(emptyIcon, emptyMsg);
const refreshBtn = () => `<button class="iconbtn" id="refresh" title="Actualizar ahora"><span class="ms">refresh</span></button>`;
const wavy = () => `<div class="wavy" id="wavy"><div class="wv-a">${WAVE}</div><div class="wv-t"></div><div class="wv-dot"></div></div>
  <div class="wv-label"><span>Actualizado <b id="upd"></b></span><span>Tiempo real</span></div>`;

const paradaItem = p => `
  <a class="item" href="#/parada/${p.id}">
    <span class="lead"><span class="ms">signpost</span></span>
    <div class="txt">
      <div class="title-m">${esc(p.nombre)}</div>
      <div class="body-m">Parada ${esc(p.codigo ?? p.id)}${p.zona ? " · " + esc(p.zona) : ""}</div>
      ${(p.lineas || []).length ? `<div class="chips">${p.lineas.map(l => badge(l)).join("")}</div>` : ""}
    </div>
    ${p.distancia != null ? `<span class="dist">${Math.round(p.distancia)} m</span>` : ""}
  </a>`;

function render(html, animate = true) {
  const go = () => { $view.innerHTML = html; if (animate) { $view.classList.remove("enter"); void $view.offsetWidth; $view.classList.add("enter"); } };
  if (animate && document.startViewTransition && !reduced && !document.hidden) {
    const t = document.startViewTransition(go);
    t.ready.catch(() => {}); t.finished.catch(() => {});
    return t.updateCallbackDone.catch(go);
  }
  go(); return Promise.resolve();
}
/* esqueletos con la forma de cada pantalla (se ven antes que un indicador en el centro) */
const SKEL = {
  fav: () => `<div class="sk sk-card"></div>`.repeat(3),
  stop: () => `<div class="sk sk-hero"></div><div style="margin-top:28px">${`<div class="sk sk-row"></div>`.repeat(3)}</div>`,
  grid: () => `<div class="sk-grid">${`<div class="sk"></div>`.repeat(12)}</div>`,
  list: () => `<div>${`<div class="sk sk-row"></div>`.repeat(6)}</div>`,
};
const showLoading = (kind = "list") => {
  $view.classList.remove("enter");
  $view.innerHTML = `<div class="skel" aria-busy="true" aria-label="Cargando"><div class="sk sk-title"></div><div class="sk sk-sub"></div>${(SKEL[kind] || SKEL.list)()}</div>`;
};
const showError = e => render(state("cloud_off", esc(e.message || e), true));

function startRefresh(load) {
  const bar = () => { const w = document.getElementById("wavy"); if (w) { w.classList.remove("run"); void w.offsetWidth; w.style.setProperty("--dur", REFRESH_MS + "ms"); w.classList.add("run"); }
    const u = document.getElementById("upd"); if (u) u.textContent = hhmm(); };
  const run = async () => { const b = document.getElementById("refresh"); b?.classList.remove("spin"); void b?.offsetWidth; b?.classList.add("spin");
    try { await load(false); bar(); } catch {} };
  bar();
  timer = setInterval(run, REFRESH_MS);
  manualRefresh = () => { clearInterval(timer); const p = run(); timer = setInterval(run, REFRESH_MS); return p; };
}
document.addEventListener("click", e => { if (e.target.closest("#refresh") && manualRefresh) manualRefresh(); });

/* números que ruedan */
function num(key, value) {
  const changed = prevMins[key] !== undefined && prevMins[key] !== value;
  prevMins[key] = value;
  return `<span class="num${changed ? " roll" : ""}">${value}</span>`;
}

/* =====================================================================
   vistas
   ===================================================================== */
async function vInicio() {
  $fab.innerHTML = `<a class="fab" href="#/cerca"><span class="ms">near_me</span><span class="lbl">Cerca de mí</span></a>`;
  const fs = favs.all();
  if (!fs.length) {
    return render(head("Favoritas", "Tus paradas, siempre a mano") +
      state("kid_star", "Guarda tus paradas habituales y verás aquí sus próximos buses de un vistazo.") +
      `<div class="btngroup" style="justify-content:center"><a class="btn filled" href="#/mapa"><span class="ms">map</span>Abrir mapa</a><a class="btn tonal" href="#/lineas"><span class="ms">directions_bus</span>Ver líneas</a></div>`);
  }
  const tok = routeToken;
  const load = async (anim = true) => {
    // "gone": la parada ya no existe (p. ej. tras el cambio de red a Stela); null: fallo de red
    const res = await Promise.all(fs.map(f => api("/paradas/" + f.id).catch(e => /no existe/.test(e && e.message) ? "gone" : null)));
    if (tok !== routeToken) return;
    const cards = res.map((p, i) => {
      const f = fs[i];
      if (p === "gone") return `<a class="favcard gone" href="#/parada/${f.id}">
        <div class="top"><span class="star"><span class="ms">location_off</span></span><div style="flex:1;min-width:0"><div class="title-m">${esc(f.nombre)}</div><div class="body-m">Parada ${esc(f.id)}</div></div></div>
        <div class="pills"><span class="body-m">Esta parada ya no existe en la red. Ábrela para quitarla de favoritas y busca la nueva en el mapa.</span></div></a>`;
      const next = p ? [...(p.lineas || [])].sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso) : [];
      return `<a class="favcard" href="#/parada/${f.id}">
        <div class="top"><span class="star"><span class="ms fill">star</span></span><div style="flex:1;min-width:0"><div class="title-m">${esc(f.nombre)}</div><div class="body-m">Parada ${esc(f.id)}</div></div><span class="ms" style="color:var(--on-surface-variant)">chevron_right</span></div>
        <div class="pills">${p ? (next.length ? next.map((l, j) => `<span class="pill" style="--i:${anim ? j : 0};${anim ? "" : "animation:none"}">${badge(l)}${l.minutosProximoPaso <= 0 ? "Ya" : num(f.id + "-" + l.id, l.minutosProximoPaso) + " min"}</span>`).join("")
          : `<span class="body-m">Sin buses próximos</span>`) : `<span class="body-m">Sin datos</span>`}</div></a>`;
    }).join("");
    if (anim) await render(head("Favoritas", "Próximos buses en tus paradas", refreshBtn()) + wavy() + `<div id="favs">${cards}</div>`);
    else document.getElementById("favs").innerHTML = cards;
    refreshAlertsSlot();
  };
  showLoading("fav");
  await load();
  startRefresh(load);
}

async function vParada(id, lineaFiltro) {
  showLoading("stop");
  const tok = routeToken;
  const load = async (anim = true) => {
    let p;
    try { p = await api("/paradas/" + id); }
    catch (e) {
      // favorita que ya no existe (cambio de red): ofrecer quitarla en vez de un error sin salida
      if (!/no existe/.test(e && e.message) || !favs.has(id) || !anim) throw e;
      if (tok !== routeToken) return;
      const f = favs.all().find(x => x.id == id);
      await render(head(esc(f ? f.nombre : "Parada " + id), "Parada " + esc(id)) +
        state("location_off", "Esta parada ya no existe en la red de buses. Puede que haya cambiado con la nueva red Stela.", true) +
        `<div class="btngroup" style="justify-content:center"><button class="btn filled" id="favgone"><span class="ms">delete</span>Quitar de favoritas</button><a class="btn tonal" href="#/mapa"><span class="ms">map</span>Buscar en el mapa</a></div>`);
      document.getElementById("favgone").onclick = () => { favs.toggle({ id: f ? f.id : id }); location.hash = "#/"; };
      return "gone";
    }
    if (tok !== routeToken) return;
    const ls = [...(p.lineas || [])].filter(l => !lineaFiltro || l.id == lineaFiltro).sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso);
    const fav = favs.has(p.id);
    const [first, ...rest] = ls;
    const mins = (l, k) => l.minutosProximoPaso <= 0 ? "Ya" : num(k, l.minutosProximoPaso);
    const x = first ? Math.max(0, Math.min(1, 1 - first.minutosProximoPaso / 20)) : 0;
    const hero = first ? `
      <a class="hero" href="#/linea/${first.id}" style="${lineVars(first)}">
        <span class="blob"></span><span class="blob b2"></span>
        ${badge(first, "l")}
        <div style="min-width:0"><div class="live"><i></i>${first.minutosProximoPaso <= 2 ? "Llegando" : "Próximo bus"}</div>
          <div class="sub">Paso a las ${esc((first.proximoPaso || "").slice(11))}</div></div>
        <div class="mins"><span class="display">${mins(first, "h" + first.id)}</span><span class="unit">${first.minutosProximoPaso <= 0 ? "" : "min"}</span></div>
        <div class="dest">${esc(first.nombre)}</div>
        <div class="bustrack"><div class="road">${WAVE}</div><span class="bus" style="--x:${x}"><span class="ms fill" style="font-size:22px">directions_bus</span></span><span class="ms fill stop">location_on</span></div>
      </a><div class="herobtns">${first.minutosProximoPaso > 0 ? `<a class="btn tonal" href="#/mapa/bus/${p.id}/${first.id}"><span class="ms">share_location</span>Ver dónde va</a>` : ""}${BusAlerts && first.minutosProximoPaso > 1 ? `<button class="btn tonal alertbtn" data-alert="${first.id}"><span class="ms">notifications</span>Avisarme</button>` : ""}</div>`
      : state("bedtime", "Ahora mismo no hay buses previstos en esta parada.");
    const after = rest.length ? `<div class="overline"><span class="ms" style="font-size:20px">schedule</span>Después</div>` + group(rest.map(l => `
        <a class="item" href="#/linea/${l.id}">${badge(l, "m")}
          <div class="txt"><div class="title-m">${esc(l.nombre)}</div><div class="body-m">A las ${esc((l.proximoPaso || "").slice(11))}</div></div>
          ${BusAlerts && l.minutosProximoPaso > 1 ? `<button class="iconbtn bellbtn" data-alert="${l.id}" title="Avisarme" aria-label="Avisarme del ${esc(l.sinoptico)}"><span class="ms">notifications</span></button>` : ""}
          <div class="trail"><b>${mins(l, "r" + l.id)}</b><span>${l.minutosProximoPaso <= 0 ? "llegando" : "min"}</span></div></a>`)) : "";
    currentStop = p;
    if (!anim) {
      // refresco: solo actualizar la zona de tiempos, sin animar toda la vista
      const box = document.getElementById("times"); if (box) box.innerHTML = hero + after;
      refreshAlertsSlot();
      return;
    }
    await render(`
      ${head(esc(p.nombre), `Parada ${esc(p.codigo)}${p.zona ? " · " + esc(p.zona) : ""}`, refreshBtn())}
      ${wavy()}
      <div class="btngroup">
        <button class="btn toggle tonal${fav ? " on" : ""}" id="fav"><span class="ms">star</span><span>${fav ? "Guardada" : "Guardar"}</span></button>
        <a class="btn tonal" href="#/mapa/parada/${p.id}"><span class="ms">map</span>Mapa</a>
        ${p.coordenadas ? `<a class="btn outlined" href="#/mapa/ir/${p.id}"><span class="ms">directions_walk</span>Ir</a>` : ""}
      </div>
      <div id="alertslot"></div>
      <div id="times">${hero}${after}</div>`);
    refreshAlertsSlot();
    document.getElementById("fav").onclick = e => {
      const on = favs.toggle(p); const b = e.currentTarget;
      b.classList.toggle("on", on); b.lastElementChild.textContent = on ? "Guardada" : "Guardar";
    };
  };
  try { if (await load() !== "gone") startRefresh(load); }
  catch (e) { showError(new Error(`Parada ${id}: ${e.message}`)); }
}

function vCerca(lat, lon) {
  if (lat != null) return vCercaList(+lat, +lon, false);
  render(head("Cerca de ti", "Buscando tu ubicación…") + loader(), false);
  if (!navigator.geolocation) return showError(new Error("Tu navegador no permite la geolocalización."));
  const tok = routeToken;
  navigator.geolocation.getCurrentPosition(
    pos => { if (tok === routeToken) vCercaList(pos.coords.latitude, pos.coords.longitude, true).catch(showError); },
    () => { if (tok === routeToken) render(head("Cerca de ti") + state("location_off", "No se pudo obtener tu ubicación. Permite el acceso o busca la parada por nombre.", true)); },
    { enableHighAccuracy: true, timeout: 12000 });
}
async function vCercaList(lat, lon, mine) {
  const tok = routeToken;
  showLoading();
  const ps = (await api(`/paradas/${lat}/${lon}`, {})).slice(0, 15);
  if (tok !== routeToken) return;
  render(head("Cerca", mine ? "Las paradas más próximas a ti" : "Alrededor de la parada seleccionada") +
    `<div class="btngroup"><a class="btn tonal" href="#/mapa/@${lat}/${lon}"><span class="ms">map</span>Ver en el mapa</a></div>` +
    group(ps.map(paradaItem), "explore_off", "No hay paradas cerca."));
}

async function vBuscar(q) {
  q = q.trim();
  if (/^\d+$/.test(q)) { location.replace("#/parada/" + q); return; }
  const tok = routeToken;
  showLoading();
  let ps;
  try { const all = await getAllStops(); const n = norm(q); ps = all.filter(p => norm(p.nombre).includes(n) || norm(p.zona).includes(n)); }
  catch { ps = await api("/paradas", { nombre: q }); }
  if (tok !== routeToken) return;
  render(head(`“${esc(q)}”`, `${ps.length} parada${ps.length === 1 ? "" : "s"}`) + group(ps.slice(0, 80).map(paradaItem), "search_off", "No hay ninguna parada con ese nombre. Prueba con otra palabra."));
}

/* =====================================================================
   Interurbano (Xunta · Transporte Público de Galicia): De… a…, y salidas desde una parada.
   Solo horarios programados (la Xunta no publica el tiempo real sin clave).
   ===================================================================== */
const XUNTA = () => `${ORIGIN}/xunta/api`;
async function xapi(path) {
  let r;
  try { r = await fetch(XUNTA() + path, { headers: { Accept: "application/json" } }); } catch { throw new Error("No se pudo conectar. Revisa tu conexión."); }
  if (!r.ok) throw new Error(r.status === 502 ? "El servidor de la Xunta no responde ahora mismo." : "Error al consultar los horarios (" + r.status + ").");
  return r.json();
}
const ymd = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const hm2min = t => { const [h, m] = String(t || "0:0").split(":").map(Number); return h * 60 + m; };
const durTxt = (a, b) => { let d = hm2min(b) - hm2min(a); if (d < 0) d += 1440; return d >= 60 ? `${Math.floor(d / 60)} h${d % 60 ? " " + (d % 60) + " min" : ""}` : `${d} min`; };
const placeName = s => String(s || "").replace(/\s*\(([^)]*)\)\s*$/, (m, c) => "").toLowerCase().replace(/(^|[\s\-(\/.])(\p{L})/gu, (_, a, b) => a + b.toUpperCase()).replace(/\b(De|Da|Do|Das|Dos|E|A|O)\b(?!\.)/g, w => w.toLowerCase()).replace(/^\p{L}/u, c => c.toUpperCase());
const placeTown = s => { const m = /\(([^)]*)\)\s*$/.exec(s || ""); return m ? placeName(m[1]) : ""; };
const xRecent = { all: () => { try { return JSON.parse(localStorage.getItem("xuntaRecientes") || "[]"); } catch { return []; } },
  add(o, d) { const k = `${o.tipo}${o.id}-${d.tipo}${d.id}`; const a = [{ o, d }, ...xRecent.all().filter(x => `${x.o.tipo}${x.o.id}-${x.d.tipo}${x.d.id}` !== k)].slice(0, 6); localStorage.setItem("xuntaRecientes", JSON.stringify(a)); } };
let xPlan = (() => { try { return JSON.parse(localStorage.getItem("xuntaPlan") || "null"); } catch { return null; } })() || { o: null, d: null, dia: 0 };
const saveXPlan = () => localStorage.setItem("xuntaPlan", JSON.stringify(xPlan));

async function vInterurbano(sub, a) {
  if (sub === "viaje") return vXViaje();
  if (sub === "salidas" && a) return vXSalidas(a);
  const field = (k, label, icon) => `<div class="xfield" data-k="${k}"><span class="ms">${icon}</span>
      <input type="text" placeholder="${label}" autocomplete="off" value="${xPlan[k] ? esc(placeName(xPlan[k].nombre)) : ""}" aria-label="${label}">
      <div class="xsug" hidden></div></div>`;
  const days = [["Hoy", 0], ["Mañana", 1], [new Date(Date.now() + 2 * 864e5).toLocaleDateString("es", { weekday: "long" }), 2]];
  const rec = xRecent.all();
  await render(head("Interurbano", "Autobuses de la Xunta entre concellos de Galicia") + `
    <div class="xplan">
      ${field("o", "Desde (concello o parada)", "trip_origin")}
      <button class="iconbtn xswap" id="xswap" title="Intercambiar" aria-label="Intercambiar origen y destino"><span class="ms">swap_vert</span></button>
      ${field("d", "Hasta (concello o parada)", "location_on")}
      <div class="choices xdays">${days.map(([l, n]) => `<button class="choice${xPlan.dia === n ? " on" : ""}" data-dia="${n}">${l[0].toUpperCase() + l.slice(1)}</button>`).join("")}</div>
      <button class="btn filled xgo" id="xgo"><span class="ms">search</span>Buscar buses</button>
    </div>
    ${rec.length ? `<div class="overline"><span class="ms" style="font-size:20px">history</span>Búsquedas recientes</div>
      ${group(rec.map((r, i) => `<button class="item" data-rec="${i}"><span class="lead"><span class="ms">route</span></span><div class="txt">
        <div class="title-m">${esc(placeName(r.o.nombre))} → ${esc(placeName(r.d.nombre))}</div><div class="body-m">${r.o.tipo === "municipality" ? "Concello" : "Parada"} → ${r.d.tipo === "municipality" ? "concello" : "parada"}</div></div>
        <span class="ms" style="color:var(--on-surface-variant)">chevron_right</span></button>`))}` : ""}
    <p class="body-m tip"><span class="ms" style="font-size:18px;vertical-align:-4px">info</span> Horarios oficiales de la Xunta (Transporte Público de Galicia). Son horarios programados: la Xunta no publica el tiempo real de forma abierta.</p>`);
  const v = $view;
  v.querySelectorAll(".xfield").forEach(f => {
    const k = f.dataset.k, inp = f.querySelector("input"), box = f.querySelector(".xsug");
    let t = null, seq = 0;
    inp.addEventListener("input", () => {
      xPlan[k] = null; clearTimeout(t);
      const q = inp.value.trim();
      if (q.length < 2) { box.hidden = true; return; }
      t = setTimeout(async () => {
        const my = ++seq;
        let res = [];
        try { res = await xapi("/buscar?q=" + encodeURIComponent(q)); } catch (e) { box.innerHTML = `<div class="sug">${esc(e.message)}</div>`; box.hidden = false; return; }
        if (my !== seq) return;
        box.innerHTML = res.length ? res.slice(0, 10).map((r, i) => `<button class="sug" data-i="${i}"><span class="ms">${r.tipo === "municipality" ? "location_city" : "signpost"}</span>
            <span class="t"><b>${esc(placeName(r.nombre))}</b><small>${r.tipo === "municipality" ? "Concello · todas sus paradas" : esc(placeTown(r.nombre))}</small></span></button>`).join("")
          : `<div class="sug">Sin resultados</div>`;
        box.hidden = false;
        box.onclick = e => { const b = e.target.closest("[data-i]"); if (!b) return; const r = res[+b.dataset.i];
          xPlan[k] = r; saveXPlan(); inp.value = placeName(r.nombre); box.hidden = true; navigator.vibrate?.(6);
          if (k === "o") v.querySelector('.xfield[data-k="d"] input').focus(); };
      }, 250);
    });
    inp.addEventListener("blur", () => setTimeout(() => box.hidden = true, 200));
  });
  document.getElementById("xswap").onclick = () => { [xPlan.o, xPlan.d] = [xPlan.d, xPlan.o]; saveXPlan(); navigator.vibrate?.(6); route(); };
  v.querySelector(".xdays").onclick = e => { const b = e.target.closest("[data-dia]"); if (!b) return; xPlan.dia = +b.dataset.dia; saveXPlan();
    v.querySelectorAll(".xdays .choice").forEach(x => x.classList.toggle("on", x === b)); navigator.vibrate?.(6); };
  document.getElementById("xgo").onclick = () => {
    if (!xPlan.o || !xPlan.d) { snack("Elige origen y destino de la lista", "edit_location"); return; }
    xRecent.add(xPlan.o, xPlan.d); location.hash = "#/interurbano/viaje";
  };
  v.querySelectorAll("[data-rec]").forEach(b => b.onclick = () => { const r = rec[+b.dataset.rec]; xPlan.o = r.o; xPlan.d = r.d; saveXPlan(); xRecent.add(r.o, r.d); location.hash = "#/interurbano/viaje"; });
}

async function vXViaje() {
  const tok = routeToken;
  if (!xPlan.o || !xPlan.d) { location.hash = "#/interurbano"; return; }
  showLoading("list");
  const day = new Date(Date.now() + xPlan.dia * 864e5), f = ymd(day);
  const res = await xapi(`/viajes?o=${xPlan.o.id}&ot=${xPlan.o.tipo}&d=${xPlan.d.id}&dt=${xPlan.d.tipo}&fecha=${f}`);
  if (tok !== routeToken) return;
  const now = new Date(), nowMin = now.getHours() * 60 + now.getMinutes();
  const past = r => xPlan.dia === 0 && hm2min(r.sale) < nowMin;
  const next = res.findIndex(r => !past(r));
  const dayTxt = xPlan.dia === 0 ? "hoy" : xPlan.dia === 1 ? "mañana" : day.toLocaleDateString("es", { weekday: "long", day: "numeric", month: "long" });
  await render(head(`${esc(placeName(xPlan.o.nombre))} → ${esc(placeName(xPlan.d.nombre))}`, `${res.length} bus${res.length === 1 ? "" : "es"} ${dayTxt}`,
      `<a class="iconbtn" href="#/interurbano" title="Cambiar búsqueda"><span class="ms">edit</span></a>`) +
    (res.length ? `<div class="group xres">${res.map((r, i) => `<div class="item xtrip${past(r) ? " past" : ""}${i === next ? " next" : ""}" style="--i:${Math.min(i, 12)}" id="${i === next ? "xnext" : ""}">
        <div class="xt"><b>${esc(r.sale)}</b><span class="ms">arrow_forward</span><b>${esc(r.llega || "")}</b><small>${r.llega ? durTxt(r.sale, r.llega) : ""}</small></div>
        <div class="title-m">${esc(r.linea)}</div>
        <div class="body-m">${esc(r.desde)} → ${esc(r.hasta)} · ${esc(r.operador)}</div>
        <div class="xtags">${r.frecuencia ? `<span>${esc(r.frecuencia)}</span>` : ""}${r.demanda ? `<span class="warn">Parada a demanda</span>` : ""}${r.escolar ? `<span>Transporte escolar</span>` : ""}${i === next ? `<span class="nx">Próximo</span>` : ""}</div>
        ${r.avisos ? `<div class="body-m xwarn"><span class="ms" style="font-size:16px;vertical-align:-3px">warning</span> ${esc(typeof r.avisos === "string" ? r.avisos : JSON.stringify(r.avisos))}</div>` : ""}
        ${r.desdeId ? `<a class="btn tonal sm" href="#/interurbano/salidas/${r.desdeId}"><span class="ms">departure_board</span>Salidas desde ${esc(r.desde)}</a>` : ""}
      </div>`).join("")}</div>`
      : state("event_busy", `No hay buses ${dayTxt} entre estos sitios. Prueba con otro día o con el concello en vez de la parada.`)));
  const n = document.getElementById("xnext"); if (n && next > 1) setTimeout(() => n.scrollIntoView({ behavior: reduced ? "auto" : "smooth", block: "center" }), 350);
}

async function vXSalidas(id) {
  const tok = routeToken;
  showLoading("list");
  const now = new Date();
  const load = async () => {
    const r = await xapi(`/salidas?parada=${encodeURIComponent(id)}&fecha=${ymd(now)}&desde=${String(now.getHours()).padStart(2, "0")}:${String(now.getMinutes()).padStart(2, "0")}`);
    if (tok !== routeToken) return;
    await render(head(esc(placeName(r.parada || "Parada")), `Próximas salidas de autobuses interurbanos${placeTown(r.parada) ? " · " + esc(placeTown(r.parada)) : ""}`) +
      group((r.resultados || []).map(x => `<div class="item xtrip"><div class="xt"><b>${esc(x.hora)}</b><span class="ms">arrow_forward</span><b>${esc(x.destino)}</b>${x.llega ? `<small>llega ${esc(x.llega)}</small>` : ""}</div>
        <div class="title-m">${esc(x.linea)}</div><div class="body-m">${esc(x.operador)}${x.destinoConcello ? " · " + esc(x.destinoConcello) : ""}</div>
        <div class="xtags">${x.frecuencia ? `<span>${esc(x.frecuencia)}</span>` : ""}${x.demanda ? `<span class="warn">Parada a demanda</span>` : ""}${x.escolar ? `<span>Transporte escolar</span>` : ""}</div></div>`),
        "departure_board", "No quedan salidas hoy desde esta parada."));
  };
  await load();
}

async function vLineas() {
  const tok = routeToken;
  showLoading("grid");
  const ls = await getLineas();
  if (tok !== routeToken) return;
  render(head("Líneas", `${ls.length} líneas urbanas · toca una para ver su recorrido`) +
    `<a class="intercard" href="#/interurbano"><span class="ic"><span class="ms">airport_shuttle</span></span>
       <span class="t"><b>Autobuses interurbanos</b><small>Entre concellos de toda Galicia · Xunta</small></span><span class="ms">chevron_right</span></a>
     <div class="shapes">${ls.map((l, i) => `<a class="shape" href="#/linea/${l.id}" style="${lineVars(l)};--i:${i};--s:var(--shape-${TILE_SHAPES[i % TILE_SHAPES.length]})" title="${esc(l.nombre)}">${esc(l.sinoptico)}</a>`).join("")}</div>
     <div class="overline"><span class="ms" style="font-size:20px">list</span>Todas las líneas</div>` +
    group(ls.map(l => `<a class="item" href="#/linea/${l.id}">${badge(l, "m")}<div class="txt"><div class="title-m">${esc(l.nombre)}</div>
       <div class="body-m">${esc(l.empresa || "")}${l.incidencias ? ` · <span style="color:var(--error);font-weight:700">${l.incidencias} aviso${l.incidencias > 1 ? "s" : ""}</span>` : ""}</div></div>
       <span class="ms" style="color:var(--on-surface-variant)">chevron_right</span></a>`)));
}

async function vLinea(id) {
  const tok = routeToken;
  showLoading();
  const [l, tr] = await Promise.all([api(`/lineas/${id}?lang=${settings.lang}`), api(`/lineas/${id}/trayectos`).catch(() => [])]);
  if (tok !== routeToken) return;
  const info = cleanHtml(l.informacion);
  await render(`
    <div class="linehead" style="${lineVars(l)}"><span class="blob"></span>${badge(l, "l")}<div style="min-width:0"><div class="label-m" style="color:var(--on-surface-variant)">LÍNEA ${esc(l.sinoptico)}</div><h1 class="title-l">${esc(l.nombre)}</h1></div></div>
    <div class="btngroup"><a class="btn filled" href="#/mapa/linea/${encodeURIComponent(l.sinoptico)}"><span class="ms">map</span>Ver en el mapa</a></div>
    ${tr.length ? `<div class="overline"><span class="ms" style="font-size:20px">route</span>Recorrido</div><div class="seg" id="tr">${tr.map((t, i) => `<button class="${i ? "" : "on"}" data-t="${t.id}">${esc(t.nombre)}${t.sentido ? " · " + esc(t.sentido.toLowerCase()) : ""}</button>`).join("")}</div><div id="trp"></div>` : ""}
    <div class="overline"><span class="ms" style="font-size:20px">schedule</span>Horarios e información</div>
    ${info ? `<div class="prose">${info}</div>` : state("schedule", "Sin información de horarios.")}`);
  const loadTr = async tid => {
    document.querySelectorAll("#tr button").forEach(b => b.classList.toggle("on", b.dataset.t == tid));
    const box = document.getElementById("trp");
    box.innerHTML = loader();
    box.dataset.req = tid;
    let ps;
    try { ps = await api(`/trayectos/${tid}/paradas`); }
    catch (e) { if (box.isConnected && box.dataset.req == tid) box.innerHTML = state("cloud_off", esc(e.message), true); return; }
    if (!box.isConnected || box.dataset.req != tid) return;   // se eligió otro trayecto mientras cargaba
    box.innerHTML = group(ps.map(paradaItem), "route", "Sin paradas.");
    box.classList.remove("enter"); void box.offsetWidth; box.classList.add("enter");
  };
  if (tr.length) { document.getElementById("tr").onclick = e => { const b = e.target.closest("[data-t]"); if (b) loadTr(b.dataset.t); }; loadTr(tr[0].id); }
}

async function vAvisos() {
  const tok = routeToken;
  showLoading();
  const [is, sch] = await Promise.all([api(`/incidencias?lang=${settings.lang}`),
    BusAlerts ? BusAlerts.listSchedules().then(r => r.schedules || []).catch(() => []) : []]);
  if (tok !== routeToken) return;
  // avisos programados (solo en la app): "L-V a las 8:10, avísame del L6 en Praza de Galicia"
  const schHtml = !BusAlerts ? "" : `<div class="overline"><span class="ms" style="font-size:20px">event_repeat</span>Tus avisos programados</div>` +
    (sch.length ? `<div class="group">${sch.map(s => { const c = color(s.color); return `
      <div class="item schrow">
        <span class="badge m" style="--c:${c};background:${c};color:${onColor(c)}">${esc(s.line)}</span>
        <div class="txt"><div class="title-m">${esc(s.stopName)}</div>
          <div class="body-m">${daysText(s.days || [])} a las ${fmtHM(s.hour, s.minute)} · ${alertWhat(s)}</div></div>
        <button class="iconbtn" data-del-sch="${esc(s.id)}" title="Borrar aviso programado" aria-label="Borrar aviso programado"><span class="ms">delete</span></button>
      </div>`; }).join("")}</div>`
    : `<p class="body-m tip"><span class="ms" style="font-size:18px;vertical-align:-4px">lightbulb</span> En una parada, pulsa la campana de una línea y activa <b>Repetir cada semana</b>: el aviso se pondrá solo cada día a la hora que elijas.</p>`) +
    `<div class="overline"><span class="ms" style="font-size:20px">construction</span>${esc(cityCfg().incid)}</div>`;
  render(head("Avisos", `${is.length} incidencia${is.length === 1 ? "" : "s"} activa${is.length === 1 ? "" : "s"}`) + schHtml +
    (is.length ? group(is.map((i, n) => `
      <details class="alert">
        <summary><span class="lead"><span class="ms">construction</span></span>
          <div style="flex:1;min-width:0"><div class="title-m">${esc(i.titulo)}</div><div class="body-m">${i.stamp ? new Date(i.stamp).toLocaleDateString("es", { day: "numeric", month: "long", year: "numeric" }) : ""}</div></div>
          <span class="ms chev">expand_more</span></summary>
        <div class="prose">${cleanHtml(i.descripcion)}</div>
      </details>`)) : state("check_circle", "No hay incidencias. Todo funciona con normalidad.")));
}
// borrar un aviso programado (delegado: la lista se vuelve a pintar)
document.addEventListener("click", async e => {
  const b = e.target.closest("[data-del-sch]"); if (!b || !BusAlerts) return;
  b.disabled = true;
  await BusAlerts.cancelSchedule({ id: b.dataset.delSch }).catch(() => {});
  const row = b.closest(".schrow");
  if (row && !reduced) { row.style.transition = "opacity .2s, transform .3s"; row.style.opacity = "0"; row.style.transform = "translateX(40px)"; await new Promise(r => setTimeout(r, 220)); }
  snack("Aviso programado borrado", "event_busy");
  if (location.hash === "#/avisos") route();
});

/* =====================================================================
   mapa (Leaflet + OpenStreetMap)
   ===================================================================== */
let leafletP = null;
function loadLeaflet() {
  return leafletP ||= new Promise((res, rej) => {
    const css = document.createElement("link");
    css.rel = "stylesheet"; css.href = "https://unpkg.com/leaflet@1.9.4/dist/leaflet.css";
    css.integrity = "sha256-p4NxAoJBhIIN+hmNHrzRCf9tD/miZyoHS5obTRR9BMY="; css.crossOrigin = "";
    document.head.appendChild(css);
    const js = document.createElement("script");
    js.src = "https://unpkg.com/leaflet@1.9.4/dist/leaflet.js";
    js.integrity = "sha256-20nQCchB9co0qIjJZRGuk2/Z9VM+kNiyxNV1lvTlZBo="; js.crossOrigin = "";
    js.onload = () => res(window.L); js.onerror = () => { leafletP = null; rej(new Error("No se pudo cargar el mapa.")); };
    document.head.appendChild(js);
  });
}

async function vMapa(mode, a, b) {
  document.body.classList.add("mapmode");
  const tok = routeToken;
  $view.classList.remove("enter");
  $view.innerHTML = `<div class="mapwrap"><div id="map"></div>
    <div class="mapchips" id="mapchips"></div>
    <div class="mapfabs">
      <div class="zoomgrp"><button id="zin" title="Acercar"><span class="ms">add</span></button><button id="zout" title="Alejar"><span class="ms">remove</span></button></div>
      <button class="sfab big" id="mylocate" title="Mi ubicación"><span class="ms">my_location</span></button>
    </div>
    <div class="mapcount" id="mapcount"></div>
    <div class="maploading" id="maploading">${loader()}</div></div>`;
  let L, stops;
  try { [L, stops] = await Promise.all([loadLeaflet(), getAllStops()]); }
  catch (e) { if (tok === routeToken) document.getElementById("maploading").innerHTML = state("map", esc(e.message), true); return; }
  if (tok !== routeToken) return;

  const cs = getComputedStyle(document.documentElement);
  const C = { primary: cs.getPropertyValue("--primary").trim(), surface: cs.getPropertyValue("--surface").trim(), dim: cs.getPropertyValue("--outline").trim() };
  map = L.map("map", { zoomControl: false, preferCanvas: true, attributionControl: true }).setView(cityCfg().center, 14);
  L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", { maxZoom: 19, attribution: '© <a href="https://www.openstreetmap.org/copyright" target="_blank" rel="noopener">OpenStreetMap</a>' }).addTo(map);
  setTimeout(() => document.getElementById("maploading")?.classList.add("gone"), 150);

  const lineas = await getLineas().catch(() => []);
  if (tok !== routeToken) return;   // ya se salió (o se volvió a entrar) mientras cargaban las líneas
  const lineColor = Object.fromEntries(lineas.map(l => [l.sinoptico, color(l.estilo)]));
  let filter = mode === "linea" ? a : null, selected = null, pin = null, meMarker = null;
  const radius = () => { const z = map.getZoom(); return z >= 17 ? 9 : z >= 16 ? 7 : z >= 15 ? 5.5 : z >= 14 ? 4.5 : 3.5; };

  const markers = stops.map(s => {
    const m = L.circleMarker([s.lat, s.lon], { radius: radius(), weight: 2, color: C.surface, fillColor: C.primary, fillOpacity: 1, bubblingMouseEvents: false });
    m.on("click", () => select(s, true));
    m.stop = s; m.addTo(map); return m;
  });

  function applyFilter(fit) {
    const r = radius(); let n = 0; const pts = [];
    markers.forEach(m => {
      const has = !filter || m.stop.lineas.some(l => l.sinoptico === filter);
      if (has) { n++; pts.push([m.stop.lat, m.stop.lon]); }
      m.setStyle({ radius: has ? r : Math.max(2.5, r * .5), fillColor: filter ? (has ? lineColor[filter] || C.primary : C.dim) : C.primary, fillOpacity: has ? 1 : .35, weight: has ? 2 : 0 });
      if (has && filter) m.bringToFront();
    });
    document.getElementById("mapcount").textContent = filter ? `${filter} · ${n} paradas` : `${n} paradas`;
    document.querySelectorAll(".mchip").forEach(c => {
      const on = (c.dataset.l || null) === filter; c.classList.toggle("on", on);
      if (on && fit) c.scrollIntoView({ behavior: reduced ? "auto" : "smooth", inline: "center", block: "nearest" });
    });
    if (fit && pts.length) map.flyToBounds(pts, { padding: [40, 40], duration: .8, maxZoom: 16 });
  }

  document.getElementById("mapchips").innerHTML =
    `<button class="mchip all" style="--i:0" data-l="">Todas</button>` +
    lineas.map((l, i) => `<button class="mchip" style="--i:${i + 1}" data-l="${esc(l.sinoptico)}">${badge(l)}${esc(l.sinoptico)}</button>`).join("");
  document.getElementById("mapchips").onclick = e => {
    const c = e.target.closest(".mchip"); if (!c) return;
    filter = c.dataset.l || null; applyFilter(true);
    history.replaceState(null, "", filter ? "#/mapa/linea/" + encodeURIComponent(filter) : "#/mapa");
  };
  map.on("zoomend", () => applyFilter(false));
  map.on("click", closeSheet);
  document.getElementById("zin").onclick = () => map.zoomIn();
  document.getElementById("zout").onclick = () => map.zoomOut();
  document.getElementById("mylocate").onclick = () => {
    if (!navigator.geolocation) return snack("Tu navegador no permite la geolocalización", "location_off");
    snack("Buscando tu ubicación…", "my_location");
    navigator.geolocation.getCurrentPosition(pos => {
      if (tok !== routeToken) return;
      const ll = [pos.coords.latitude, pos.coords.longitude];
      if (meMarker) meMarker.setLatLng(ll); else meMarker = L.marker(ll, { icon: L.divIcon({ className: "me-wrap", html: '<div class="me"></div>', iconSize: [20, 20] }), interactive: false, zIndexOffset: 900 }).addTo(map);
      map.flyTo(ll, 16, { duration: 1 });
    }, () => snack("No se pudo obtener tu ubicación", "location_off"), { enableHighAccuracy: true, timeout: 12000 });
  };

  // al cerrar la hoja (tocar el mapa, ✕ o arrastrar) se quita el pin con animación
  sheetCloseHook = () => {
    if (!pin) return;
    const old = pin; pin = null; selected = null;
    const el = old.getElement()?.querySelector(".pin");
    if (el && !reduced) { el.classList.add("pin-out"); setTimeout(() => old.remove(), 260); } else old.remove();
  };

  function select(s, fly) {
    selected = s;
    if (pin) pin.remove();
    pin = L.marker([s.lat, s.lon], { icon: L.divIcon({ className: "pin-wrap", html: '<div class="pin"><span class="ms fill">directions_bus</span></div><div class="pin-tail"></div>', iconSize: [52, 64], iconAnchor: [26, 62] }), zIndexOffset: 1000 }).addTo(map);
    pin.on("click", () => openSheet(s));
    openSheet(s);
    // centrar la parada en el hueco visible por encima de la hoja inferior
    const z = fly ? Math.max(map.getZoom(), 16) : map.getZoom();
    const off = map.getSize().y * .32;
    const target = map.unproject(map.project([s.lat, s.lon], z).add([0, off]), z);
    if (fly) map.flyTo(target, z, { duration: .7 }); else map.setView(target, z);
  }

  applyFilter(mode === "linea");
  if (mode === "parada") { const s = stops.find(x => x.id == a); if (s) { map.setView([s.lat, s.lon], 17); select(s, false); } }
  else if (mode === "at") { map.setView([+a, +b], 16); }
  else if (mode === "ir") {
    const s = stops.find(x => x.id == a);
    if (s) startNav(L, s, tok, C); else snack("No encuentro esa parada", "error");
  }
  else if (mode === "bus") {
    const s = stops.find(x => x.id == a);
    if (s) startBusTrack(L, s, +b, tok, C, lineas); else snack("No encuentro esa parada", "error");
  }
}

/* =====================================================================
   ¿Dónde va el bus? Posición ESTIMADA a partir de los tiempos de llegada
   (TUSSA no publica el GPS de los buses). Desde tu parada se va hacia atrás
   por paradas cercanas de la misma línea a las que el bus llega un poco antes,
   hasta la parada a la que está llegando ahora.
   ===================================================================== */
const lineStopsCache = {};
async function lineStops(lineId) {
  if (lineStopsCache[lineId]) return lineStopsCache[lineId];
  const tr = await api(`/lineas/${lineId}/trayectos`);
  const map = new Map();
  for (const t of tr) for (const p of await api(`/trayectos/${t.id}/paradas`))
    if (p.coordenadas) map.set(p.id, { id: p.id, nombre: p.nombre, lat: p.coordenadas.latitud, lon: p.coordenadas.longitud });
  return lineStopsCache[lineId] = [...map.values()];
}
async function estimateBus(stopId, lineId) {
  const all = await lineStops(lineId);
  const target = all.find(s => s.id == stopId);
  if (!target) throw new Error("La parada no está en el recorrido de esa línea");
  const pt = s => [s.lat, s.lon];
  const p0 = await api(`/lineas/${lineId}/parada/${stopId}`);
  const l0 = (p0.lineas || []).find(x => x.id == lineId);
  if (!l0) return { target, eta: null, chain: [target] };
  const m = l0.minutosProximoPaso;
  // solo paradas a las que el bus pudo pasar en esos minutos (≈ 450 m/min en ciudad)
  const radius = Math.min(6500, (m + 2) * 450 + 500);
  const cand = all.filter(s => s.id != stopId && haversine(pt(s), pt(target)) < radius).map(s => ({ ...s, eta: undefined }));
  const queue = [...cand];
  await Promise.all(Array.from({ length: 6 }, async () => {
    while (queue.length) {
      const s = queue.shift();
      try { const p = await api(`/lineas/${lineId}/parada/${s.id}`); const l = (p.lineas || []).find(x => x.id == lineId); s.eta = l ? l.minutosProximoPaso : null; }
      catch { s.eta = null; }
    }
  }));
  const t = { ...target, eta: m };
  const chain = [t], used = new Set([t.id]);
  let cur = t;
  while (cur.eta > 0) {
    const prevs = cand.filter(s => !used.has(s.id) && s.eta != null && s.eta < cur.eta && s.eta >= cur.eta - 5 && haversine(pt(s), pt(cur)) < 1500);
    if (!prevs.length) break;
    prevs.sort((a, b) => haversine(pt(a), pt(cur)) - haversine(pt(b), pt(cur)));
    cur = prevs[0]; used.add(cur.id); chain.push(cur);
  }
  chain.reverse(); // del bus hacia tu parada
  return { target: t, eta: m, chain, line: l0 };
}

function startBusTrack(L, stop, lineId, tok, C, lineas) {
  document.body.classList.add("navmode", "trackmode");
  closeSheet();
  const ln = lineas.find(x => x.id == lineId) || { sinoptico: "Bus", estilo: C.primary };
  const lc = color(ln.estilo), loc = onColor(lc);
  const wrap = document.querySelector(".mapwrap");
  wrap.insertAdjacentHTML("beforeend", `
    <div class="navcard trackcard" id="navcard" style="--c:${lc};--oc:${loc}">
      <div class="nc-main"><span class="nc-icon"><span class="ms">directions_bus</span></span>
        <div class="nc-txt"><div class="nc-dist" id="tc-title">Buscando el ${esc(ln.sinoptico)}…</div><div class="nc-instr" id="tc-sub">Calculando a partir de los tiempos de llegada</div></div></div>
      <div class="nc-foot"><span class="ms" style="font-size:18px">info</span><span>Posición estimada · no se publica el GPS de los buses</span>
        <button class="nc-close" id="nc-close"><span class="ms">close</span>Salir</button></div>
    </div>
    <div class="navpanel" id="navpanel">
      <div class="np-head"><span class="badge m" style="--c:${lc};--oc:${loc}">${esc(ln.sinoptico)}</span>
        <div style="flex:1;min-width:0"><div class="title-m np-name">Hacia ${esc(stop.nombre)}</div><div class="body-m" id="tp-sub">…</div></div>
        <button class="iconbtn" id="tp-refresh" title="Actualizar"><span class="ms">refresh</span></button></div>
      <div class="np-list tp-list" id="tp-list"></div>
    </div>`);
  document.documentElement.style.setProperty("--navcard-h", document.getElementById("navcard").offsetHeight + "px");
  document.getElementById("nc-close").onclick = () => { location.hash = "#/parada/" + stop.id; };

  const dest = [stop.lat, stop.lon];
  L.marker(dest, { icon: L.divIcon({ className: "pin-wrap", html: '<div class="pin"><span class="ms fill">signpost</span></div><div class="pin-tail"></div>', iconSize: [52, 64], iconAnchor: [26, 62] }), zIndexOffset: 1000 }).addTo(map);
  const casing = L.polyline([], { color: C.surface, weight: 10, opacity: .9, lineCap: "round", lineJoin: "round", interactive: false }).addTo(map);
  const route = L.polyline([], { color: lc, weight: 6, lineCap: "round", lineJoin: "round", interactive: false }).addTo(map);
  const dots = L.layerGroup().addTo(map);
  let busMarker = null, first = true;

  async function update() {
    const btn = document.getElementById("tp-refresh"); btn?.classList.remove("spin"); void btn?.offsetWidth; btn?.classList.add("spin");
    let res;
    try { res = await estimateBus(stop.id, lineId); } catch (e) { if (tok === routeToken) document.getElementById("tc-sub").textContent = e.message; return; }
    if (tok !== routeToken) return;
    const { chain, eta } = res;
    const title = document.getElementById("tc-title"), sub = document.getElementById("tc-sub");
    if (eta == null) { title.textContent = `No hay ${ln.sinoptico} previsto`; sub.textContent = "Ahora mismo no viene ningún bus de esta línea"; document.getElementById("tp-list").innerHTML = ""; return; }
    const bus = chain[0], n = chain.length - 1;
    const lls = chain.map(s => [s.lat, s.lon]);
    casing.setLatLngs(lls); route.setLatLngs(lls);
    dots.clearLayers();
    chain.slice(1, -1).forEach(s => L.circleMarker([s.lat, s.lon], { radius: 5, weight: 2, color: C.surface, fillColor: lc, fillOpacity: 1, interactive: false }).addTo(dots));
    // el bus: en la parada a la que está llegando (si faltan minutos, un poco antes, hacia la anterior no conocida)
    const ll = [bus.lat, bus.lon];
    if (busMarker) busMarker.setLatLng(ll);
    else busMarker = L.marker(ll, { icon: L.divIcon({ className: "bus-wrap", html: `<div class="busmk" style="--c:${lc};--oc:${loc}"><span class="ms fill">directions_bus</span></div>`, iconSize: [46, 46], iconAnchor: [23, 23] }), zIndexOffset: 1100 }).addTo(map);
    title.textContent = n === 0 ? `El ${ln.sinoptico} está llegando a tu parada` : `≈ ${bus.eta <= 0 ? "Llegando a" : "Cerca de"} ${bus.nombre}`;
    sub.innerHTML = n === 0 ? "Sal ya hacia la parada" : `A <b>${n} parada${n === 1 ? "" : "s"}</b> de la tuya · llega en <b>${eta} min</b>`;
    document.getElementById("tp-sub").textContent = `Actualizado ${hhmm()} · se actualiza solo`;
    document.getElementById("tp-list").innerHTML = chain.map((s, i) => `<div class="np-row tp-row${i === 0 ? " here" : ""}${i === n ? " mine" : ""}" style="--i:${i}">
        <span class="tp-dot"></span><span class="n">${esc(s.nombre)}</span><b>${s.eta <= 0 ? "ya" : s.eta + "′"}</b></div>`).join("");
    document.documentElement.style.setProperty("--navpanel-h", document.getElementById("navpanel").offsetHeight + "px");
    if (first) { first = false; map.fitBounds(L.latLngBounds(lls.length > 1 ? lls : [ll, dest]).pad(.35), { maxZoom: 16 }); }
  }
  document.getElementById("tp-refresh").onclick = update;
  update();
  navTimer = setInterval(update, Math.max(REFRESH_MS, 30000));
}

/* =====================================================================
   navegación a pie hasta una parada (dentro de la app)
   ===================================================================== */
let navWatch = null, navTimer = null;
function stopNav() {
  if (navWatch != null && navigator.geolocation) navigator.geolocation.clearWatch(navWatch);
  navWatch = null; clearInterval(navTimer); navTimer = null;
  document.body.classList.remove("navmode", "trackmode");
}
const haversine = (a, b) => {
  const R = 6371000, toR = Math.PI / 180;
  const dLat = (b[0] - a[0]) * toR, dLon = (b[1] - a[1]) * toR;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a[0] * toR) * Math.cos(b[0] * toR) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(h));
};
const fmtDist = m => m >= 1000 ? (m / 1000).toFixed(1).replace(".", ",") + " km" : (m < 20 ? "unos pasos" : Math.round(m / 10) * 10 + " m");
const MOD_TXT = { left: "a la izquierda", right: "a la derecha", "slight left": "ligeramente a la izquierda", "slight right": "ligeramente a la derecha",
  "sharp left": "fuerte a la izquierda", "sharp right": "fuerte a la derecha", straight: "recto", uturn: "y da la vuelta" };
const MOD_ICON = { left: "turn_left", right: "turn_right", "slight left": "turn_slight_left", "slight right": "turn_slight_right",
  "sharp left": "turn_sharp_left", "sharp right": "turn_sharp_right", straight: "straight", uturn: "u_turn_left" };
function stepText(s) {
  const por = s.name ? ` por <b>${esc(s.name)}</b>` : "";
  const mod = MOD_TXT[s.modifier] || "";
  switch (s.type) {
    case "depart": return `Empieza a caminar${por}`;
    case "arrive": return "Llegas a la parada";
    case "turn": return s.modifier === "straight" ? `Sigue recto${por}` : `Gira ${mod}${por}`;
    case "end of road": return `Al final de la calle, gira ${mod}${por}`;
    case "fork": return `En la bifurcación, ve ${mod}${por}`;
    case "roundabout": case "rotary": case "roundabout turn": return `En la rotonda, sigue ${mod}${por}`;
    case "new name": case "continue": default: return `Sigue ${mod && mod !== "recto" ? mod : "recto"}${por}`;
  }
}
const stepIcon = s => s.type === "arrive" ? "flag" : s.type.startsWith("round") || s.type === "rotary" ? "roundabout_right" : MOD_ICON[s.modifier] || "straight";

async function startNav(L, stop, tok, C) {
  document.body.classList.add("navmode");
  closeSheet();
  const wrap = document.querySelector(".mapwrap");
  wrap.insertAdjacentHTML("beforeend", `
    <div class="navcard" id="navcard">
      <div class="nc-main"><span class="nc-icon"><span class="ms" id="nc-icon">my_location</span></span>
        <div class="nc-txt"><div class="nc-dist" id="nc-dist">Buscando tu ubicación…</div><div class="nc-instr" id="nc-instr">Permite el acceso a la ubicación</div></div></div>
      <div class="nc-foot"><span class="ms" style="font-size:18px">directions_walk</span><span id="nc-total">—</span>
        <button class="nc-close" id="nc-close" title="Salir de la navegación"><span class="ms">close</span>Salir</button></div>
    </div>
    <div class="navpanel" id="navpanel">
      <div class="np-head"><span class="np-pin"><span class="ms fill">signpost</span></span>
        <div style="flex:1;min-width:0"><div class="title-m np-name">${esc(stop.nombre)}</div><div class="body-m">Parada ${esc(stop.id)}</div></div></div>
      <div class="np-verdict" id="np-verdict"><span class="ms">hourglass_top</span>Calculando…</div>
      <div class="np-list" id="np-list"></div>
    </div>`);
  document.documentElement.style.setProperty("--navcard-h", document.getElementById("navcard").offsetHeight + "px");
  // la parada de destino
  const dest = [stop.lat, stop.lon];
  L.marker(dest, { icon: L.divIcon({ className: "pin-wrap", html: '<div class="pin"><span class="ms fill">directions_bus</span></div><div class="pin-tail"></div>', iconSize: [52, 64], iconAnchor: [26, 62] }), zIndexOffset: 1000 }).addTo(map);
  map.setView(dest, 16);

  const casing = L.polyline([], { color: C.surface, weight: 11, opacity: .9, lineCap: "round", lineJoin: "round", interactive: false }).addTo(map);
  const line = L.polyline([], { color: C.primary, weight: 7, dashArray: "0 13", lineCap: "round", interactive: false }).addTo(map);
  let me = null, rt = null, stepIdx = [], lastFetch = 0, follow = true, buses = [], walkMin = null, arrived = false, fetching = false;

  map.on("dragstart", () => { follow = false; document.getElementById("nc-recenter")?.classList.add("show"); });
  wrap.insertAdjacentHTML("beforeend", `<button class="sfab nav-recenter" id="nc-recenter" title="Centrar en mí"><span class="ms">navigation</span></button>`);
  document.getElementById("nc-recenter").onclick = e => { follow = true; e.currentTarget.classList.remove("show"); if (me) map.flyTo(me.getLatLng(), Math.max(map.getZoom(), 17), { duration: .6 }); };
  document.getElementById("nc-close").onclick = () => { stopNav(); location.hash = "#/mapa/parada/" + stop.id; };

  const nearestIdx = (pt, coords) => {
    let best = 0, bd = Infinity;
    for (let i = 0; i < coords.length; i++) { const d = haversine(pt, coords[i]); if (d < bd) { bd = d; best = i; } }
    return [best, bd];
  };
  const alongFrom = (coords, i, j) => { let s = 0; for (let k = i; k < j && k < coords.length - 1; k++) s += haversine(coords[k], coords[k + 1]); return s; };

  async function fetchRoute(from) {
    if (fetching) return; fetching = true; lastFetch = Date.now();
    try {
      const q = `from=${from[0].toFixed(5)},${from[1].toFixed(5)}&to=${stop.lat.toFixed(5)},${stop.lon.toFixed(5)}`;
      const url = WORKER + "/api/ruta?" + q;
      const r = await fetch(url);
      if (!r.ok) throw new Error((await r.json().catch(() => ({}))).error || "No se pudo calcular la ruta");
      const data = await r.json();
      if (tok !== routeToken) return;
      rt = data;
      stepIdx = rt.steps.map(s => nearestIdx(s.location, rt.coordinates)[0]);
      casing.setLatLngs(rt.coordinates); line.setLatLngs(rt.coordinates);
      if (follow && me && !arrived) map.fitBounds(L.latLngBounds([me.getLatLng(), dest]).pad(.25), { maxZoom: 17, animate: true });
    } catch (e) {
      document.getElementById("nc-instr").textContent = e.message;
    } finally { fetching = false; }
  }

  function update(pos) {
    if (tok !== routeToken) return;
    const here = [pos.coords.latitude, pos.coords.longitude];
    if (me) me.setLatLng(here);
    else me = L.marker(here, { icon: L.divIcon({ className: "me-wrap", html: '<div class="me"></div>', iconSize: [20, 20] }), interactive: false, zIndexOffset: 900 }).addTo(map);

    const toStop = haversine(here, dest);
    if (toStop < 25) {
      if (!arrived) {
        arrived = true; navigator.vibrate?.([10, 60, 10, 60, 30]);
        document.getElementById("nc-icon").textContent = "flag";
        document.getElementById("nc-dist").textContent = "¡Has llegado!";
        document.getElementById("nc-instr").innerHTML = `Estás en <b>${esc(stop.nombre)}</b>`;
        document.getElementById("nc-total").textContent = "En la parada";
        document.getElementById("navcard").classList.add("done");
        walkMin = 0; renderVerdict();
      }
      return;
    }
    if (!rt) { if (!fetching) fetchRoute(here); return; }
    const [ci, off] = nearestIdx(here, rt.coordinates);
    if (off > 40 && Date.now() - lastFetch > 15000) fetchRoute(here); // te has desviado: recalcular

    const remaining = off + alongFrom(rt.coordinates, ci, rt.coordinates.length - 1);
    const speed = rt.distance / Math.max(1, rt.duration); // m/s del servidor (~1,4)
    walkMin = Math.max(1, Math.ceil(remaining / speed / 60));
    let j = stepIdx.findIndex((si, k) => k > 0 && si > ci);
    if (j < 0) j = rt.steps.length - 1;
    const st = rt.steps[j];
    const dNext = off + alongFrom(rt.coordinates, ci, stepIdx[j]);
    document.getElementById("nc-icon").textContent = stepIcon(st);
    document.getElementById("nc-dist").textContent = st.type === "arrive" ? fmtDist(dNext) : "En " + fmtDist(dNext);
    document.getElementById("nc-instr").innerHTML = st.type === "arrive" ? `hasta <b>${esc(stop.nombre)}</b>` : stepText(st);
    const eta = new Date(Date.now() + walkMin * 60000).toLocaleTimeString("es", { hour: "2-digit", minute: "2-digit" });
    document.getElementById("nc-total").innerHTML = `<b>${walkMin} min</b> · ${fmtDist(remaining)} · llegas a las ${eta}`;
    if (follow) map.panTo(here, { animate: true, duration: .5 });
    renderVerdict();
  }

  function renderVerdict() {
    const v = document.getElementById("np-verdict"), list = document.getElementById("np-list");
    if (!v) return;
    if (walkMin == null) return;
    if (!buses.length) { v.className = "np-verdict"; v.innerHTML = `<span class="ms">bedtime</span>No hay buses previstos ahora en esta parada`; list.innerHTML = ""; return; }
    const ok = b => b.minutosProximoPaso >= walkMin + (arrived ? 0 : 1);
    const first = buses[0], catchable = buses.find(ok);
    if (arrived) { v.className = "np-verdict good"; v.innerHTML = `<span class="ms fill">check_circle</span>${first.minutosProximoPaso <= 0 ? `El ${esc(first.sinoptico)} está llegando` : `El ${esc(first.sinoptico)} llega en ${first.minutosProximoPaso} min`}`; }
    else if (ok(first)) {
      const diff = first.minutosProximoPaso - walkMin;
      v.className = "np-verdict good";
      v.innerHTML = `<span class="ms fill">check_circle</span>${diff <= 1 ? `Llegas justo para el <b>${esc(first.sinoptico)}</b>` : `Llegas <b>${diff} min antes</b> que el ${esc(first.sinoptico)}`}`;
    } else {
      v.className = "np-verdict bad";
      v.innerHTML = `<span class="ms fill">directions_run</span>El <b>${esc(first.sinoptico)}</b> pasa antes de que llegues` +
        (catchable ? `<small>Puedes coger el ${esc(catchable.sinoptico)} (sobran ${catchable.minutosProximoPaso - walkMin} min)</small>` : "");
    }
    list.innerHTML = buses.slice(0, 4).map((b, i) => `<div class="np-row" style="--i:${i}">${badge(b)}<span class="n">${esc(b.nombre)}</span>
      <span class="np-tag ${ok(b) ? "ok" : "no"}">${ok(b) ? "llegas" : "no llegas"}</span><b>${b.minutosProximoPaso <= 0 ? "Ya" : b.minutosProximoPaso + "′"}</b></div>`).join("");
    document.documentElement.style.setProperty("--navpanel-h", document.getElementById("navpanel").offsetHeight + "px");
  }

  async function loadBuses() {
    try {
      const p = await api("/paradas/" + stop.id);
      if (tok !== routeToken) return;
      buses = [...(p.lineas || [])].sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso);
      renderVerdict();
    } catch {}
  }
  loadBuses();
  navTimer = setInterval(loadBuses, REFRESH_MS);

  if (!navigator.geolocation) { document.getElementById("nc-instr").textContent = "Tu navegador no permite la geolocalización"; return; }
  navWatch = navigator.geolocation.watchPosition(update, err => {
    if (tok !== routeToken) return;
    document.getElementById("nc-icon").textContent = "location_off";
    document.getElementById("nc-dist").textContent = "Sin ubicación";
    document.getElementById("nc-instr").textContent = err.code === 1 ? "Permite el acceso a la ubicación para guiarte" : "No se pudo obtener tu ubicación";
  }, { enableHighAccuracy: true, maximumAge: 4000, timeout: 20000 });
}

/* bottom sheet con tiempos en directo */
const $sheet = document.getElementById("sheet"), $sb = document.getElementById("sheetbody");
let sheetTimer = null, sheetStop = null;
async function openSheet(s) {
  sheetStop = s;
  clearInterval(sheetTimer);
  const fav = favs.has(s.id);
  $sb.innerHTML = `
    <div class="shead" id="shead"><span class="lead"><span class="ms">signpost</span></span>
      <div style="flex:1;min-width:0"><div class="title-l">${esc(s.nombre)}</div><div class="body-m">Parada ${esc(s.codigo ?? s.id)}${s.zona ? " · " + esc(s.zona) : ""}</div></div>
      <button class="iconbtn" id="sclose" title="Cerrar"><span class="ms">close</span></button></div>
    ${s.lineas?.length ? `<div class="chips" style="margin-top:12px">${s.lineas.map(l => badge(l)).join("")}</div>` : ""}
    <div id="sarr"><div class="sloader"><div class="loader"><i></i></div></div></div>
    <div class="btngroup">
      <a class="btn filled sm" href="#/parada/${s.id}"><span class="ms">schedule</span>Ver parada</a>
      <button class="btn toggle tonal sm${fav ? " on" : ""}" id="sfav"><span class="ms">star</span><span>${fav ? "Guardada" : "Guardar"}</span></button>
      <a class="btn outlined sm" href="#/mapa/ir/${s.id}"><span class="ms">directions_walk</span>Ir</a>
    </div>`;
  $sheet.style.setProperty("--drag", "0px");
  $sheet.classList.add("open"); document.body.classList.add("sheet-open");
  requestAnimationFrame(() => document.documentElement.style.setProperty("--sheet-h", $sheet.offsetHeight + "px"));
  document.getElementById("sclose").onclick = closeSheet;
  document.getElementById("sfav").onclick = e => { const on = favs.toggle(s); const b = e.currentTarget; b.classList.toggle("on", on); b.lastElementChild.textContent = on ? "Guardada" : "Guardar"; };
  const load = async () => {
    try {
      const p = await api("/paradas/" + s.id);
      if (sheetStop !== s) return;
      const ls = [...(p.lineas || [])].sort((a, b) => a.minutosProximoPaso - b.minutosProximoPaso).slice(0, 5);
      document.getElementById("sarr").innerHTML = ls.length ? `<div class="arr">${ls.map((l, i) => `<div class="row" style="--i:${i}">${badge(l)}<span class="n">${esc(l.nombre)}</span>
        <span>${l.minutosProximoPaso <= 0 ? "<b>Ya</b>" : `<b>${num("s" + s.id + l.id, l.minutosProximoPaso)}</b> <small>min</small>`}</span></div>`).join("")}</div>`
        : `<p class="body-m" style="margin:14px 4px 0">No hay buses previstos ahora mismo.</p>`;
      document.documentElement.style.setProperty("--sheet-h", $sheet.offsetHeight + "px");
    } catch (e) { if (sheetStop === s) document.getElementById("sarr").innerHTML = `<p class="body-m" style="margin:14px 4px 0;color:var(--error)">${esc(e.message)}</p>`; }
  };
  await load();
  if (sheetStop === s) { clearInterval(sheetTimer); sheetTimer = setInterval(load, REFRESH_MS); }   // no dejar un temporizador huérfano si ya se cerró
}
let sheetCloseHook = null; // el mapa lo usa para quitar el pin de la parada seleccionada
function closeSheet() {
  clearInterval(sheetTimer); sheetStop = null;
  $sheet.classList.remove("open"); document.body.classList.remove("sheet-open");
  if (sheetCloseHook) sheetCloseHook();
}

/* =====================================================================
   avisos de llegada (app Android): hoja para elegir minutos + avisos activos
   ===================================================================== */
async function activeAlerts() {
  if (!BusAlerts) return [];
  try { return (await BusAlerts.list()).alerts || []; } catch { return []; }
}
function alertsBanner(list) {
  if (!list.length) return "";
  return `<div class="overline"><span class="ms fill" style="font-size:20px">notifications_active</span>${list.length === 1 ? "Aviso activo en esta parada" : "Avisos activos en esta parada"}</div><div class="alertbar">${list.map((a, i) => {
    const c = color(a.color);
    return `<div class="alertrow" style="--c:${c};--oc:${onColor(c)};--i:${i}">
      <span class="bell"><span class="ms fill">notifications_active</span></span>
      <div class="txt"><div class="title-m">${esc(a.line)} · ${esc(a.stopName)}</div>
        <div class="body-m">${a.last >= 0 ? `Ahora a ${a.last} min · ` : "Buscando el próximo paso · "}${alertWhat(a)}</div></div>
      <button class="iconbtn" data-cancel-alert="${esc(a.id)}" title="Cancelar aviso" aria-label="Cancelar aviso"><span class="ms">close</span></button>
    </div>`;
  }).join("")}</div>`;
}
async function refreshAlertsSlot() {
  const el = document.getElementById("alertslot");
  if (!el || !BusAlerts) return;
  // solo los avisos de la parada que se está viendo (el resto ya los enseña la isla)
  const list = (await activeAlerts()).filter(a => currentStop && a.stopId == currentStop.id);
  const html = alertsBanner(list);
  if (el.dataset.h !== html) { el.innerHTML = html; el.dataset.h = html; }
}

/* días de la semana con la numeración de Android (Calendar.DAY_OF_WEEK: 1 = domingo) */
const WEEK = [[2, "L", "lunes"], [3, "M", "martes"], [4, "X", "miércoles"], [5, "J", "jueves"], [6, "V", "viernes"], [7, "S", "sábado"], [1, "D", "domingo"]];
function daysText(ds) {
  const s = new Set(ds.map(Number));
  if (s.size === 7) return "todos los días";
  if (s.size === 5 && [2, 3, 4, 5, 6].every(d => s.has(d))) return "de lunes a viernes";
  if (s.size === 2 && s.has(7) && s.has(1)) return "los fines de semana";
  return WEEK.filter(([d]) => s.has(d)).map(([, , n]) => n).join(", ").replace(/, ([^,]*)$/, " y $1");
}
const fmtHM = (h, m) => `${String(h).padStart(2, "0")}:${String(m).padStart(2, "0")}`;
const alertWhat = a => a.walk != null ? `sal ya · ${a.walk} min andando` : `te aviso a ${a.minutes} min`;

/* minutos andando desde donde estás hasta la parada (ruta a pie real; si falla, en línea recta) */
async function walkMinutesTo(stopId) {
  const all = await getAllStops();
  const s = all.find(x => x.id == stopId);
  if (!s) throw new Error("No encuentro la parada");
  if (!navigator.geolocation) throw new Error("Tu móvil no permite la ubicación");
  const pos = await new Promise((res, rej) => navigator.geolocation.getCurrentPosition(res, rej, { enableHighAccuracy: true, timeout: 12000, maximumAge: 60000 }));
  const from = [pos.coords.latitude, pos.coords.longitude], to = [s.lat, s.lon];
  const d = haversine(from, to);
  if (d < 60) return 1;
  try {
    const r = await fetch(`${WORKER}/api/ruta?from=${from[0].toFixed(5)},${from[1].toFixed(5)}&to=${to[0].toFixed(5)},${to[1].toFixed(5)}`);
    const j = await r.json();
    if (!r.ok) throw 0;
    return Math.max(1, Math.ceil(Math.max(j.duration, j.distance / 1.25) / 60));
  } catch { return Math.max(1, Math.ceil(d * 1.3 / 1.25 / 60)); }
}

function openAlertSheet(p, l) {
  clearInterval(sheetTimer); sheetStop = null;
  const cur = l.minutosProximoPaso;
  const opts = [1, 2, 3, 5, 7, 10, 15, 20], margins = [1, 2, 3, 5];
  const def = settings.alertDefault;
  let sel = cur > def ? def : Math.max(1, cur - 1);
  let mode = "min", walk = null, walkErr = null, margin = 2, repeat = false;
  let days = [2, 3, 4, 5, 6];
  const now = new Date();
  let time = fmtHM(now.getHours(), now.getMinutes());
  const c = color(l.estilo);
  $sb.innerHTML = `
    <div class="shead"><span class="lead bell-lead" style="--c:${c};--oc:${onColor(c)}"><span class="ms fill">notifications_active</span></span>
      <div style="flex:1;min-width:0"><div class="title-l">Avisarme</div><div class="body-m">${badge(l)} ${esc(l.nombre)}</div></div>
      <button class="iconbtn" id="sclose" title="Cerrar"><span class="ms">close</span></button></div>
    <p class="body-m" style="margin:14px 4px 0;font-size:15px">El <b>${esc(l.sinoptico)}</b> llega a <b>${esc(p.nombre)}</b> en <b>${cur} min</b>.</p>
    <div class="segbtn amode" id="amode" role="radiogroup">
      <button class="on" role="radio" aria-checked="true" data-v="min"><span class="ms chk">check</span><span class="ms ic">timer</span><span>Cuando falten…</span></button>
      <button role="radio" aria-checked="false" data-v="walk"><span class="ms chk">check</span><span class="ms ic">directions_walk</span><span>Sal ya</span></button>
    </div>
    <p class="body-m aq" id="aq"></p>
    <div class="minchips" id="minchips"></div>
    <p class="body-m hint" id="ahint"></p>
    <button class="arepeat" id="arepeat" role="switch" aria-checked="false">
      <span class="ms">event_repeat</span><span class="t"><b>Repetir cada semana</b><small>Se activa solo, sin abrir la app</small></span>
      <span class="switch"><span class="thumb"><span class="ms">close</span></span></span></button>
    <div class="arepbox" id="arepbox" hidden>
      <div class="daychips" id="adays">${WEEK.map(([d, t, n]) => `<button class="choice${days.includes(d) ? " on" : ""}" data-d="${d}" aria-label="${n}">${t}</button>`).join("")}</div>
      <label class="timefield"><span class="ms">schedule</span><span>Activar el aviso a las</span><input type="time" id="atime" value="${time}"></label>
    </div>
    <div class="btngroup">
      <button class="btn outlined" id="acancel">Cancelar</button>
      <button class="btn filled" id="aok"><span class="ms">notifications_active</span><span id="aoktxt">Activar aviso</span></button>
    </div>`;
  const $aq = document.getElementById("aq"), $chips = document.getElementById("minchips"), $hint = document.getElementById("ahint"), $ok = document.getElementById("aok");
  const eff = () => mode === "walk" ? Math.min(60, (walk ?? 0) + margin) : sel;
  const I = n => `<span class="ms" style="font-size:16px;vertical-align:-3px">${n}</span>`;
  const update = () => {
    const vals = mode === "walk" ? margins : opts, on = mode === "walk" ? margin : sel;
    $chips.innerHTML = vals.map((o, i) => `<button class="minchip${o === on ? " on" : ""}${mode === "min" && !repeat && o >= cur ? " soon" : ""}" style="--n:${i}" data-m="${o}"><b>${mode === "walk" ? "+" : ""}${o}</b><span>min</span></button>`).join("");
    $chips.hidden = mode === "walk" && walk == null;
    if (mode === "min") $aq.textContent = "¿Cuánto antes quieres que te avise?";
    else if (walkErr) $aq.innerHTML = `${I("location_off")} ${esc(walkErr)}`;
    else if (walk == null) $aq.innerHTML = `${I("hourglass_top")} Calculando lo que tardas andando hasta la parada…`;
    else $aq.innerHTML = `Tardas <b>${walk} min</b> andando hasta la parada. ¿Cuánto margen quieres?`;
    let h;
    const dt = daysText(days);
    if (repeat) h = !days.length ? `${I("event")} Elige al menos un día.` : `${I("event_repeat")} ${dt[0].toUpperCase() + dt.slice(1)} a las ${time} empezará a seguir el ${esc(l.sinoptico)} y ${mode === "walk" ? `te dirá cuándo salir` : `sonará al faltar ${sel} min`}.${mode === "walk" && walk != null ? " Usa lo que tardas desde donde estás ahora." : ""}`;
    else if (mode === "walk") h = walk == null ? "" : `${I("directions_walk")} Te avisaré para salir cuando el bus esté a <b>${eff()} min</b> (${walk} andando + ${margin} de margen).${eff() >= cur ? " ¡Ya es hora: sal ahora!" : ""}`;
    else h = sel >= cur ? `${I("bolt")} Ya faltan ${cur} min o menos: te avisará enseguida.`
      : `${I("info")} Funciona con la app cerrada: verás los minutos en una notificación y sonará al faltar ${sel} min.`;
    $hint.innerHTML = h;
    document.getElementById("aoktxt").textContent = repeat ? "Programar" : mode === "walk" ? "Avisarme para salir" : "Activar aviso";
    $ok.disabled = (mode === "walk" && walk == null) || (repeat && !days.length);
  };
  update();
  $sheet.style.setProperty("--drag", "0px");
  $sheet.classList.add("open"); document.body.classList.add("sheet-open");
  document.getElementById("sclose").onclick = closeSheet;
  document.getElementById("acancel").onclick = closeSheet;
  document.getElementById("amode").onclick = e => {
    const b = e.target.closest("[data-v]"); if (!b || b.dataset.v === mode) return;
    mode = b.dataset.v;
    document.querySelectorAll("#amode button").forEach(x => { x.classList.toggle("on", x === b); x.setAttribute("aria-checked", x === b); });
    navigator.vibrate?.(6);
    if (mode === "walk" && walk == null) {
      walkErr = null;
      walkMinutesTo(p.id).then(m => { walk = m; }).catch(err => { walkErr = err && err.code === 1 ? "Permite la ubicación para calcular lo que tardas andando." : (err && err.message) || "No se pudo calcular el tiempo andando."; })
        .finally(() => { if (sheetStop === null && document.getElementById("amode")) update(); });
    }
    update();
  };
  $chips.onclick = e => {
    const b = e.target.closest("[data-m]"); if (!b) return;
    if (mode === "walk") margin = +b.dataset.m; else sel = +b.dataset.m;
    navigator.vibrate?.(6); update();
  };
  document.getElementById("arepeat").onclick = e => {
    repeat = !repeat;
    const sw = e.currentTarget; sw.setAttribute("aria-checked", repeat);
    sw.querySelector(".switch").classList.toggle("on", repeat); sw.querySelector(".switch .ms").textContent = repeat ? "check" : "close";
    document.getElementById("arepbox").hidden = !repeat;
    navigator.vibrate?.(8); update();
  };
  document.getElementById("adays").onclick = e => {
    const b = e.target.closest("[data-d]"); if (!b) return;
    const d = +b.dataset.d;
    days = days.includes(d) ? days.filter(x => x !== d) : [...days, d];
    b.classList.toggle("on", days.includes(d)); navigator.vibrate?.(6); update();
  };
  document.getElementById("atime").oninput = e => { if (e.target.value) { time = e.target.value; update(); } };
  $ok.onclick = async () => {
    $ok.disabled = true;
    const base = { stopId: +p.id, lineId: +l.id, line: l.sinoptico, lineName: l.nombre, stopName: p.nombre, color: c, minutes: eff(), apiBase: absBase() };
    if (mode === "walk") base.walk = walk;
    try {
      if (repeat) {
        const [h, m] = time.split(":").map(Number);
        await BusAlerts.schedule({ ...base, days, hour: h, minute: m });
        closeSheet();
        snack(`Programado ${daysText(days)} a las ${fmtHM(h, m)}`, "event_repeat");
      } else {
        await BusAlerts.start({ ...base, current: cur });
        closeSheet();
        snack(mode === "walk" ? `Te avisaré cuando tengas que salir hacia la parada` : `Te avisaré cuando el ${l.sinoptico} esté a ${sel} min`, mode === "walk" ? "directions_walk" : "notifications_active");
        setTimeout(() => { refreshAlertsSlot(); updateMini(); }, 300);
      }
    } catch (err) {
      $ok.disabled = false;
      snack(/PERMISSION/i.test(err.code || err.message) ? "Activa las notificaciones para poder avisarte" : "No se pudo crear el aviso", "notifications_off");
    }
  };
}

/* =====================================================================
   Isla del aviso activo (inspirada en la Dynamic Island)
   - compacta: píldora sobre la barra inferior con cuenta atrás en vivo
   - expandida: la misma isla crece (clip-path con muelle) y enseña detalles
   ===================================================================== */
const $mini = document.getElementById("mini");
let miniAlert = null, miniList = [], miniSelId = null, morphing = null, suppressClick = false;
const seenAt = {};            // cuándo vimos por primera vez cada valor de minutos (para la cuenta atrás)
const whereCache = {};        // posición estimada por aviso (45 s)

function buildMini() {
  $mini.innerHTML = `
  <div class="isl" id="isl">
    <div class="isl-exp" aria-hidden="true">
      <div class="xh"><span class="grab"></span><span class="badge m" id="ix-badge"></span>
        <div class="mt"><div class="t1" id="ix-line"></div><div class="t2" id="ix-sub"></div></div>
        <button class="iconbtn" id="ix-collapse" aria-label="Contraer"><span class="ms">keyboard_arrow_down</span></button></div>
      <div class="xbig"><div class="lbl"><div class="k" id="ix-k"></div><div class="v" id="ix-v"></div></div><div class="xclock" id="ix-clock"></div></div>
      <div class="xinfo"><div class="r"><span class="ms">schedule</span><span id="ix-eta"></span></div>
        <div class="r"><span class="ms">share_location</span><span id="ix-where">Calculando dónde va…</span></div></div>
      <div><div class="wv"><div class="pa">${WAVE}</div><div class="pt"></div><div class="pd"></div></div>
        <div class="xends"><span id="ix-from"></span><span id="ix-at"></span></div></div>
      <div class="xbtns"><a class="btn go" id="ix-where-btn"><span class="ms">share_location</span>Dónde va</a>
        <button class="btn" data-mini-go><span class="ms">signpost</span>Parada</button>
        <button class="btn danger" data-mini-cancel><span class="ms">notifications_off</span>Cancelar</button></div>
    </div>
    <div class="isl-cmp" id="isl-cmp">
      <div class="mrow"><span class="badge m" id="mini-badge"></span>
        <div class="mt"><div class="t1" id="mini-t1"></div><div class="t2" id="mini-t2"></div></div>
        <div class="cnt" id="mini-cnt"></div>
        <button class="iconbtn" id="mini-x" title="Cancelar aviso" aria-label="Cancelar aviso"><span class="ms">close</span></button></div>
      <div class="wv"><div class="pa">${WAVE}</div><div class="pt"></div><div class="pd"></div></div>
      <div class="dots" id="mini-dots"></div>
    </div>
  </div>`;
}

const $scrim = document.createElement("div");
$scrim.className = "mini-scrim";
document.body.appendChild($scrim);
$scrim.addEventListener("click", () => setMiniExpanded(false));
window.addEventListener("hashchange", () => setMiniExpanded(false, true));
document.addEventListener("keydown", e => { if (e.key === "Escape") setMiniExpanded(false); });

/* ---------- morfado (FLIP: solo transform y opacity → va por la GPU) ---------- */
const springEase = () => getComputedStyle(document.documentElement).getPropertyValue("--ease-b").trim() || "cubic-bezier(.34,1.5,.5,1)";
const flip = (from, to) => `translate(${from.left - to.left}px, ${from.top - to.top}px) scale(${from.width / to.width}, ${from.height / to.height})`;
function setMiniExpanded(on, instant) {
  const isOn = $mini.classList.contains("expanded");
  if (on === isOn) return;
  if (on && !$mini.classList.contains("show")) return;
  const isl = document.getElementById("isl");
  if (morphing) { morphing.cancel(); morphing = null; $mini.classList.remove("collapsing"); }
  document.body.classList.toggle("mini-open", on);
  $mini.querySelector(".isl-exp")?.setAttribute("aria-hidden", on ? "false" : "true");
  if (!instant) navigator.vibrate?.(on ? 10 : 6);
  if (instant || reduced || !isl || !isl.animate) {
    $mini.classList.toggle("expanded", on); $mini.classList.toggle("shown", on);
    if (on) loadWhere();
    return;
  }
  if (on) {
    const small = isl.getBoundingClientRect();
    $mini.classList.add("expanded");
    const big = isl.getBoundingClientRect();
    morphing = isl.animate([{ transform: flip(small, big) }, { transform: "none" }], { duration: 560, easing: springEase() });
    morphing.onfinish = () => { morphing = null; };
    requestAnimationFrame(() => $mini.classList.add("shown"));
    setTimeout(loadWhere, 450);                 // el cálculo pesado, cuando ya ha terminado la animación
  } else {
    const big = isl.getBoundingClientRect();
    $mini.classList.remove("expanded");
    const small = isl.getBoundingClientRect();
    $mini.classList.add("expanded", "collapsing");
    $mini.classList.remove("shown");
    morphing = isl.animate([{ transform: "none" }, { transform: flip(small, big) }], { duration: 380, easing: "cubic-bezier(.32,0,.12,1)" });
    morphing.onfinish = () => { $mini.classList.remove("expanded", "collapsing"); morphing = null; };
  }
}
/* ---------- cuenta atrás en vivo ---------- */
function targetAt(a) {
  if (a.last < 0) return null;
  const key = a.id + ":" + a.last;
  const base = a.updated || (seenAt[key] ||= Date.now());
  return base + a.last * 60000;
}
const fmtClock = ms => { const s = Math.max(0, Math.round(ms / 1000)); return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`; };
function tickClock() {
  if (!miniAlert || document.hidden) return;
  const t = targetAt(miniAlert);
  const cnt = document.getElementById("mini-cnt"), clk = document.getElementById("ix-clock");
  if (!cnt) return;
  if (t == null) { cnt.innerHTML = `<b>…</b><small>BUSCANDO</small>`; clk.innerHTML = `<b>…</b><small>buscando</small>`; return; }
  const left = t - Date.now();
  if (left <= 15000) { cnt.innerHTML = `<b>Ya</b><small>LLEGANDO</small>`; clk.innerHTML = `<b>Ya</b><small>llegando</small>`; return; }
  const txt = fmtClock(left);
  cnt.innerHTML = `<b>${txt}</b><small>MIN</small>`;
  clk.innerHTML = `<b>${txt}</b><small>min : seg</small>`;
}
setInterval(tickClock, 1000);

/* ---------- dónde va (estimado) ---------- */
async function loadWhere() {
  const a = miniAlert; if (!a) return;
  const el = () => document.getElementById("ix-where");
  const c = whereCache[a.id];
  const show = r => {
    if (!el() || miniAlert?.id !== a.id) return;
    if (!r || r.eta == null) { el().innerHTML = "Sin posición estimada ahora mismo"; return; }
    const n = r.chain.length - 1, bus = r.chain[0];
    el().innerHTML = n === 0 ? `Está llegando a tu parada<span class="est">ESTIMADO</span>`
      : `≈ <b>${esc(bus.nombre)}</b> · a ${n} parada${n === 1 ? "" : "s"}<span class="est">ESTIMADO</span>`;
  };
  if (c && Date.now() - c.t < 45000) return show(c.r);
  try { const r = await estimateBus(a.stopId, a.lineId); whereCache[a.id] = { t: Date.now(), r }; show(r); }
  catch { if (el()) el().textContent = "No se pudo estimar dónde va"; }
}

/* ---------- pintar ---------- */
async function updateMini() {
  if (!BusAlerts) return;
  const list = await activeAlerts();
  if (!list.length) {
    miniAlert = null; miniList = [];
    setMiniExpanded(false, true);
    $mini.classList.remove("show", "leaving");
    document.body.classList.remove("has-mini");
    return;
  }
  const near = m => (m < 0 ? 999 : m);
  miniList = [...list].sort((x, y) => near(x.last) - near(y.last));
  const a = miniList.find(x => x.id === miniSelId) || miniList[0];
  miniSelId = a.id;
  if (!$mini.firstElementChild) buildMini();
  miniAlert = a;
  const c = color(a.color), oc = onColor(c), last = a.last;
  const start = Math.max(a.start > 0 ? a.start : 0, last, a.minutes + 1);
  const p = last < 0 ? 1 : Math.max(0, Math.min(1, (start - last) / Math.max(1, start - a.minutes)));
  $mini.style.setProperty("--c", c);
  $mini.style.setProperty("--oc", oc);
  $mini.style.setProperty("--p", p.toFixed(3));
  $mini.classList.toggle("unknown", last < 0);
  $mini.classList.toggle("near", last >= 0 && last <= a.minutes + 2);
  for (const id of ["mini-badge", "ix-badge"]) { const b = document.getElementById(id); b.textContent = a.line; b.style.cssText = `--c:${c};--oc:${oc}`; }
  document.getElementById("mini-t1").textContent = a.stopName;
  document.getElementById("mini-t2").textContent = `${a.line} · ${alertWhat(a)}`;
  document.getElementById("mini-dots").innerHTML = miniList.length > 1 ? miniList.map(x => `<i class="${x.id === a.id ? "on" : ""}"></i>`).join("") : "";
  // expandida
  document.getElementById("ix-line").textContent = `Línea ${a.line}`;
  document.getElementById("ix-sub").textContent = a.lineName || "Aviso de llegada";
  document.getElementById("ix-k").textContent = last === 0 ? "Está llegando a" : last < 0 ? "Buscando el próximo bus a" : "Llega a";
  document.getElementById("ix-v").textContent = a.stopName;
  const t = targetAt(a);
  document.getElementById("ix-eta").innerHTML = t ? `Llegada ≈ <b>${new Date(t).toLocaleTimeString("es", { hour: "2-digit", minute: "2-digit" })}</b> · ${alertWhat(a)}` : (a.walk != null ? `Te aviso para salir (${a.walk} min andando)` : `Te aviso cuando falten ${a.minutes} min`);
  document.getElementById("ix-from").textContent = a.start > 0 ? `Al crear: ${a.start} min` : "";
  document.getElementById("ix-at").innerHTML = `<span class="ms fill" style="font-size:14px;vertical-align:-2px">notifications_active</span> a ${a.minutes} min`;
  document.getElementById("ix-where-btn").setAttribute("href", `#/mapa/bus/${a.stopId}/${a.lineId}`);
  tickClock();
  if (!$mini.classList.contains("show")) {
    $mini.classList.remove("leaving");
    requestAnimationFrame(() => $mini.classList.add("show"));
  }
  document.body.classList.add("has-mini");
}

/* ---------- toques y gestos ---------- */
$mini.addEventListener("click", e => {
  if (suppressClick) { suppressClick = false; e.preventDefault(); return; }
  if (!miniAlert) return;
  if (e.target.closest("#mini-x,[data-mini-cancel]")) {
    const id = miniAlert.id;
    setMiniExpanded(false, true);
    $mini.classList.add("leaving");
    navigator.vibrate?.(8);
    BusAlerts.cancel({ id }).then(() => {
      snack("Aviso cancelado", "notifications_off");
      miniSelId = null;
      setTimeout(() => { updateMini(); refreshAlertsSlot(); }, 450);
    });
    return;
  }
  if (e.target.closest("[data-mini-go]")) { location.hash = "#/parada/" + miniAlert.stopId; return; }
  if (e.target.closest("#ix-where-btn")) return;                 // el enlace navega solo
  if (e.target.closest("#ix-collapse")) { setMiniExpanded(false); return; }
  if ($mini.classList.contains("expanded")) { if (e.target.closest(".xh")) setMiniExpanded(false); return; }
  setMiniExpanded(true);
});
(() => {
  let x0 = null, y0 = 0, dx = 0, dy = 0, id = null;
  const isl = () => document.getElementById("isl");
  $mini.addEventListener("pointerdown", e => {
    if (e.target.closest("button,a")) { $mini.classList.add("pressed"); return; }
    x0 = e.clientX; y0 = e.clientY; dx = dy = 0; id = e.pointerId;
    $mini.classList.add("pressed");
  });
  $mini.addEventListener("pointermove", e => {
    if (x0 == null || e.pointerId !== id) return;
    dx = e.clientX - x0; dy = e.clientY - y0;
    const el = isl(); if (!el) return;
    if ($mini.classList.contains("expanded")) { if (dy > 0) el.style.transform = `translateY(${dy * .45}px) scale(${1 - Math.min(dy, 200) / 2000})`; }
    else if (miniList.length > 1 && Math.abs(dx) > Math.abs(dy)) el.style.transform = `translateX(${dx * .5}px)`;
  });
  const end = () => {
    $mini.classList.remove("pressed");
    if (x0 == null) return;
    x0 = null;
    const el = isl(); if (el) { el.style.transition = "transform .45s var(--ease-b)"; el.style.transform = ""; setTimeout(() => { if (el) el.style.transition = ""; }, 460); }
    if (Math.abs(dx) > 8 || Math.abs(dy) > 8) suppressClick = true;
    if ($mini.classList.contains("expanded")) { if (dy > 70) setMiniExpanded(false); return; }
    if (miniList.length > 1 && Math.abs(dx) > 50 && Math.abs(dx) > Math.abs(dy)) {
      const i = miniList.findIndex(x => x.id === miniSelId);
      miniSelId = miniList[(i + (dx < 0 ? 1 : -1) + miniList.length) % miniList.length].id;
      navigator.vibrate?.(6);
      updateMini();
    }
  };
  $mini.addEventListener("pointerup", end);
  $mini.addEventListener("pointercancel", end);
  $mini.addEventListener("pointerleave", () => $mini.classList.remove("pressed"));
})();

if (BusAlerts) {
  updateMini();
  syncWidget();
  consumeWidgetRoute();
  setInterval(() => { if (!document.hidden) updateMini(); }, 5000);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) { updateMini(); consumeWidgetRoute(); } });
}

// Captura: estos botones viven dentro de enlaces <a>, así que se intercepta el clic antes
document.addEventListener("click", e => {
  const b = e.target.closest("[data-alert]");
  if (b) {
    e.preventDefault(); e.stopPropagation();
    const l = (currentStop?.lineas || []).find(x => x.id == b.dataset.alert);
    if (l && currentStop) openAlertSheet(currentStop, l);
    return;
  }
  const c = e.target.closest("[data-cancel-alert]");
  if (c && BusAlerts) {
    e.preventDefault(); e.stopPropagation();
    c.closest(".alertrow")?.classList.add("leaving");
    BusAlerts.cancel({ id: c.dataset.cancelAlert }).then(() => {
      snack("Aviso cancelado", "notifications_off");
      setTimeout(() => { refreshAlertsSlot(); updateMini(); }, 400);
    });
  }
}, true);
/* arrastrar para cerrar */
(() => {
  let y0 = null, dy = 0;
  $sheet.addEventListener("pointerdown", e => { if (!e.target.closest(".handle,.shead") || e.target.closest("button")) return; y0 = e.clientY; dy = 0; $sheet.classList.add("dragging"); $sheet.setPointerCapture(e.pointerId); });
  $sheet.addEventListener("pointermove", e => { if (y0 == null) return; dy = Math.max(-20, e.clientY - y0); $sheet.style.setProperty("--drag", (dy < 0 ? dy / 3 : dy) + "px"); });
  const end = () => { if (y0 == null) return; y0 = null; $sheet.classList.remove("dragging"); if (dy > 90) closeSheet(); $sheet.style.setProperty("--drag", "0px"); };
  $sheet.addEventListener("pointerup", end); $sheet.addEventListener("pointercancel", end);
})();

/* =====================================================================
   búsqueda con sugerencias instantáneas
   ===================================================================== */
const $q = document.getElementById("q"), $sug = document.getElementById("suggest"), $sw = document.getElementById("searchwrap");
let sugIdx = -1;
function highlight(text, q) {
  const n = norm(text), i = n.indexOf(q);
  return i < 0 ? esc(text) : esc(text.slice(0, i)) + "<mark>" + esc(text.slice(i, i + q.length)) + "</mark>" + esc(text.slice(i + q.length));
}
async function suggest() {
  const q = norm($q.value.trim());
  if (!q) { $sw.classList.remove("open"); return; }
  let all; try { all = await getAllStops(); } catch { return; }
  const res = /^\d+$/.test(q) ? all.filter(p => String(p.id).startsWith(q)).slice(0, 6)
    : all.filter(p => norm(p.nombre).includes(q)).sort((a, b) => norm(a.nombre).indexOf(q) - norm(b.nombre).indexOf(q)).slice(0, 6);
  sugIdx = -1;
  $sug.innerHTML = res.length ? res.map(p => `<a class="sug" href="#/parada/${p.id}"><span class="ms">signpost</span><div style="flex:1;min-width:0"><div class="title-m" style="font-weight:500">${highlight(p.nombre, q)}</div>
      <div class="body-m">Parada ${p.id}${p.zona ? " · " + esc(p.zona) : ""}</div></div><div class="chips" style="margin:0;flex-wrap:nowrap">${p.lineas.slice(0, 3).map(l => badge(l)).join("")}</div></a>`).join("")
    : `<div class="sug"><span class="ms">search_off</span><span class="body-m">Sin coincidencias</span></div>`;
  $sw.classList.add("open");
}
let sugT;
$q.addEventListener("input", () => { clearTimeout(sugT); sugT = setTimeout(suggest, 90); });
$q.addEventListener("focus", () => { getAllStops().catch(() => {}); if ($q.value.trim()) suggest(); });
$q.addEventListener("blur", () => setTimeout(() => $sw.classList.remove("open"), 180));
$q.addEventListener("keydown", e => {
  const items = [...$sug.querySelectorAll("a.sug")];
  if (e.key === "ArrowDown" || e.key === "ArrowUp") {
    e.preventDefault(); if (!items.length) return;
    sugIdx = (sugIdx + (e.key === "ArrowDown" ? 1 : -1) + items.length) % items.length;
    items.forEach((x, i) => x.classList.toggle("act", i === sugIdx));
  } else if (e.key === "Enter" && sugIdx >= 0 && items[sugIdx]) { e.preventDefault(); location.hash = items[sugIdx].getAttribute("href"); $q.blur(); }
  else if (e.key === "Escape") { $sw.classList.remove("open"); $q.blur(); }
});
$sug.addEventListener("click", () => { $sw.classList.remove("open"); $q.value = ""; });
document.getElementById("search").onsubmit = e => {
  e.preventDefault();
  const q = $q.value.trim();
  if (q) { location.hash = "#/buscar/" + encodeURIComponent(q); $q.blur(); $sw.classList.remove("open"); }
};
document.getElementById("locate").onclick = () => { if (location.hash === "#/cerca") route(); else location.hash = "#/cerca"; };

/* =====================================================================
   router
   ===================================================================== */
/* =====================================================================
   pantalla de Ajustes
   ===================================================================== */
async function vAjustes() {
  const tok = routeToken;
  const [colors, notif, info, glassSup] = IN_APP && BusAlerts
    ? await Promise.all([BusAlerts.getSystemColors().catch(() => ({ supported: false })), BusAlerts.getNotificationStatus().catch(() => null), BusAlerts.getAppInfo().catch(() => null),
        GlassNav ? GlassNav.isSupported().catch(() => ({ supported: false })) : { supported: false }])
    : [{ supported: false }, null, null, { supported: false }];
  const glassOk = !!(glassSup && glassSup.supported);
  if (tok !== routeToken) return;

  const seg = (key, opts) => `<div class="segbtn" role="radiogroup" data-key="${key}">${opts.map(([v, label, icon]) =>
    `<button role="radio" aria-checked="${settings[key] == v}" class="${settings[key] == v ? "on" : ""}" data-v="${v}">
      <span class="ms chk">check</span>${icon ? `<span class="ms ic">${icon}</span>` : ""}<span>${label}</span></button>`).join("")}</div>`;
  const chips = (key, vals, unit) => `<div class="choices" data-key="${key}">${vals.map(v =>
    `<button class="choice${settings[key] == v ? " on" : ""}" data-v="${v}">${v}${unit}</button>`).join("")}</div>`;
  const sw = (key, on, disabled) => `<button class="switch${on ? " on" : ""}" role="switch" aria-checked="${on}" data-key="${key}"${disabled ? " disabled" : ""}><span class="thumb"><span class="ms">${on ? "check" : "close"}</span></span></button>`;
  const lensSlider = (k, label, min, max, unit) => `<label class="lensrow"><span>${label}</span><b id="v-${k}">${settings[k]}${unit}</b>
      <input type="range" class="range" data-lens="${k}" data-unit="${unit}" min="${min}" max="${max}" step="1" value="${settings[k]}" aria-label="${label}"></label>`;
  const row = (icon, title, sub, control, block) => `<div class="setrow${block ? " block" : ""}">
      <span class="lead"><span class="ms">${icon}</span></span>
      <div class="txt"><div class="title-m">${title}</div>${sub ? `<div class="body-m">${sub}</div>` : ""}</div>
      ${block ? "" : control}${block ? `<div class="ctrl">${control}</div>` : ""}</div>`;
  const action = (icon, title, sub, id, danger) => `<button class="setrow act${danger ? " danger" : ""}" id="${id}">
      <span class="lead"><span class="ms">${icon}</span></span>
      <div class="txt"><div class="title-m">${title}</div>${sub ? `<div class="body-m">${sub}</div>` : ""}</div>
      <span class="ms" style="color:var(--on-surface-variant)">chevron_right</span></button>`;

  const notifSub = !notif ? "" : !notif.enabled ? `<span style="color:var(--error);font-weight:700">Desactivadas: no podrás recibir avisos</span>`
    : notif.liveUpdatesSupported ? (notif.liveUpdates ? "Permitidas · actualizaciones en directo activadas (isla)" : `Permitidas · <span style="color:var(--error);font-weight:700">actualizaciones en directo desactivadas</span>`)
    : "Permitidas";

  await render(`
    ${head("Ajustes", "Personaliza Bus Compostela")}
    <div class="overline"><span class="ms" style="font-size:20px">palette</span>Apariencia</div>
    <div class="setgroup">
      ${row("accessibility_new", "Modo simple", "Letra más grande, sin animaciones y solo lo básico: tus paradas, líneas y avisos", sw("simple", settings.simple))}
      ${row("contrast", "Tema", null, seg("theme", [["system", "Sistema", "brightness_auto"], ["light", "Claro", "light_mode"], ["dark", "Oscuro", "dark_mode"]]), true)}
      ${row("format_color_fill", "Colores de tu fondo", colors.supported ? "Material You: la app usa los colores de tu fondo de pantalla" : (IN_APP ? "Necesita Android 12 o posterior" : "Solo en la app de Android"), sw("dynamic", settings.dynamic && colors.supported, !colors.supported))}
      ${row("animation", "Animaciones", null, seg("motion", [["system", "Sistema"], ["full", "Normales"], ["reduced", "Reducidas"]]), true)}
      ${glassOk ? row("water_drop", "Barra de navegación", "Liquid Glass: cristal líquido con shader AGSL (refracción real del contenido)", seg("navStyle", [["material", "Material", "view_agenda"], ["glass", "Liquid Glass", "water_drop"]]), true) : ""}
      ${glassOk && settings.navStyle === "glass" ? row("tune", "Ajustes del cristal", "Los parámetros de la lente de Kyant0 (Liquid Glass para Android). Pulsa y arrastra la píldora para verlos", `<div class="lensctl">
          ${lensSlider("glassA", "Refracción", 0, 40, " dp")}
          ${lensSlider("glassH", "Grosor del borde", 2, 30, " dp")}
          ${lensSlider("glassDepth", "Profundidad", 0, 100, " %")}
          ${lensSlider("glassTint", "Tinte del cristal", 0, 100, " %")}
          <div class="lensrow"><span>Aberración cromática</span>${sw("glassChroma", settings.glassChroma)}</div>
          <button class="btn tonal sm" id="lensreset"><span class="ms">restart_alt</span>Valores de Kyant0</button></div>`, true) : ""}
    </div>

    <div class="overline"><span class="ms" style="font-size:20px">directions_bus</span>Datos de los buses</div>
    <div class="setgroup">
      ${row("translate", "Idioma de líneas y avisos", "Textos que da TUSSA: nombres de líneas, horarios e incidencias", seg("lang", [["es", "Español"], ["gl", "Galego"], ["en", "English"]]), true)}
      ${row("update", "Actualizar tiempos cada", "Más a menudo gasta algo más de datos y batería", chips("refresh", [15, 30, 60], " s"), true)}
      ${row("home", "Abrir la app en", null, seg("start", [["inicio", "Favoritas", "star"], ["mapa", "Mapa", "map"], ["cerca", "Cerca", "near_me"]]), true)}
    </div>

    ${IN_APP ? `<div class="overline"><span class="ms" style="font-size:20px">notifications</span>Avisos de llegada</div>
    <div class="setgroup">
      ${row("timer", "Avisar por defecto a", "Lo que aparece marcado al crear un aviso", chips("alertDefault", [1, 2, 3, 5, 7, 10], " min"), true)}
      ${row("campaign", "Desvíos de tus líneas", "Te avisa cuando se publique un desvío u obra en las líneas de tus paradas favoritas ", sw("watch", settings.watch))}
      ${action("notifications_active", "Notificaciones", notifSub, "a-notif")}
    </div>
    <div class="overline"><span class="ms" style="font-size:20px">widgets</span>En tu móvil</div>
    <div class="setgroup">
      ${action("toggle_on", "Mosaico de ajustes rápidos", "Próximo bus de tu primera favorita al bajar la cortina", "a-tile")}
      <div class="setrow"><span class="lead"><span class="ms">touch_app</span></span>
        <div class="txt"><div class="title-m">Accesos directos</div><div class="body-m">Mantén pulsado el icono de la app: Mapa, Cerca de mí y tus favoritas</div></div></div>
    </div>` : ""}

    <div class="overline"><span class="ms" style="font-size:20px">star</span>Favoritas y datos</div>
    <div class="setgroup">
      ${action("ios_share", "Exportar favoritas", `${favs.all().length} parada${favs.all().length === 1 ? "" : "s"} · copia un código para pasarlas a otro móvil`, "a-export")}
      ${action("download", "Importar favoritas", "Pega un código exportado", "a-import")}
      ${action("cleaning_services", "Borrar caché", "Vuelve a descargar paradas y líneas", "a-cache")}
      ${action("delete", "Borrar todas las favoritas", null, "a-delfavs", true)}
    </div>

    <div class="overline"><span class="ms" style="font-size:20px">info</span>Acerca de</div>
    <div class="setgroup">
      <div class="setrow about">
        <span class="lead logo"><span class="ms fill">directions_bus</span></span>
        <div class="txt"><div class="title-m">Bus Compostela ${info ? "v" + esc(info.version) : ""}</div>
          <div class="body-m">App no oficial, sin relación con TUSSA ni con el Concello de Santiago.<br>
          Tiempos: API de MáisBus (TUSSA) a través de nuestro propio servidor · Interurbanos: Transporte Público de Galicia (Xunta) · Mapa © colaboradores de OpenStreetMap ·
          Rutas a pie: OSRM (FOSSGIS)${info ? ` · Android ${esc(info.android)}` : ""}</div></div>
      </div>
    </div>`);

  const v = $view;
  // segmentados
  v.querySelectorAll(".segbtn").forEach(g => g.addEventListener("click", e => {
    const b = e.target.closest("button[data-v]"); if (!b) return;
    const key = g.dataset.key; settings[key] = b.dataset.v; saveSettings();
    g.querySelectorAll("button").forEach(x => { const on = x === b; x.classList.toggle("on", on); x.setAttribute("aria-checked", on); });
    navigator.vibrate?.(6);
    if (key === "theme") applyTheme();
    if (key === "motion") applyMotion();
    if (key === "navStyle") { applyNavStyle(); snack(settings.navStyle === "glass" ? "Barra Liquid Glass activada" : "Barra Material activada", "water_drop"); setTimeout(() => route(), 350); }
    if (key === "lang") { lineasCache = null; if (settings.watch) syncWatch().catch(() => {}); snack(settings.lang === "gl" ? "Textos en galego" : settings.lang === "en" ? "Texts in English" : "Textos en español", "translate"); }
    if (key === "start") snack("La próxima vez se abrirá en " + b.lastElementChild.textContent, "home");
  }));
  // chips
  v.querySelectorAll(".choices").forEach(g => g.addEventListener("click", e => {
    const b = e.target.closest("button[data-v]"); if (!b) return;
    const key = g.dataset.key; settings[key] = +b.dataset.v; saveSettings();
    g.querySelectorAll("button").forEach(x => x.classList.toggle("on", x === b));
    navigator.vibrate?.(6);
    if (key === "refresh") REFRESH_MS = settings.refresh * 1000;
  }));
  // interruptor Material You
  v.querySelector('.switch[data-key="dynamic"]')?.addEventListener("click", async e => {
    const b = e.currentTarget; if (b.disabled) return;
    settings.dynamic = !settings.dynamic; saveSettings();
    b.classList.toggle("on", settings.dynamic); b.setAttribute("aria-checked", settings.dynamic);
    b.querySelector(".ms").textContent = settings.dynamic ? "check" : "close";
    navigator.vibrate?.(8);
    await applyDynamic();
  });
  // ajustes de la lente Liquid Glass
  v.querySelectorAll("[data-lens]").forEach(i => i.addEventListener("input", () => {
    const k = i.dataset.lens; settings[k] = +i.value; saveSettings();
    document.getElementById("v-" + k).textContent = i.value + i.dataset.unit;
    GlassNav?.setLens(lensParams()).catch(() => {});
  }));
  v.querySelector('.switch[data-key="glassChroma"]')?.addEventListener("click", e => {
    const b = e.currentTarget; settings.glassChroma = !settings.glassChroma; saveSettings();
    b.classList.toggle("on", settings.glassChroma); b.setAttribute("aria-checked", settings.glassChroma);
    b.querySelector(".ms").textContent = settings.glassChroma ? "check" : "close";
    navigator.vibrate?.(8); GlassNav?.setLens(lensParams()).catch(() => {});
  });
  const lr = document.getElementById("lensreset");
  if (lr) lr.onclick = () => { Object.assign(settings, LENS_DEFAULTS); saveSettings(); GlassNav?.setLens(lensParams()).catch(() => {}); snack("Cristal con los valores de Kyant0", "restart_alt"); route(); };
  // modo simple
  v.querySelector('.switch[data-key="simple"]')?.addEventListener("click", e => {
    const b = e.currentTarget;
    settings.simple = !settings.simple; saveSettings();
    b.classList.toggle("on", settings.simple); b.setAttribute("aria-checked", settings.simple);
    b.querySelector(".ms").textContent = settings.simple ? "check" : "close";
    navigator.vibrate?.(8);
    applyMotion(); applyNavStyle();
    snack(settings.simple ? "Modo simple activado" : "Modo simple desactivado", "accessibility_new");
    setTimeout(() => { measure(); moveNavPill(false); }, 60);
  });
  // desvíos e incidencias de tus líneas
  v.querySelector('.switch[data-key="watch"]')?.addEventListener("click", async e => {
    const b = e.currentTarget;
    settings.watch = !settings.watch; saveSettings();
    const set = on => { b.classList.toggle("on", on); b.setAttribute("aria-checked", on); b.querySelector(".ms").textContent = on ? "check" : "close"; };
    set(settings.watch); navigator.vibrate?.(8);
    try {
      await syncWatch();
      snack(settings.watch ? (favs.all().length ? "Te avisaré de desvíos en las líneas de tus favoritas" : "Guarda alguna parada favorita para saber qué líneas vigilar") : "Avisos de desvíos desactivados", "campaign");
    } catch (err) {
      settings.watch = false; saveSettings(); set(false);
      snack(/PERMISSION/i.test(err.code || err.message) ? "Activa las notificaciones para poder avisarte" : "No se pudo activar", "notifications_off");
    }
  });
  // acciones
  const on = (id, fn) => { const el = document.getElementById(id); if (el) el.onclick = fn; };
  on("a-notif", () => BusAlerts?.openNotificationSettings().catch(() => snack("No se pudieron abrir los ajustes", "error")));
  on("a-tile", () => {
    if (!favs.all().length) snack("Guarda antes una parada favorita para el mosaico", "star");
    BusAlerts?.addQuickTile()
      .then(r => snack(r.result === 2 ? "Mosaico añadido a los ajustes rápidos" : r.result === 1 ? "El mosaico ya estaba añadido" : "No se añadió el mosaico", "toggle_on"))
      .catch(e => snack(/UNSUPPORTED/.test(e.code || e.message) ? "Necesita Android 13: añádelo a mano editando los ajustes rápidos" : "No se pudo añadir el mosaico", "info"));
  });
  on("a-export", async () => {
    const code = "BC1:" + btoa(unescape(encodeURIComponent(JSON.stringify(favs.all()))));
    try { await navigator.clipboard.writeText(code); }
    catch { const t = document.createElement("textarea"); t.value = code; document.body.appendChild(t); t.select(); document.execCommand("copy"); t.remove(); }
    snack("Código copiado: pégalo en «Importar favoritas» en el otro móvil", "content_copy");
  });
  on("a-import", () => {
    const code = (prompt("Pega aquí el código de favoritas:") || "").trim();
    if (!code) return;
    try {
      if (!code.startsWith("BC1:")) throw 0;
      const list = JSON.parse(decodeURIComponent(escape(atob(code.slice(4)))));
      if (!Array.isArray(list)) throw 0;
      const cur = favs.all(); let added = 0;
      for (const f of list) if (f && /^\d{1,6}$/.test(String(f.id)) && !cur.some(c => c.id == f.id)) { cur.push({ id: +f.id, nombre: String(f.nombre || "Parada " + f.id).slice(0, 80) }); added++; }
      localStorage.setItem(SK("favParadas"), JSON.stringify(cur)); syncWidget();
      snack(added ? `${added} favorita${added === 1 ? "" : "s"} importada${added === 1 ? "" : "s"}` : "No había favoritas nuevas", "download_done");
      route();
    } catch { snack("Ese código no es válido", "error"); }
  });
  on("a-cache", () => {
    localStorage.removeItem(SK("allStops")); allStops = null; lineasCache = null; sysColors = null;
    snack("Caché borrada", "cleaning_services");
  });
  on("a-delfavs", () => {
    const n = favs.all().length;
    if (!n) return snack("No tienes favoritas", "info");
    if (!confirm(`¿Borrar tus ${n} parada${n === 1 ? "" : "s"} favorita${n === 1 ? "" : "s"}? No se puede deshacer.`)) return;
    localStorage.setItem(SK("favParadas"), "[]"); syncWidget();
    snack("Favoritas borradas", "delete");
    route();
  });
}

/* =====================================================================
   micro-interacciones globales (solo transform / opacity)
   ===================================================================== */
/* píldora de la barra inferior que se desliza y se estira entre pestañas */
const $navWrap = document.querySelector(".navbar .wrap");
const $navPill = document.createElement("span");
$navPill.className = "navpill";
$navWrap.prepend($navPill);
let navPillX = null;
function moveNavPill(animate = true) {
  const ind = document.querySelector(".navbar a.on .ind");
  if (!ind) { $navPill.style.opacity = "0"; return; }
  const x = ind.getBoundingClientRect().left - $navWrap.getBoundingClientRect().left;
  $navPill.style.opacity = "1";
  $navPill.style.transform = `translateX(${x}px)`;
  if (animate && navPillX != null && navPillX !== x && !reduced && $navPill.animate) {
    const mid = (navPillX + x) / 2, stretch = 1 + Math.min(Math.abs(x - navPillX) / 160, .9);
    $navPill.animate([
      { transform: `translateX(${navPillX}px)` },
      { transform: `translateX(${mid}px) scaleX(${stretch})`, offset: .45 },
      { transform: `translateX(${x}px)` },
    ], { duration: 520, easing: springEase() });
  }
  navPillX = x;
}
window.addEventListener("resize", () => moveNavPill(false));

/* botón "Cerca de mí": se encoge a solo icono al bajar, vuelve al subir */
let lastScrollY = 0;
window.addEventListener("scroll", () => {
  const y = scrollY, fab = document.querySelector(".fab");
  if (fab) { if (y > lastScrollY + 6 && y > 40) fab.classList.add("mini"); else if (y < lastScrollY - 6) fab.classList.remove("mini"); }
  lastScrollY = y;
}, { passive: true });

/* deslizar hacia abajo para actualizar (pantallas con lista) */
(() => {
  const ptr = document.createElement("div");
  ptr.className = "ptr"; ptr.innerHTML = "<i></i>"; document.body.appendChild(ptr);
  let y0 = null, dy = 0, busy = false;
  const blocked = t => document.body.classList.contains("mapmode") || document.body.classList.contains("mini-open") ||
    document.body.classList.contains("sheet-open") || !!(t && t.closest && t.closest(".mini,.sheet,.searchwrap,.leaflet-container,.pills,.shapes"));
  window.addEventListener("touchstart", e => {
    if (busy || scrollY > 0 || blocked(e.target)) { y0 = null; return; }
    y0 = e.touches[0].clientY; dy = 0; ptr.classList.remove("go", "loading");
  }, { passive: true });
  window.addEventListener("touchmove", e => {
    if (y0 == null) return;
    dy = e.touches[0].clientY - y0;
    if (dy <= 0) { ptr.style.transform = ""; ptr.style.opacity = ""; return; }
    const d = Math.min(dy * .45, 96);
    ptr.style.opacity = String(Math.min(1, d / 50));
    ptr.style.transform = `translateY(${d - 60}px) rotate(${dy * 1.2}deg) scale(${.6 + Math.min(d / 96, 1) * .4})`;
  }, { passive: true });
  window.addEventListener("touchend", async () => {
    if (y0 == null) return;
    y0 = null;
    ptr.classList.add("go");
    if (dy * .45 < 64) { ptr.style.transform = ""; ptr.style.opacity = ""; return; }
    busy = true;
    ptr.classList.add("loading");
    ptr.style.transform = "translateY(20px) scale(1)"; ptr.style.opacity = "1";
    navigator.vibrate?.(8);
    const t0 = Date.now();
    try { if (manualRefresh) await manualRefresh(); else await route(); } catch {}
    await sleep(Math.max(0, 600 - (Date.now() - t0)));   // que el indicador se vea al menos un momento
    ptr.style.transform = ""; ptr.style.opacity = "";
    setTimeout(() => { ptr.classList.remove("loading"); busy = false; }, 400);
  });
})();

function measure() {
  const s = document.documentElement.style;
  s.setProperty("--appbar-h", document.getElementById("appbar").offsetHeight + "px");
  s.setProperty("--navbar-h", (document.body.classList.contains("glassnav") ? glassH : document.querySelector(".navbar").offsetHeight) + "px");
}
async function route() {
  clearInterval(timer); timer = null; manualRefresh = null; routeToken++; prevMins = {};
  $fab.innerHTML = "";
  closeSheet();
  sheetCloseHook = null;
  stopNav();
  // parar animaciones (flyTo/zoom) antes de quitar el mapa: si no, Leaflet lanza "_leaflet_pos" al salir mientras se mueve
  if (map) { try { map.stop(); map.off(); map.remove(); } catch {} map = null; }
  document.body.classList.remove("mapmode");
  const [r, a, b, c] = location.hash.replace(/^#\/?/, "").split("/").map(decodeURIComponent);
  // modo simple: sin mapa (se cambia por la lista de paradas cercanas)
  if (settings.simple && r === "mapa") { history.replaceState(null, "", "#/cerca"); return route(); }
  const myTok = routeToken;
  let tab = { parada: "inicio", buscar: "inicio", cerca: "mapa", mapa: "mapa", lineas: "lineas", linea: "lineas", interurbano: "lineas", avisos: "avisos" }[r] || "inicio";
  if (settings.simple && tab === "mapa") tab = "inicio";   // en modo simple no hay pestaña de mapa
  document.querySelectorAll(".navbar a").forEach(x => x.classList.toggle("on", x.dataset.tab === tab));
  moveNavPill();
  currentTab = tab;
  if (GlassNav && document.body.classList.contains("glassnav")) GlassNav.setActive({ tab }).catch(() => {});
  window.scrollTo(0, 0);
  try {
    if (r === "parada" && a) await vParada(a, b);
    else if (r === "cerca") await vCerca(a, b);
    else if (r === "buscar" && a) await vBuscar(a);
    else if (r === "mapa") {
      if (a === "linea" || a === "parada" || a === "ir") await vMapa(a, b);
      else if (a === "bus" && b && c) await vMapa("bus", b, c);
      else if (a && a.startsWith("@")) await vMapa("at", a.slice(1), b);
      else await vMapa();
    }
    else if (r === "lineas") await vLineas();
    else if (r === "interurbano") await vInterurbano(a, b);
    else if (r === "linea" && a) await vLinea(a);
    else if (r === "avisos") await vAvisos();
    else if (r === "ajustes") await vAjustes();
    else await vInicio();
  } catch (e) { if (myTok === routeToken) showError(e); }
}

window.addEventListener("hashchange", route);

/* botón/gesto "atrás" de Android (lo llama MainActivity): primero cierra lo que esté abierto,
   luego vuelve a la pantalla anterior y solo en la de inicio deja salir de la app */
const navStack = [location.hash || "#/"];
window.addEventListener("hashchange", () => {
  const h = location.hash || "#/";
  if (navStack.length > 1 && navStack[navStack.length - 2] === h) navStack.pop();
  else if (navStack[navStack.length - 1] !== h) navStack.push(h);
});
window.__onBack = () => {
  if ($sw.classList.contains("open") || document.activeElement === $q) { $sw.classList.remove("open"); $q.blur(); return true; }
  if ($mini.classList.contains("expanded")) { setMiniExpanded(false); return true; }
  if ($sheet.classList.contains("open")) { closeSheet(); return true; }
  if (document.body.classList.contains("navmode") || document.body.classList.contains("trackmode")) { route(); return true; }
  const home = settings.start === "mapa" ? "#/mapa" : settings.start === "cerca" ? "#/cerca" : "#/";
  const h = location.hash || "#/";
  if (h === home || (home === "#/" && h === "#")) return false;
  if (navStack.length > 1) history.back();
  else { history.replaceState(null, "", home); navStack[0] = home; route(); }
  return true;
};
window.addEventListener("resize", measure);
window.addEventListener("scroll", () => document.getElementById("appbar").classList.toggle("scrolled", scrollY > 4), { passive: true });
document.addEventListener("visibilitychange", () => { if (!document.hidden && manualRefresh) manualRefresh(); });
document.fonts?.ready.then(measure);

measure();
// Ajuste "Abrir la app en": solo al arrancar sin una ruta concreta
if ((!location.hash || location.hash === "#" || location.hash === "#/") && settings.start !== "inicio") {
  history.replaceState(null, "", settings.start === "mapa" ? "#/mapa" : "#/cerca");
}
route().finally(() => window.__hideSplash && window.__hideSplash());   // quitar el splash con la primera pantalla ya pintada
function refreshAvisosBadge() {
  api(`/incidencias?lang=${settings.lang}`).then(is => {
    const b = document.getElementById("badge") || document.querySelector(".navbar .dot");
    if (b) b.outerHTML = is && is.length ? `<span class="dot">${is.length}</span>` : `<span id="badge"></span>`;
    avisosCount = is ? is.length : 0;
    if (GlassNav && document.body.classList.contains("glassnav")) GlassNav.setBadge({ count: avisosCount }).catch(() => {});
  }).catch(() => {});
}
refreshAvisosBadge();
/* Estado de la red: aviso configurable desde el Worker (AVISO_RED) y alerta si TUSSA deja de responder
   (lo esperable cuando la red pase a Stela). Se puede cerrar; vuelve a salir si cambia el mensaje. */
async function checkRed() {
  if (!useProxy || document.hidden) return;
  const box = document.getElementById("redaviso");
  let e;
  try { const r = await fetch(WORKER + "/api/estado", { headers: { Accept: "application/json" } }); if (!r.ok) return; e = await r.json(); } catch { return; }
  const msg = e.aviso || (e.ok === false ? "TUSSA no está devolviendo datos. Si ya ha empezado la nueva red Stela, los tiempos pueden fallar hasta que actualicemos la app." : "");
  let closed = ""; try { closed = localStorage.getItem("redAvisoCerrado") || ""; } catch {}
  if (!msg || closed === msg) { box.hidden = true; return; }
  box.className = "redaviso" + (e.aviso ? "" : " err");
  box.innerHTML = `<span class="ms" aria-hidden="true">${e.aviso ? "campaign" : "warning"}</span><div class="t">${esc(msg)}</div>
    <button class="iconbtn" aria-label="Cerrar aviso" title="Cerrar aviso"><span class="ms">close</span></button>`;
  box.querySelector("button").onclick = () => { try { localStorage.setItem("redAvisoCerrado", msg); } catch {} box.hidden = true; };
  box.hidden = false;
}
checkRed();
setInterval(checkRed, 10 * 60 * 1000);
/* activar la barra de cristal si está elegida en Ajustes */
async function applyNavStyle() {
  const want = settings.navStyle === "glass" && !settings.simple && !!GlassNav;   // el modo simple usa la barra normal (3 pestañas)
  if (want) {
    try {
      const r = await GlassNav.enable({ active: currentTab, badge: avisosCount, dark: document.documentElement.dataset.theme === "dark", accent: primaryHex(), ...lensParams() });
      glassH = r && r.height ? r.height : 88;
      document.body.classList.add("glassnav");
    } catch { document.body.classList.remove("glassnav"); }
  } else if (document.body.classList.contains("glassnav")) {
    document.body.classList.remove("glassnav");
    await GlassNav?.disable().catch(() => {});
  }
  measure(); moveNavPill(false);
  if (map) map.invalidateSize();
}
if (GlassNav) {
  GlassNav.addListener("height", ({ height }) => { if (height && height !== glassH) { glassH = height; if (document.body.classList.contains("glassnav")) { measure(); if (map) map.invalidateSize(); } } });
  GlassNav.addListener("tap", ({ tab }) => {
    const h = { inicio: "#/", mapa: "#/mapa", lineas: "#/lineas", avisos: "#/avisos" }[tab] || "#/";
    if (location.hash === h || (h === "#/" && !location.hash)) route(); else location.hash = h;
  });
  if (settings.navStyle === "glass") applyNavStyle();
}
// desvíos de tus líneas: refrescar la lista de líneas vigiladas al abrir la app (sin molestar al arranque)
if (settings.watch) setTimeout(() => syncWatch().catch(() => {}), 4000);
/* Web instalable y sin conexión (no en la app Android, que ya lleva la web dentro) */
if (!IN_APP && "serviceWorker" in navigator && (location.protocol === "https:" || location.hostname === "localhost")) {
  addEventListener("load", () => navigator.serviceWorker.register("sw.js").catch(() => {}));
}
/* Accesibilidad: los iconos (ligaduras de Material Symbols) no se leen en voz alta, y los botones
   que solo tienen icono usan su title como nombre accesible. Se aplica también a lo que se pinte después. */
(function a11y() {
  const fix = n => {
    if (n.nodeType !== 1) return;
    const all = [n, ...n.querySelectorAll(".ms, button[title], a[title]")];
    for (const el of all) {
      if (el.classList && el.classList.contains("ms") && !el.hasAttribute("aria-hidden")) el.setAttribute("aria-hidden", "true");
      if ((el.tagName === "BUTTON" || el.tagName === "A") && el.title && !el.hasAttribute("aria-label")) el.setAttribute("aria-label", el.title);
    }
  };
  fix(document.body);
  new MutationObserver(ms => { for (const m of ms) m.addedNodes.forEach(fix); }).observe(document.body, { childList: true, subtree: true });
})();
