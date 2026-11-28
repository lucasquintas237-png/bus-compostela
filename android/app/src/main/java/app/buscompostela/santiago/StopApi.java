package app.buscompostela.santiago;

import android.content.Context;
import android.content.SharedPreferences;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * Próximos buses de una parada en la forma de la API de TUSSA ({ lineas: [{ id, sinoptico, nombre, estilo, minutosProximoPaso }] }),
 * sea cual sea la ciudad. `api` es la base de la ciudad: ".../api" de Santiago se forma como api + "/api/…".
 *  - Santiago y Vigo: a través de nuestro Worker.
 *  - A Coruña: iTranvías limita las IP de Cloudflare, así que el tiempo real se pide directamente desde el móvil
 *    (como la app oficial) y los datos de las líneas (estáticos) al Worker.
 */
public final class StopApi {
    private StopApi() { }

    static final String ITRANVIAS = "https://itranvias.com/queryitr_v3.php";

    static boolean isCoruna(String api) { return api != null && api.replaceAll("/+$", "").endsWith("/coruna"); }

    /** null si la parada no existe; lanza excepción si falla la red. */
    static JSONObject getStop(Context ctx, String api, int stopId) throws Exception {
        if (isCoruna(api)) return corunaStop(ctx, api, stopId);
        HttpResult r = get(api + "/api/paradas/" + stopId);
        if (r.code == 404 || r.code == 500) return null;
        if (r.code != 200) throw new Exception("HTTP " + r.code);
        return new JSONObject(r.body);
    }

    private static JSONObject corunaStop(Context ctx, String api, int stopId) throws Exception {
        HttpResult r = get(ITRANVIAS + "?func=0&dato=" + stopId);
        if (r.code != 200) throw new Exception("HTTP " + r.code);
        JSONObject j = new JSONObject(r.body);
        if (!"OK".equals(j.optString("resultado"))) throw new Exception("itranvias");
        JSONObject lines = corunaLines(ctx, api);
        JSONArray out = new JSONArray();
        JSONObject buses = j.optJSONObject("buses");
        JSONArray ls = buses != null ? buses.optJSONArray("lineas") : null;
        if (ls != null) for (int k = 0; k < ls.length(); k++) {
            JSONObject x = ls.optJSONObject(k);
            if (x == null) continue;
            JSONArray bs = x.optJSONArray("buses");
            int best = Integer.MAX_VALUE, meters = -1;
            if (bs != null) for (int b = 0; b < bs.length(); b++) {
                JSONObject bus = bs.optJSONObject(b);
                if (bus == null) continue;
                String t = bus.optString("tiempo", "");
                int m = t.contains("<") ? 0 : parseIntSafe(t);
                if (m >= 0 && m < best) { best = m; meters = bus.optInt("distancia", -1); }
            }
            if (best == Integer.MAX_VALUE) continue;
            String id = String.valueOf(x.opt("linea"));
            JSONObject info = lines != null ? lines.optJSONObject(id) : null;
            JSONObject o = new JSONObject();
            o.put("id", parseIntSafe(id));
            o.put("sinoptico", info != null ? info.optString("sinoptico", id) : id);
            o.put("nombre", info != null ? info.optString("nombre", "") : "");
            o.put("estilo", info != null ? info.optString("estilo", "#607d8b") : "#607d8b");
            o.put("minutosProximoPaso", best);
            o.put("metros", meters);
            out.put(o);
        }
        JSONObject stop = new JSONObject();
        stop.put("id", stopId);
        stop.put("lineas", out);
        return stop;
    }

    /** Mapa id de línea → {sinoptico, nombre, estilo} de A Coruña (estático; se guarda un día). */
    private static JSONObject corunaLines(Context ctx, String api) {
        SharedPreferences p = BusAlertService.prefs(ctx);
        long t = p.getLong("corunaLinesAt", 0);
        String cached = p.getString("corunaLines", null);
        if (cached != null && System.currentTimeMillis() - t < 86_400_000L) {
            try { return new JSONObject(cached); } catch (Exception ignored) { }
        }
        try {
            HttpResult r = get(api + "/api/lineas");
            if (r.code == 200) {
                JSONArray a = new JSONArray(r.body);
                JSONObject m = new JSONObject();
                for (int k = 0; k < a.length(); k++) {
                    JSONObject l = a.optJSONObject(k);
                    if (l == null) continue;
                    JSONObject o = new JSONObject();
                    o.put("sinoptico", l.optString("sinoptico"));
                    o.put("nombre", l.optString("nombre"));
                    o.put("estilo", l.optString("estilo"));
                    m.put(String.valueOf(l.opt("id")), o);
                }
                p.edit().putString("corunaLines", m.toString()).putLong("corunaLinesAt", System.currentTimeMillis()).apply();
                return m;
            }
        } catch (Exception ignored) { }
        try { return cached != null ? new JSONObject(cached) : null; } catch (Exception e) { return null; }
    }

    private static int parseIntSafe(String s) { try { return Integer.parseInt(s.trim()); } catch (Exception e) { return -1; } }

    static final class HttpResult { int code; String body; }

    static HttpResult get(String u) throws Exception {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(u).openConnection();
            con.setConnectTimeout(9000);
            con.setReadTimeout(9000);
            con.setRequestProperty("Accept", "application/json");
            con.setRequestProperty("User-Agent", "BusGalicia-Android/1.3");
            HttpResult r = new HttpResult();
            r.code = con.getResponseCode();
            if (r.code == 200) {
                InputStream in = con.getInputStream();
                ByteArrayOutputStream buf = new ByteArrayOutputStream();
                byte[] b = new byte[8192]; int n;
                while ((n = in.read(b)) > 0) buf.write(b, 0, n);
                r.body = buf.toString(StandardCharsets.UTF_8.name());
            }
            return r;
        } finally {
            if (con != null) con.disconnect();
        }
    }
}
