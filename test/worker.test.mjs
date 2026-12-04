// Tests del Worker sin red: se simulan fetch() y la caché de Cloudflare.
// Ejecutar: npm test
import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import worker from "../src/worker.js";
import { resolve } from "../src/tussa.js";

// --- simulación de la caché del edge y de las respuestas de TUSSA ---
const store = new Map();
globalThis.caches = { default: {
  match: async req => { const r = store.get(req.url); return r ? r.clone() : undefined; },
  put: async (req, res) => { store.set(req.url, res); },
} };
let calls = [], upstream = () => new Response("[]");
globalThis.fetch = async (url, opt = {}) => { calls.push({ url: String(url), ...opt }); return upstream(String(url), opt); };
const ctx = { waitUntil: p => p };
const env = { ASSETS: { fetch: async () => new Response("asset") }, AVISO_RED: "" };
const get = (path, e = env) => worker.fetch(new Request("https://bus.test" + path), e, ctx);
const STOPS = Array.from({ length: 700 }, (_, i) => ({ id: i + 1, nombre: "Parada " + (i + 1) }));

beforeEach(() => { store.clear(); calls = []; upstream = () => new Response("[]"); });

test("resolve: traduce rutas públicas a TUSSA", () => {
  const r = p => resolve(new URL("https://x" + p));
  assert.deepEqual(r("/api/paradas/123"), { method: "GET", path: "/paradas/123", ttl: 15 });
  assert.equal(r("/api/paradas/buscar?q=galicia").body.nombre, "galicia");
  assert.equal(r("/api/lineas/6?lang=gl").path, "/lineas/6?lang=gl");
  assert.equal(r("/api/lineas/6?lang=fr").path, "/lineas/6?lang=es", "idioma no válido → es");
  assert.equal(r("/api/lineas/6/parada/77").path, "/lineas/6/parada/77");
  assert.equal(r("/api/cerca?lat=42.88&lon=-8.54").path, "/paradas/42.88000/-8.54000");
});

test("resolve: rechaza rutas y parámetros no permitidos", () => {
  const r = p => resolve(new URL("https://x" + p));
  for (const p of ["/api/paradas/abc", "/api/paradas/1234567", "/api/cerca?lat=40&lon=-3", "/api/paradas/buscar?q=",
    "/api/lineas/1/borrar", "/api/admin", "/api/trayectos/1"]) assert.equal(r(p), null, p);
});

test("GET /api lista los endpoints, incluido /api/estado", async () => {
  const j = await (await get("/api")).json();
  assert.ok(j.endpoints.some(e => e.route === "GET /api/estado"));
  assert.equal(calls.length, 0);
});

test("proxy: devuelve los datos de TUSSA con CORS y caché", async () => {
  upstream = () => new Response(JSON.stringify({ id: 5, lineas: [] }), { headers: { "Content-Type": "application/json" } });
  const r = await get("/api/paradas/5");
  assert.equal(r.status, 200);
  assert.equal(r.headers.get("access-control-allow-origin"), "*");
  assert.match(r.headers.get("cache-control"), /s-maxage=15/);
  assert.deepEqual(await r.json(), { id: 5, lineas: [] });
  assert.equal(calls[0].url, "https://app.tussa.org/tussa/api/paradas/5");
  await get("/api/paradas/5");
  assert.equal(calls.length, 1, "la segunda petición sale de la caché");
});

test("/santiago/api es un alias de /api", async () => {
  upstream = () => new Response("[]");
  assert.equal((await get("/santiago/api/lineas")).status, 200);
  assert.equal(calls[0].url, "https://app.tussa.org/tussa/api/lineas");
});

test("proxy: 500 de TUSSA → 404; otros errores → 502; sin red → 502", async () => {
  upstream = () => new Response("", { status: 500 });
  assert.equal((await get("/api/paradas/9")).status, 404);
  store.clear(); upstream = () => new Response("", { status: 503 });
  assert.equal((await get("/api/paradas/9")).status, 502);
  store.clear(); upstream = () => { throw new Error("offline"); };
  assert.equal((await get("/api/paradas/9")).status, 502);
});

test("solo GET; OPTIONS para CORS", async () => {
  const post = await worker.fetch(new Request("https://bus.test/api/lineas", { method: "POST" }), env, ctx);
  assert.equal(post.status, 405);
  const opt = await worker.fetch(new Request("https://bus.test/api/lineas", { method: "OPTIONS" }), env, ctx);
  assert.equal(opt.status, 204);
});

test("/api/estado: ok cuando TUSSA devuelve las paradas", async () => {
  upstream = () => new Response(JSON.stringify(STOPS));
  const j = await (await get("/api/estado")).json();
  assert.equal(j.ok, true); assert.equal(j.paradas, 700); assert.equal(j.proveedor, "tussa"); assert.equal(j.aviso, undefined);
});

test("/api/estado: no ok si TUSSA falla o devuelve casi nada (cambio a Stela)", async () => {
  upstream = () => new Response("[]");
  assert.equal((await (await get("/api/estado")).json()).ok, false);
  store.clear(); upstream = () => new Response("", { status: 404 });
  const j = await (await get("/api/estado")).json();
  assert.equal(j.ok, false); assert.equal(j.detalle, "HTTP 404");
});

test("/api/estado incluye el aviso configurado en AVISO_RED", async () => {
  upstream = () => new Response(JSON.stringify(STOPS));
  const j = await (await get("/api/estado", { ...env, AVISO_RED: " La red Stela empieza el lunes " })).json();
  assert.equal(j.aviso, "La red Stela empieza el lunes");
});

test("Vigo y A Coruña ya no existen; el resto va a los archivos estáticos", async () => {
  assert.equal(await (await get("/vigo/api/paradas")).text(), "asset");
  assert.equal(await (await get("/coruna/api")).text(), "asset");
  assert.equal(calls.length, 0);
});

test("ruta a pie: valida coordenadas", async () => {
  assert.equal((await get("/api/ruta?from=40,-3&to=42.88,-8.54")).status, 400);
});
