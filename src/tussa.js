/**
 * Proveedor de datos de Santiago: API interna de la app MáisBus (TUSSA).
 *
 * Todo lo específico de TUSSA está aquí. Cuando la nueva red Stela (A/BUS) publique su API o GTFS,
 * basta con escribir otro módulo con la misma forma (id, name, source, upstream, resolve) que
 * devuelva los datos con la estructura de TUSSA, y cambiar el import de worker.js.
 */
import { TTL, ID } from "./common.js";

const LANGS = new Set(["es", "gl", "en"]);

/** Traduce una ruta pública a la petición equivalente en TUSSA, o null si no está permitida. */
export function resolve(url) {
  const p = url.pathname.replace(/\/+$/, "").split("/").slice(2); // quita "", "api"
  const q = url.searchParams;
  const lang = LANGS.has(q.get("lang")) ? q.get("lang") : "es";
  const get = (path, ttl) => ({ method: "GET", path, ttl });
  const post = (path, body, ttl) => ({ method: "POST", path, body, ttl });

  switch (p[0]) {
    case "paradas":
      if (p.length === 1) return post("/paradas", { nombre: "" }, TTL.day);
      if (p.length === 2 && p[1] === "buscar") {
        const text = (q.get("q") || "").trim();
        if (!text || text.length > 60) return null;
        return post("/paradas", { nombre: text }, TTL.hour);
      }
      if (p.length === 2 && ID.test(p[1])) return get(`/paradas/${p[1]}`, TTL.live);
      return null;
    case "cerca": {
      const lat = Number(q.get("lat")), lon = Number(q.get("lon"));
      // Solo coordenadas razonables alrededor de Santiago de Compostela
      if (!(lat > 42.7 && lat < 43.05 && lon > -8.75 && lon < -8.35)) return null;
      return post(`/paradas/${lat.toFixed(5)}/${lon.toFixed(5)}`, {}, TTL.short);
    }
    case "lineas":
      if (p.length === 1) return get("/lineas", TTL.hour);
      if (!ID.test(p[1] || "")) return null;
      if (p.length === 2) return get(`/lineas/${p[1]}?lang=${lang}`, TTL.hour);
      if (p.length === 3 && p[2] === "trayectos") return get(`/lineas/${p[1]}/trayectos`, TTL.day);
      if (p.length === 4 && p[2] === "parada" && ID.test(p[3])) return get(`/lineas/${p[1]}/parada/${p[3]}`, TTL.live);
      return null;
    case "trayectos":
      if (p.length === 3 && ID.test(p[1]) && p[2] === "paradas") return get(`/trayectos/${p[1]}/paradas`, TTL.day);
      return null;
    case "incidencias":
      if (p.length === 1) return get(`/incidencias?lang=${lang}`, TTL.short);
      return null;
    case "lugares-interes":
      if (p.length === 1) return get("/lugares-interes", TTL.day);
      if (p.length === 2 && ID.test(p[1])) return get(`/lugares-interes/${p[1]}`, TTL.day);
      return null;
  }
  return null;
}

export const PROVIDER = {
  id: "tussa",
  name: "TUSSA",
  source: "API interna de la app MáisBus (TUSSA, Santiago de Compostela)",
  upstream: "https://app.tussa.org/tussa/api",
  resolve,
};
