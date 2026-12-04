package app.buscompostela.santiago;

import android.content.Context;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;

/**
 * Próximos buses de una parada en la forma de la API de TUSSA ({ lineas: [{ id, sinoptico, nombre, estilo, minutosProximoPaso }] }),
 * a través de nuestro Worker. `api` es la base (".../santiago"); la petición es api + "/api/paradas/{id}".
 */
public final class StopApi {
    private StopApi() { }

    /** null si la parada no existe; lanza excepción si falla la red. */
    static JSONObject getStop(Context ctx, String api, int stopId) throws Exception {
        HttpResult r = get(api + "/api/paradas/" + stopId);
        if (r.code == 404 || r.code == 500) return null;
        if (r.code != 200) throw new Exception("HTTP " + r.code);
        return new JSONObject(r.body);
    }

    static final class HttpResult { int code; String body; }

    static HttpResult get(String u) throws Exception {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(u).openConnection();
            con.setConnectTimeout(9000);
            con.setReadTimeout(9000);
            con.setRequestProperty("Accept", "application/json");
            con.setRequestProperty("User-Agent", "BusCompostela-Android/1.3");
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
