package app.buscompostela.santiago;

import android.app.PendingIntent;
import android.appwidget.AppWidgetManager;
import android.appwidget.AppWidgetProvider;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.os.Build;
import android.view.View;
import android.widget.RemoteViews;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Date;
import java.util.List;
import java.util.Locale;

/**
 * Widget "Paradas favoritas": muestra hasta 3 paradas favoritas con sus 3 próximos buses.
 * Las favoritas las sincroniza la app (BusAlertsPlugin.setFavorites) en SharedPreferences.
 * Se actualiza: al tocar ⟳, al salir de la app, cada 30 min (mínimo de Android) y desde el servicio de avisos.
 */
public class FavsWidget extends AppWidgetProvider {

    public static final String ACTION_REFRESH = "app.buscompostela.santiago.WIDGET_REFRESH";
    static final int MAX_ROWS = 3, MAX_CHIPS = 3;
    static final int[] ROWS = { R.id.w_row0, R.id.w_row1, R.id.w_row2 };
    static final int[] NAMES = { R.id.w_name0, R.id.w_name1, R.id.w_name2 };
    static final int[] NONES = { R.id.w_none0, R.id.w_none1, R.id.w_none2 };
    static final int[][] CHIPS = {
        { R.id.w_c0_0, R.id.w_c0_1, R.id.w_c0_2 },
        { R.id.w_c1_0, R.id.w_c1_1, R.id.w_c1_2 },
        { R.id.w_c2_0, R.id.w_c2_1, R.id.w_c2_2 },
    };

    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("bus_widget", Context.MODE_PRIVATE); }

    /** Pide una actualización de todos los widgets (si hay alguno en la pantalla de inicio). */
    public static void requestUpdate(Context ctx) {
        int[] ids = AppWidgetManager.getInstance(ctx).getAppWidgetIds(new ComponentName(ctx, FavsWidget.class));
        if (ids == null || ids.length == 0) return;
        Intent i = new Intent(ctx, FavsWidget.class).setAction(ACTION_REFRESH);
        ctx.sendBroadcast(i);
    }

    @Override
    public void onReceive(Context ctx, Intent intent) {
        String a = intent.getAction();
        if (AppWidgetManager.ACTION_APPWIDGET_UPDATE.equals(a) || ACTION_REFRESH.equals(a)) {
            final PendingResult pr = goAsync();
            final Context app = ctx.getApplicationContext();
            new Thread(() -> {
                try { render(app, ACTION_REFRESH.equals(a)); }
                catch (Throwable ignored) { }
                finally { pr.finish(); }
            }).start();
            return;
        }
        super.onReceive(ctx, intent);
    }

    // ---------- pintar ----------
    static void render(Context ctx, boolean showLoading) {
        AppWidgetManager mgr = AppWidgetManager.getInstance(ctx);
        int[] ids = mgr.getAppWidgetIds(new ComponentName(ctx, FavsWidget.class));
        if (ids == null || ids.length == 0) return;

        JSONArray favs;
        try { favs = new JSONArray(prefs(ctx).getString("favs", "[]")); } catch (Exception e) { favs = new JSONArray(); }

        if (showLoading) {
            RemoteViews loading = base(ctx);
            loading.setTextViewText(R.id.w_updated, "Actualizando…");
            mgr.partiallyUpdateAppWidget(ids, loading);
        }

        RemoteViews v = base(ctx);
        if (favs.length() == 0) {
            v.setViewVisibility(R.id.w_empty, View.VISIBLE);
            for (int r = 0; r < MAX_ROWS; r++) v.setViewVisibility(ROWS[r], View.GONE);
            v.setTextViewText(R.id.w_updated, "");
            mgr.updateAppWidget(ids, v);
            return;
        }
        v.setViewVisibility(R.id.w_empty, View.GONE);

        String api = BusAlertService.prefs(ctx).getString("api", BusAlertService.DEFAULT_API);
        boolean anyOk = false;
        for (int r = 0; r < MAX_ROWS; r++) {
            JSONObject f = r < favs.length() ? favs.optJSONObject(r) : null;
            if (f == null) { v.setViewVisibility(ROWS[r], View.GONE); continue; }
            int stopId = f.optInt("id");
            v.setViewVisibility(ROWS[r], View.VISIBLE);
            v.setTextViewText(NAMES[r], f.optString("nombre", "Parada " + stopId));
            v.setOnClickPendingIntent(ROWS[r], openApp(ctx, "#/parada/" + stopId, 100 + stopId));

            List<JSONObject> buses = fetchBuses(api, stopId);
            for (int c = 0; c < MAX_CHIPS; c++) v.setViewVisibility(CHIPS[r][c], View.GONE);
            if (buses == null) {
                v.setViewVisibility(NONES[r], View.VISIBLE);
                v.setTextViewText(NONES[r], "Sin conexión");
                continue;
            }
            anyOk = true;
            if (buses.isEmpty()) {
                v.setViewVisibility(NONES[r], View.VISIBLE);
                v.setTextViewText(NONES[r], "Sin buses próximos");
                continue;
            }
            v.setViewVisibility(NONES[r], View.GONE);
            for (int c = 0; c < MAX_CHIPS && c < buses.size(); c++) {
                JSONObject b = buses.get(c);
                int m = b.optInt("minutosProximoPaso", 0);
                int col = parseColor(b.optString("estilo"));
                int id = CHIPS[r][c];
                v.setViewVisibility(id, View.VISIBLE);
                v.setTextViewText(id, b.optString("sinoptico") + "  " + (m <= 0 ? "ya" : m + "′"));
                v.setTextColor(id, onColor(col));
                if (Build.VERSION.SDK_INT >= 31) v.setColorStateList(id, "setBackgroundTintList", ColorStateList.valueOf(col));
                else v.setInt(id, "setBackgroundColor", col);
            }
        }
        v.setTextViewText(R.id.w_updated, anyOk ? new SimpleDateFormat("HH:mm", Locale.getDefault()).format(new Date()) : "Sin conexión");
        mgr.updateAppWidget(ids, v);
    }

    /** Vistas comunes: título, botón ⟳ y apertura de la app. */
    static RemoteViews base(Context ctx) {
        RemoteViews v = new RemoteViews(ctx.getPackageName(), R.layout.widget_favs);
        Intent refresh = new Intent(ctx, FavsWidget.class).setAction(ACTION_REFRESH);
        v.setOnClickPendingIntent(R.id.w_refresh,
            PendingIntent.getBroadcast(ctx, 1, refresh, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        v.setOnClickPendingIntent(R.id.w_title, openApp(ctx, "#/", 2));
        v.setOnClickPendingIntent(R.id.w_empty, openApp(ctx, "#/", 3));
        return v;
    }

    static PendingIntent openApp(Context ctx, String route, int rc) {
        Intent i = new Intent(ctx, MainActivity.class)
            .putExtra(MainActivity.EXTRA_ROUTE, route)
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(ctx, rc, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    /** Próximos buses de una parada ordenados por minutos; null si falla la red. */
    static List<JSONObject> fetchBuses(String api, int stopId) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(api + "/api/paradas/" + stopId).openConnection();
            con.setConnectTimeout(8000);
            con.setReadTimeout(8000);
            con.setRequestProperty("Accept", "application/json");
            con.setRequestProperty("User-Agent", "BusCompostela-Widget/1.0");
            if (con.getResponseCode() != 200) return null;
            InputStream in = con.getInputStream();
            ByteArrayOutputStream buf = new ByteArrayOutputStream();
            byte[] b = new byte[4096]; int n;
            while ((n = in.read(b)) > 0) buf.write(b, 0, n);
            JSONArray lineas = new JSONObject(buf.toString(StandardCharsets.UTF_8.name())).optJSONArray("lineas");
            List<JSONObject> out = new ArrayList<>();
            if (lineas != null) for (int k = 0; k < lineas.length(); k++) { JSONObject o = lineas.optJSONObject(k); if (o != null) out.add(o); }
            Collections.sort(out, (x, y) -> Integer.compare(x.optInt("minutosProximoPaso"), y.optInt("minutosProximoPaso")));
            return out;
        } catch (Exception e) {
            return null;
        } finally {
            if (con != null) con.disconnect();
        }
    }

    static int parseColor(String hex) {
        try {
            if (hex != null && hex.matches("#[0-9a-fA-F]{3}")) hex = "#" + hex.charAt(1) + hex.charAt(1) + hex.charAt(2) + hex.charAt(2) + hex.charAt(3) + hex.charAt(3);
            return Color.parseColor(hex);
        } catch (Exception e) { return Color.parseColor("#777777"); }
    }

    /** Texto blanco o negro según el contraste con el color de la línea (WCAG). */
    static int onColor(int c) {
        double[] ch = { Color.red(c) / 255.0, Color.green(c) / 255.0, Color.blue(c) / 255.0 };
        for (int i = 0; i < 3; i++) ch[i] = ch[i] <= 0.03928 ? ch[i] / 12.92 : Math.pow((ch[i] + 0.055) / 1.055, 2.4);
        double L = 0.2126 * ch[0] + 0.7152 * ch[1] + 0.0722 * ch[2];
        return (1.05 / (L + 0.05)) >= ((L + 0.05) / 0.05) ? Color.WHITE : Color.parseColor("#141414");
    }
}
