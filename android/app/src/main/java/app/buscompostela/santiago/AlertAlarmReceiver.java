package app.buscompostela.santiago;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.os.Build;
import android.os.SystemClock;
import android.text.Html;

import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;
import androidx.core.content.ContextCompat;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.Calendar;
import java.util.HashSet;
import java.util.Set;

/**
 * Alarmas de la app (no exportado: solo lo llaman nuestros PendingIntent):
 *  - ACTION_FIRE: llega la hora de un aviso programado ("L-V a las 8:10") → lo activa en BusAlertService.
 *  - ACTION_INCIDENTS: cada ~2 h mira si TUSSA ha publicado incidencias nuevas en tus líneas.
 */
public class AlertAlarmReceiver extends BroadcastReceiver {

    static final String ACTION_FIRE = "app.buscompostela.santiago.SCHEDULE_FIRE";
    static final String ACTION_INCIDENTS = "app.buscompostela.santiago.CHECK_INCIDENTS";
    static final String CH_INCIDENTS = "bus_incidents";
    static final long INCIDENTS_EVERY = 2L * 60 * 60 * 1000;

    // ---------------- almacenamiento ----------------
    static SharedPreferences prefs(Context c) { return BusAlertService.prefs(c); }

    static synchronized JSONArray loadSchedules(Context c) {
        try { return new JSONArray(prefs(c).getString("schedules", "[]")); }
        catch (JSONException e) { return new JSONArray(); }
    }

    static synchronized void saveSchedules(Context c, JSONArray a) { prefs(c).edit().putString("schedules", a.toString()).apply(); }

    static JSONObject find(JSONArray a, String id) {
        for (int k = 0; k < a.length(); k++) {
            JSONObject o = a.optJSONObject(k);
            if (o != null && o.optString("id").equals(id)) return o;
        }
        return null;
    }

    // ---------------- recepción ----------------
    @Override
    public void onReceive(Context c, Intent i) {
        String action = i.getAction();
        if (ACTION_FIRE.equals(action)) {
            fire(c, i.getStringExtra("id"));
            scheduleAll(c);
        } else if (ACTION_INCIDENTS.equals(action)) {
            final PendingResult pr = goAsync();
            new Thread(() -> { try { checkIncidents(c.getApplicationContext()); } finally { pr.finish(); } }).start();
        }
    }

    /** Activa ahora el aviso de un horario programado. */
    static void fire(Context c, String id) {
        JSONObject s = find(loadSchedules(c), id);
        if (s == null || !s.optBoolean("enabled", true)) return;
        try {
            JSONObject a = new JSONObject();
            a.put("id", s.optInt("stopId") + "-" + s.optInt("lineId"));
            for (String k : new String[] { "stopId", "lineId", "line", "lineName", "stopName", "color", "minutes", "walk", "api" })
                if (s.has(k)) a.put(k, s.get(k));
            a.put("created", System.currentTimeMillis());
            a.put("last", -1);
            a.put("start", -1);
            a.put("scheduled", true);
            Intent si = new Intent(c, BusAlertService.class).setAction(BusAlertService.ACTION_ADD).putExtra("alert", a.toString());
            ContextCompat.startForegroundService(c, si);   // permitido: lo lanza una alarma exacta
        } catch (Exception e) {
            // Si Android no deja arrancarlo en segundo plano, al menos avisar para abrir la app
            notify(c, 4000 + Math.abs(id.hashCode() % 1000), "Aviso programado del " + s.optString("line"),
                "Toca para activar el aviso en " + s.optString("stopName"), null, "#/avisos");
        }
    }

    // ---------------- programación de alarmas ----------------
    /** Próximo momento (ms) de un horario, o -1 si no tiene días. days usa Calendar.DAY_OF_WEEK (1 = domingo). */
    static long nextTrigger(JSONObject s, long now) {
        JSONArray days = s.optJSONArray("days");
        if (days == null || days.length() == 0) return -1;
        Set<Integer> ds = new HashSet<>();
        for (int k = 0; k < days.length(); k++) ds.add(days.optInt(k));
        Calendar cal = Calendar.getInstance();
        cal.setTimeInMillis(now);
        cal.set(Calendar.HOUR_OF_DAY, s.optInt("hour"));
        cal.set(Calendar.MINUTE, s.optInt("minute"));
        cal.set(Calendar.SECOND, 0);
        cal.set(Calendar.MILLISECOND, 0);
        for (int d = 0; d < 8; d++) {
            if (cal.getTimeInMillis() > now + 1000 && ds.contains(cal.get(Calendar.DAY_OF_WEEK))) return cal.getTimeInMillis();
            cal.add(Calendar.DAY_OF_YEAR, 1);
        }
        return -1;
    }

    private static PendingIntent firePI(Context c, String id) {
        Intent i = new Intent(c, AlertAlarmReceiver.class).setAction(ACTION_FIRE).putExtra("id", id);
        return PendingIntent.getBroadcast(c, id.hashCode(), i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    static void cancelAlarm(Context c, String id) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        if (am != null) am.cancel(firePI(c, id));
    }

    /** (Re)programa todas las alarmas de los avisos programados. */
    static void scheduleAll(Context c) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        if (am == null) return;
        JSONArray a = loadSchedules(c);
        long now = System.currentTimeMillis();
        boolean exact = Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms();
        for (int k = 0; k < a.length(); k++) {
            JSONObject s = a.optJSONObject(k);
            if (s == null) continue;
            PendingIntent pi = firePI(c, s.optString("id"));
            long t = s.optBoolean("enabled", true) ? nextTrigger(s, now) : -1;
            if (t < 0) { am.cancel(pi); continue; }
            if (exact) am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, t, pi);
            else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, t, pi);
        }
    }

    /** Comprobación periódica de incidencias (solo si está activada). */
    static void scheduleIncidents(Context c) {
        AlarmManager am = c.getSystemService(AlarmManager.class);
        if (am == null) return;
        Intent i = new Intent(c, AlertAlarmReceiver.class).setAction(ACTION_INCIDENTS);
        PendingIntent pi = PendingIntent.getBroadcast(c, 77, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        am.cancel(pi);
        if (!prefs(c).getBoolean("watchOn", false)) return;
        am.setInexactRepeating(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 15 * 60 * 1000, INCIDENTS_EVERY, pi);
    }

    // ---------------- incidencias ----------------
    /** Descarga las incidencias y notifica las nuevas que afecten a tus líneas. La primera vez solo las memoriza. */
    static synchronized void checkIncidents(Context c) {
        SharedPreferences p = prefs(c);
        if (!p.getBoolean("watchOn", false)) return;
        String api = p.getString("api", BusAlertService.DEFAULT_API);
        String lang = p.getString("watchLang", "es");
        String body = httpGet(api + "/api/incidencias?lang=" + lang);
        if (body == null) return;
        try {
            JSONArray list = new JSONArray(body);
            Set<String> watch = new HashSet<>();
            JSONArray wl = new JSONArray(p.getString("watchLines", "[]"));
            for (int k = 0; k < wl.length(); k++) watch.add(wl.optString(k));
            JSONArray seenArr = new JSONArray(p.getString("seenIncidents", "[]"));
            Set<String> seen = new HashSet<>();
            for (int k = 0; k < seenArr.length(); k++) seen.add(seenArr.optString(k));
            boolean seeded = p.getBoolean("incidentsSeeded", false);

            JSONArray newSeen = new JSONArray();
            for (int k = 0; k < list.length(); k++) {
                JSONObject inc = list.optJSONObject(k);
                if (inc == null) continue;
                String id = String.valueOf(inc.opt("id"));
                newSeen.put(id);
                if (seen.contains(id) || !seeded) continue;
                JSONArray ls = inc.optJSONArray("lineas");
                StringBuilder mine = new StringBuilder();
                if (ls != null) for (int j = 0; j < ls.length(); j++) {
                    JSONObject l = ls.optJSONObject(j);
                    String sin = l != null ? l.optString("sinoptico") : "";
                    if (watch.contains(sin)) { if (mine.length() > 0) mine.append(", "); mine.append(sin); }
                }
                if (mine.length() == 0) continue;
                String desc = Html.fromHtml(inc.optString("descripcion", ""), Html.FROM_HTML_MODE_COMPACT).toString().replaceAll("\\s+", " ").trim();
                notify(c, 5000 + Math.abs(id.hashCode() % 1000), "⚠️ " + mine + ": " + inc.optString("titulo"),
                    desc.length() > 140 ? desc.substring(0, 140) + "…" : desc, desc, "#/avisos");
            }
            p.edit().putString("seenIncidents", newSeen.toString()).putBoolean("incidentsSeeded", true).apply();
        } catch (JSONException ignored) { }
    }

    private static String httpGet(String u) {
        HttpURLConnection con = null;
        try {
            con = (HttpURLConnection) new URL(u).openConnection();
            con.setConnectTimeout(8000);
            con.setReadTimeout(8000);
            con.setRequestProperty("Accept", "application/json");
            con.setRequestProperty("User-Agent", "BusCompostela-Android/1.2");
            if (con.getResponseCode() != 200) return null;
            InputStream in = con.getInputStream();
            ByteArrayOutputStream buf = new ByteArrayOutputStream();
            byte[] b = new byte[8192];
            int n;
            while ((n = in.read(b)) > 0) buf.write(b, 0, n);
            return buf.toString(StandardCharsets.UTF_8.name());
        } catch (Exception e) {
            return null;
        } finally {
            if (con != null) con.disconnect();
        }
    }

    // ---------------- notificaciones ----------------
    static void ensureChannel(Context c) {
        if (Build.VERSION.SDK_INT < 26) return;
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        NotificationChannel ch = new NotificationChannel(CH_INCIDENTS, "Desvíos e incidencias", NotificationManager.IMPORTANCE_DEFAULT);
        ch.setDescription("Cuando TUSSA publica un desvío u obra en las líneas de tus favoritas");
        nm.createNotificationChannel(ch);
    }

    private static void notify(Context c, int id, String title, String text, String big, String route) {
        ensureChannel(c);
        Intent open = new Intent(c, MainActivity.class)
            .setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP)
            .putExtra(MainActivity.EXTRA_ROUTE, route);
        PendingIntent pi = PendingIntent.getActivity(c, id, open, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        NotificationCompat.Builder b = new NotificationCompat.Builder(c, CH_INCIDENTS)
            .setSmallIcon(R.drawable.ic_stat_bus)
            .setColor(Color.parseColor("#006b5a"))
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setContentIntent(pi);
        if (big != null) b.setStyle(new NotificationCompat.BigTextStyle().bigText(big));
        Notification n = b.build();
        try { NotificationManagerCompat.from(c).notify(id, n); } catch (SecurityException ignored) { }
    }
}
