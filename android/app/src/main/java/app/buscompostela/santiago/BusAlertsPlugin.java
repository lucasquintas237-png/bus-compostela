package app.buscompostela.santiago;

import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.service.quicksettings.TileService;

import androidx.core.content.pm.ShortcutInfoCompat;
import androidx.core.content.pm.ShortcutManagerCompat;
import androidx.core.graphics.drawable.IconCompat;

import java.util.ArrayList;
import java.util.List;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;

import androidx.core.app.NotificationManagerCompat;
import androidx.core.content.ContextCompat;

import com.getcapacitor.JSArray;
import com.getcapacitor.JSObject;
import com.getcapacitor.PermissionState;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;
import com.getcapacitor.annotation.Permission;
import com.getcapacitor.annotation.PermissionCallback;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/**
 * Puente JS ↔ Android para los avisos de llegada.
 *
 *   BusAlerts.start({ stopId, lineId, line, lineName, stopName, color, minutes, apiBase })
 *   BusAlerts.cancel({ id })      BusAlerts.list()
 */
@CapacitorPlugin(
    name = "BusAlerts",
    permissions = { @Permission(alias = "notifications", strings = { "android.permission.POST_NOTIFICATIONS" }) }
)
public class BusAlertsPlugin extends Plugin {

    /** Al abrir la app: si hay avisos guardados pero el servicio no corre (p. ej. tras actualizar), reanudarlo. */
    @Override
    public void load() {
        // Se hace 2 s después para no competir con el arranque de la app (WebView y primera pantalla)
        final Context ctx = getContext().getApplicationContext();
        new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
            AlertAlarmReceiver.scheduleAll(ctx);          // por si se perdieron las alarmas (p. ej. forzar detención)
            AlertAlarmReceiver.scheduleIncidents(ctx);
            if (BusAlertService.load(ctx).length() == 0) return;
            try {
                ContextCompat.startForegroundService(ctx, new Intent(ctx, BusAlertService.class));
            } catch (IllegalStateException ignored) { }
        }, 2000);
    }

    @PluginMethod
    public void start(PluginCall call) {
        if (Build.VERSION.SDK_INT >= 33 && getPermissionState("notifications") != PermissionState.GRANTED) {
            requestPermissionForAlias("notifications", call, "notificationsPermissionCallback");
            return;
        }
        doStart(call);
    }

    @PermissionCallback
    private void notificationsPermissionCallback(PluginCall call) {
        if (getPermissionState("notifications") == PermissionState.GRANTED) doStart(call);
        else call.reject("Sin permiso para mostrar notificaciones", "PERMISSION_DENIED");
    }

    private void doStart(PluginCall call) {
        Integer stopId = call.getInt("stopId");
        Integer lineId = call.getInt("lineId");
        Integer minutes = call.getInt("minutes");
        if (stopId == null || lineId == null || minutes == null || minutes < 0 || minutes > 60) {
            call.reject("Faltan datos del aviso");
            return;
        }
        Context ctx = getContext();
        String id = stopId + "-" + lineId;
        try {
            JSONObject a = new JSONObject();
            a.put("id", id);
            a.put("stopId", stopId);
            a.put("lineId", lineId);
            a.put("line", call.getString("line", "Bus"));
            a.put("lineName", call.getString("lineName", ""));
            a.put("stopName", call.getString("stopName", "tu parada"));
            a.put("color", call.getString("color", "#C8102E"));
            a.put("minutes", minutes);
            a.put("created", System.currentTimeMillis());
            a.put("last", call.getInt("current", -1));
            a.put("start", call.getInt("current", -1)); // minutos al crear el aviso (para la barra de progreso)
            Integer walk = call.getInt("walk");
            if (walk != null && walk >= 0) a.put("walk", walk);  // "Sal ya": minutos andando hasta la parada

            String api = call.getString("apiBase");
            if (api != null && api.startsWith("https://")) {
                BusAlertService.prefs(ctx).edit().putString("api", api).apply();
                a.put("api", api);   // la ciudad del aviso (Santiago, Vigo o A Coruña)
            }

            Intent i = new Intent(ctx, BusAlertService.class)
                .setAction(BusAlertService.ACTION_ADD)
                .putExtra("alert", a.toString());
            ContextCompat.startForegroundService(ctx, i);

            JSObject ret = new JSObject();
            ret.put("id", id);
            call.resolve(ret);
        } catch (JSONException | IllegalStateException e) {
            call.reject("No se pudo crear el aviso: " + e.getMessage());
        }
    }

    @PluginMethod
    public void cancel(PluginCall call) {
        String id = call.getString("id");
        Context ctx = getContext();
        Intent i = new Intent(ctx, BusAlertService.class);
        if (id == null) i.setAction(BusAlertService.ACTION_CANCEL_ALL);
        else i.setAction(BusAlertService.ACTION_CANCEL).putExtra("id", id);
        try {
            ctx.startService(i);
        } catch (IllegalStateException e) {
            // Si el servicio no puede arrancar, se borra directamente de la lista guardada
            BusAlertService.removeStored(ctx, id);
        }
        call.resolve();
    }

    // ---------- ajustes ----------

    /** Paleta Material You del sistema (Android 12+): tonos accent1-3 y neutral1-2 como "#rrggbb". */
    @PluginMethod
    public void getSystemColors(PluginCall call) {
        JSObject ret = new JSObject();
        if (Build.VERSION.SDK_INT < 31) {
            ret.put("supported", false);
            call.resolve(ret);
            return;
        }
        Context ctx = getContext();
        String[] palettes = { "accent1", "accent2", "accent3", "neutral1", "neutral2" };
        int[] tones = { 0, 10, 50, 100, 200, 300, 400, 500, 600, 700, 800, 900, 1000 };
        JSObject colors = new JSObject();
        for (String p : palettes) {
            for (int t : tones) {
                int resId = ctx.getResources().getIdentifier("system_" + p + "_" + t, "color", "android");
                if (resId == 0) continue;
                int c = ContextCompat.getColor(ctx, resId);
                colors.put(p + "_" + t, String.format("#%06X", 0xFFFFFF & c));
            }
        }
        ret.put("supported", true);
        ret.put("colors", colors);
        call.resolve(ret);
    }

    /** Estado de las notificaciones: permitidas y si Android 16 deja mostrarlas como Live Update. */
    @PluginMethod
    public void getNotificationStatus(PluginCall call) {
        Context ctx = getContext();
        NotificationManagerCompat nm = NotificationManagerCompat.from(ctx);
        JSObject ret = new JSObject();
        ret.put("enabled", nm.areNotificationsEnabled());
        ret.put("liveUpdatesSupported", Build.VERSION.SDK_INT >= 36);
        boolean promoted = false;
        try { promoted = Build.VERSION.SDK_INT >= 36 && nm.canPostPromotedNotifications(); } catch (Throwable ignored) { }
        ret.put("liveUpdates", promoted);
        call.resolve(ret);
    }

    /** Abre los ajustes de notificaciones de la app en Android. */
    @PluginMethod
    public void openNotificationSettings(PluginCall call) {
        Context ctx = getContext();
        Intent i;
        if (Build.VERSION.SDK_INT >= 26) {
            i = new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, ctx.getPackageName());
        } else {
            i = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:" + ctx.getPackageName()));
        }
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        try { ctx.startActivity(i); call.resolve(); }
        catch (Exception e) { call.reject("No se pudieron abrir los ajustes"); }
    }

    /** Versión de la app instalada. */
    @PluginMethod
    public void getAppInfo(PluginCall call) {
        JSObject ret = new JSObject();
        try {
            android.content.pm.PackageInfo pi = getContext().getPackageManager().getPackageInfo(getContext().getPackageName(), 0);
            ret.put("version", pi.versionName);
        } catch (Exception e) { ret.put("version", "?"); }
        ret.put("android", Build.VERSION.RELEASE);
        call.resolve(ret);
    }

    // ---------- widget de favoritas ----------

    /** La web envía sus favoritas (viven en localStorage) para que el widget nativo pueda leerlas. */
    @PluginMethod
    public void setFavorites(PluginCall call) {
        JSArray favs = call.getArray("favs");
        Context ctx = getContext();
        JSONArray clean = new JSONArray();
        if (favs != null) {
            for (int k = 0; k < favs.length(); k++) {
                JSONObject f = favs.optJSONObject(k);
                if (f == null || f.optInt("id", -1) < 0) continue;
                try {
                    JSONObject o = new JSONObject();
                    o.put("id", f.optInt("id"));
                    o.put("nombre", f.optString("nombre", ""));
                    clean.put(o);
                } catch (JSONException ignored) { }
            }
        }
        String old = FavsWidget.prefs(ctx).getString("favs", "[]");
        FavsWidget.prefs(ctx).edit().putString("favs", clean.toString()).apply();
        String api = call.getString("apiBase");
        if (api != null && api.startsWith("https://")) BusAlertService.prefs(ctx).edit().putString("api", api).apply();
        updateFavShortcuts(ctx, clean);   // barato; así existen también con las favoritas de antes
        if (!old.equals(clean.toString())) {
            FavsWidget.requestUpdate(ctx);
            if (Build.VERSION.SDK_INT >= 24) TileService.requestListeningState(ctx, new ComponentName(ctx, FavsTileService.class));
        }
        call.resolve();
    }

    /** Accesos directos del icono: las primeras favoritas (además de "Mapa" y "Cerca de mí", que son fijos). */
    static void updateFavShortcuts(Context ctx, JSONArray favs) {
        try {
            int max = Math.max(0, Math.min(3, ShortcutManagerCompat.getMaxShortcutCountPerActivity(ctx) - 2));
            List<ShortcutInfoCompat> list = new ArrayList<>();
            for (int k = 0; k < favs.length() && list.size() < max; k++) {
                JSONObject f = favs.optJSONObject(k);
                if (f == null) continue;
                int id = f.optInt("id");
                String name = f.optString("nombre", "Parada " + id);
                String shortName = name.replaceAll("\\s*\\(.*\\)\\s*", " ").trim();
                if (shortName.isEmpty()) shortName = name;
                Intent i = new Intent(ctx, MainActivity.class).setAction(Intent.ACTION_VIEW)
                    .putExtra(MainActivity.EXTRA_ROUTE, "#/parada/" + id);
                list.add(new ShortcutInfoCompat.Builder(ctx, "parada-" + id)
                    .setShortLabel(shortName.length() > 24 ? shortName.substring(0, 23) + "…" : shortName)
                    .setLongLabel(name.length() > 45 ? name.substring(0, 44) + "…" : name)
                    .setIcon(IconCompat.createWithResource(ctx, R.drawable.sc_stop))
                    .setIntent(i)
                    .setRank(k)
                    .build());
            }
            ShortcutManagerCompat.setDynamicShortcuts(ctx, list);
        } catch (Exception ignored) { }
    }

    /** Android 13+: pedir al sistema añadir el mosaico de ajustes rápidos. */
    @PluginMethod
    public void addQuickTile(PluginCall call) {
        if (Build.VERSION.SDK_INT < 33) { call.reject("Necesita Android 13 o posterior", "UNSUPPORTED"); return; }
        Context ctx = getContext();
        android.app.StatusBarManager sbm = ctx.getSystemService(android.app.StatusBarManager.class);
        sbm.requestAddTileService(new ComponentName(ctx, FavsTileService.class), ctx.getString(R.string.tile_label),
            android.graphics.drawable.Icon.createWithResource(ctx, R.drawable.ic_stat_bus), ctx.getMainExecutor(), result -> {
                JSObject ret = new JSObject();
                // 0 = no añadido, 1 = ya estaba, 2 = añadido
                ret.put("result", result);
                call.resolve(ret);
            });
    }

    /** Ruta pendiente que pidió abrir el widget (arranque en frío). */
    @PluginMethod
    public void consumeRoute(PluginCall call) {
        String r = MainActivity.pendingRoute;
        MainActivity.pendingRoute = null;
        JSObject ret = new JSObject();
        ret.put("route", r);
        call.resolve(ret);
    }

    /** Al salir de la app, refrescar el widget para que la pantalla de inicio tenga tiempos recientes. */
    @Override
    protected void handleOnPause() {
        super.handleOnPause();
        FavsWidget.requestUpdate(getContext());
    }

    // ---------- avisos programados (se repiten por días y hora) ----------

    /** BusAlerts.schedule({ stopId, lineId, line, lineName, stopName, color, minutes, walk?, days:[1..7], hour, minute }) */
    @PluginMethod
    public void schedule(PluginCall call) {
        if (Build.VERSION.SDK_INT >= 33 && getPermissionState("notifications") != PermissionState.GRANTED) {
            requestPermissionForAlias("notifications", call, "schedulePermissionCallback");
            return;
        }
        doSchedule(call);
    }

    @PermissionCallback
    private void schedulePermissionCallback(PluginCall call) {
        if (getPermissionState("notifications") == PermissionState.GRANTED) doSchedule(call);
        else call.reject("Sin permiso para mostrar notificaciones", "PERMISSION_DENIED");
    }

    private void doSchedule(PluginCall call) {
        Integer stopId = call.getInt("stopId"), lineId = call.getInt("lineId"), minutes = call.getInt("minutes");
        Integer hour = call.getInt("hour"), minute = call.getInt("minute");
        JSArray days = call.getArray("days");
        if (stopId == null || lineId == null || minutes == null || hour == null || minute == null || days == null || days.length() == 0
            || hour < 0 || hour > 23 || minute < 0 || minute > 59 || minutes < 0 || minutes > 60) {
            call.reject("Faltan datos del aviso programado");
            return;
        }
        Context ctx = getContext();
        try {
            String id = "p" + stopId + "-" + lineId + "-" + hour + "-" + minute;
            JSONObject s = new JSONObject();
            s.put("id", id);
            s.put("stopId", stopId);
            s.put("lineId", lineId);
            s.put("line", call.getString("line", "Bus"));
            s.put("lineName", call.getString("lineName", ""));
            s.put("stopName", call.getString("stopName", "tu parada"));
            s.put("color", call.getString("color", "#C8102E"));
            s.put("minutes", minutes);
            Integer walk = call.getInt("walk");
            if (walk != null && walk >= 0) s.put("walk", walk);
            JSONArray ds = new JSONArray();
            for (int k = 0; k < days.length(); k++) { int d = days.optInt(k); if (d >= 1 && d <= 7) ds.put(d); }
            s.put("days", ds);
            s.put("hour", hour);
            s.put("minute", minute);
            s.put("enabled", true);
            String api = call.getString("apiBase");
            if (api != null && api.startsWith("https://")) { BusAlertService.prefs(ctx).edit().putString("api", api).apply(); s.put("api", api); }

            JSONArray all = AlertAlarmReceiver.loadSchedules(ctx), out = new JSONArray();
            for (int k = 0; k < all.length(); k++) { JSONObject o = all.optJSONObject(k); if (o != null && !id.equals(o.optString("id"))) out.put(o); }
            out.put(s);
            AlertAlarmReceiver.saveSchedules(ctx, out);
            AlertAlarmReceiver.scheduleAll(ctx);

            JSObject ret = new JSObject();
            ret.put("id", id);
            ret.put("next", AlertAlarmReceiver.nextTrigger(s, System.currentTimeMillis()));
            call.resolve(ret);
        } catch (JSONException e) {
            call.reject("No se pudo programar el aviso: " + e.getMessage());
        }
    }

    @PluginMethod
    public void listSchedules(PluginCall call) {
        JSONArray a = AlertAlarmReceiver.loadSchedules(getContext());
        JSArray out = new JSArray();
        long now = System.currentTimeMillis();
        for (int k = 0; k < a.length(); k++) {
            JSONObject o = a.optJSONObject(k);
            if (o == null) continue;
            try { o.put("next", AlertAlarmReceiver.nextTrigger(o, now)); } catch (JSONException ignored) { }
            out.put(o);
        }
        JSObject ret = new JSObject();
        ret.put("schedules", out);
        call.resolve(ret);
    }

    @PluginMethod
    public void cancelSchedule(PluginCall call) {
        String id = call.getString("id");
        Context ctx = getContext();
        if (id != null) {
            AlertAlarmReceiver.cancelAlarm(ctx, id);
            JSONArray all = AlertAlarmReceiver.loadSchedules(ctx), out = new JSONArray();
            for (int k = 0; k < all.length(); k++) { JSONObject o = all.optJSONObject(k); if (o != null && !id.equals(o.optString("id"))) out.put(o); }
            AlertAlarmReceiver.saveSchedules(ctx, out);
        }
        call.resolve();
    }

    // ---------- incidencias de tus líneas ----------

    /** BusAlerts.setWatch({ enabled, lines:["L6","L8"], lang, apiBase }) */
    @PluginMethod
    public void setWatch(PluginCall call) {
        boolean enabled = Boolean.TRUE.equals(call.getBoolean("enabled", false));
        if (enabled && Build.VERSION.SDK_INT >= 33 && getPermissionState("notifications") != PermissionState.GRANTED) {
            requestPermissionForAlias("notifications", call, "watchPermissionCallback");
            return;
        }
        doWatch(call, enabled);
    }

    @PermissionCallback
    private void watchPermissionCallback(PluginCall call) {
        if (getPermissionState("notifications") == PermissionState.GRANTED) doWatch(call, true);
        else call.reject("Sin permiso para mostrar notificaciones", "PERMISSION_DENIED");
    }

    private void doWatch(PluginCall call, boolean enabled) {
        Context ctx = getContext().getApplicationContext();
        JSArray lines = call.getArray("lines");
        android.content.SharedPreferences.Editor ed = BusAlertService.prefs(ctx).edit()
            .putBoolean("watchOn", enabled)
            .putString("watchLines", lines != null ? lines.toString() : "[]")
            .putString("watchLang", call.getString("lang", "es"));
        String api = call.getString("apiBase");
        if (api != null && api.startsWith("https://")) ed.putString("api", api);
        ed.apply();
        AlertAlarmReceiver.scheduleIncidents(ctx);
        // la primera vez memoriza las incidencias actuales (para avisar solo de las nuevas)
        if (enabled && !BusAlertService.prefs(ctx).getBoolean("incidentsSeeded", false))
            new Thread(() -> AlertAlarmReceiver.checkIncidents(ctx)).start();
        call.resolve();
    }

    @PluginMethod
    public void list(PluginCall call) {
        JSONArray a = BusAlertService.load(getContext());
        JSArray out = new JSArray();
        for (int k = 0; k < a.length(); k++) {
            JSONObject o = a.optJSONObject(k);
            if (o != null) out.put(o);
        }
        JSObject ret = new JSObject();
        ret.put("alerts", out);
        call.resolve(ret);
    }
}
