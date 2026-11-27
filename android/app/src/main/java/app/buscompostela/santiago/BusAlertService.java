package app.buscompostela.santiago;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.ServiceInfo;
import android.graphics.Color;
import android.os.Build;
import android.os.IBinder;

import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;
import androidx.core.app.ServiceCompat;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/**
 * Servicio en primer plano que sigue la llegada de uno o varios autobuses a una parada.
 * Mientras hay avisos activos consulta la API del Worker cada 30 s, mantiene una notificación
 * fija con los minutos en directo y lanza una notificación de alta prioridad cuando faltan
 * los minutos elegidos (o menos). Todo el trabajo se hace en un único hilo, sin carreras.
 */
public class BusAlertService extends Service {

    public static final String ACTION_ADD = "app.buscompostela.santiago.ALERT_ADD";
    public static final String ACTION_CANCEL = "app.buscompostela.santiago.ALERT_CANCEL";
    public static final String ACTION_CANCEL_ALL = "app.buscompostela.santiago.ALERT_CANCEL_ALL";

    static final String DEFAULT_API = "https://bus-compostela.lucasquintas237.workers.dev";
    // v2: importancia DEFAULT (silenciosa) para que Android 16 pueda promocionarla a Live Update
    static final String CH_LIVE = "bus_live_v2";
    static final String CH_ARRIVAL = "bus_arrival";
    static final int ONGOING_ID = 1001;
    static final long POLL_SECONDS = 30;
    static final long MAX_AGE_MS = 2L * 60 * 60 * 1000;   // un aviso caduca a las 2 h
    static final long NO_DATA_MS = 30L * 60 * 1000;       // o tras 30 min sin pasos de esa línea

    private ScheduledExecutorService exec;
    private ScheduledFuture<?> pollTask;

    // ---------- almacenamiento (SharedPreferences, para sobrevivir si Android reinicia el servicio) ----------
    static SharedPreferences prefs(Context c) { return c.getSharedPreferences("bus_alerts", MODE_PRIVATE); }

    static synchronized JSONArray load(Context c) {
        try { return new JSONArray(prefs(c).getString("alerts", "[]")); }
        catch (JSONException e) { return new JSONArray(); }
    }

    static synchronized void save(Context c, JSONArray a) { prefs(c).edit().putString("alerts", a.toString()).apply(); }

    static synchronized void removeStored(Context c, String id) {
        JSONArray a = load(c), out = new JSONArray();
        for (int k = 0; k < a.length(); k++) {
            JSONObject o = a.optJSONObject(k);
            if (o != null && id != null && !id.equals(o.optString("id"))) out.put(o);
        }
        save(c, out);
    }

    // ---------- ciclo de vida ----------
    @Override
    public void onCreate() {
        super.onCreate();
        createChannels();
        exec = Executors.newSingleThreadScheduledExecutor();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        // Android exige llamar a startForeground enseguida tras startForegroundService.
        goForeground(buildOngoing(load(this)));

        final String action = intent != null ? intent.getAction() : null;
        final String alertJson = intent != null ? intent.getStringExtra("alert") : null;
        final String cancelId = intent != null ? intent.getStringExtra("id") : null;

        exec.execute(() -> {
            if (ACTION_ADD.equals(action) && alertJson != null) {
                try {
                    JSONObject add = new JSONObject(alertJson);
                    JSONArray a = load(this), out = new JSONArray();
                    for (int k = 0; k < a.length(); k++) {
                        JSONObject o = a.optJSONObject(k);
                        if (o != null && !o.optString("id").equals(add.optString("id"))) out.put(o);
                    }
                    out.put(add);
                    save(this, out);
                } catch (JSONException ignored) { }
            } else if (ACTION_CANCEL.equals(action)) {
                removeStored(this, cancelId);
            } else if (ACTION_CANCEL_ALL.equals(action)) {
                save(this, new JSONArray());
            }
            poll();
        });

        if (pollTask == null) {
            pollTask = exec.scheduleWithFixedDelay(this::poll, POLL_SECONDS, POLL_SECONDS, TimeUnit.SECONDS);
        }
        return START_STICKY;
    }

    @Override
    public void onDestroy() {
        if (exec != null) exec.shutdownNow();
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) { return null; }

    // ---------- lógica principal (siempre en el hilo del executor) ----------
    private void poll() {
        JSONArray alerts = load(this), keep = new JSONArray();
        long now = System.currentTimeMillis();
        String api = prefs(this).getString("api", DEFAULT_API);

        for (int k = 0; k < alerts.length(); k++) {
            JSONObject a = alerts.optJSONObject(k);
            if (a == null) continue;
            try {
                if (now - a.optLong("created", now) > MAX_AGE_MS) {
                    notifyEnd(a, "Aviso caducado", "Han pasado 2 horas sin que llegase el " + a.optString("line") + ".");
                    continue;
                }
                int threshold = a.optInt("minutes", 5);
                int prev = a.optInt("last", -1);
                int m = fetchMinutes(api, a.optInt("stopId"), a.optInt("lineId"));

                if (m == Integer.MIN_VALUE) {          // error de red: se reintenta en el siguiente ciclo
                    keep.put(a);
                    continue;
                }
                if (m < 0) {                           // sin pasos previstos ahora mismo
                    if (!a.has("noDataSince")) a.put("noDataSince", now);
                    if (now - a.optLong("noDataSince", now) > NO_DATA_MS) {
                        notifyEnd(a, "Aviso cancelado", "No hay pasos previstos del " + a.optString("line") + " en " + a.optString("stopName") + ".");
                        continue;
                    }
                    a.put("last", -1);
                    keep.put(a);
                    continue;
                }
                a.remove("noDataSince");
                // Avisar si ya faltan X min o menos, o si el bus que seguíamos ha pasado entre dos consultas
                boolean jumped = prev >= 0 && prev <= threshold + 3 && m > prev + 5;
                if (m <= threshold || jumped) {
                    notifyArrival(a, jumped ? Math.min(prev, threshold) : m);
                    continue;
                }
                a.put("last", m);
                a.put("updated", now);
                keep.put(a);
            } catch (JSONException ignored) {
                keep.put(a);
            }
        }

        // Puede haberse añadido o cancelado algo mientras consultábamos: fusionar con lo guardado ahora
        JSONArray current = load(this), merged = new JSONArray();
        for (int k = 0; k < current.length(); k++) {
            JSONObject c = current.optJSONObject(k);
            if (c == null) continue;
            JSONObject fromPoll = findById(keep, c.optString("id"));
            boolean wasPolled = findById(alerts, c.optString("id")) != null;
            if (fromPoll != null) merged.put(fromPoll);
            else if (!wasPolled) merged.put(c);   // añadido durante la consulta
            // si se consultó y no está en keep → terminado (avisado o caducado)
        }
        save(this, merged);

        if (merged.length() == 0) {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE);
            stopSelf();
        } else {
            notifySafe(ONGOING_ID, buildOngoing(merged));
        }
        // aprovechar el ciclo para refrescar también el widget de favoritas
        FavsWidget.requestUpdate(this);
    }

    private static JSONObject findById(JSONArray a, String id) {
        for (int k = 0; k < a.length(); k++) {
            JSONObject o = a.optJSONObject(k);
            if (o != null && id.equals(o.optString("id"))) return o;
        }
        return null;
    }

    /** Minutos del próximo paso de la línea en la parada; -1 si no hay; MIN_VALUE si falla la red. */
    private int fetchMinutes(String api, int stopId, int lineId) {
        HttpURLConnection con = null;
        try {
            URL url = new URL(api + "/api/lineas/" + lineId + "/parada/" + stopId);
            con = (HttpURLConnection) url.openConnection();
            con.setConnectTimeout(10000);
            con.setReadTimeout(10000);
            con.setRequestProperty("Accept", "application/json");
            con.setRequestProperty("User-Agent", "BusCompostela-Android/1.1");
            int code = con.getResponseCode();
            if (code == 404) return -1;
            if (code != 200) return Integer.MIN_VALUE;
            InputStream in = con.getInputStream();
            ByteArrayOutputStream buf = new ByteArrayOutputStream();
            byte[] b = new byte[4096];
            int n;
            while ((n = in.read(b)) > 0) buf.write(b, 0, n);
            JSONObject p = new JSONObject(buf.toString(StandardCharsets.UTF_8.name()));
            JSONArray lineas = p.optJSONArray("lineas");
            if (lineas == null) return -1;
            int best = Integer.MAX_VALUE;
            for (int k = 0; k < lineas.length(); k++) {
                JSONObject l = lineas.optJSONObject(k);
                if (l == null) continue;
                if (l.optInt("id", lineId) != lineId) continue;
                int m = l.optInt("minutosProximoPaso", Integer.MAX_VALUE);
                if (m < best) best = m;
            }
            return best == Integer.MAX_VALUE ? -1 : Math.max(0, best);
        } catch (Exception e) {
            return Integer.MIN_VALUE;
        } finally {
            if (con != null) con.disconnect();
        }
    }

    // ---------- notificaciones ----------
    private void createChannels() {
        if (Build.VERSION.SDK_INT < 26) return;
        NotificationManager nm = getSystemService(NotificationManager.class);
        nm.deleteNotificationChannel("bus_live"); // canal antiguo (importancia baja)
        NotificationChannel live = new NotificationChannel(CH_LIVE, "Seguimiento en directo", NotificationManager.IMPORTANCE_DEFAULT);
        live.setDescription("Minutos que faltan mientras hay un aviso activo");
        live.setShowBadge(false);
        live.setSound(null, null);
        live.enableVibration(false);
        NotificationChannel arrival = new NotificationChannel(CH_ARRIVAL, "Llegada del bus", NotificationManager.IMPORTANCE_HIGH);
        arrival.setDescription("Te avisa cuando falta el tiempo que elegiste");
        arrival.enableVibration(true);
        arrival.setVibrationPattern(new long[] { 0, 400, 200, 400, 200, 700 });
        arrival.enableLights(true);
        arrival.setLightColor(Color.parseColor("#006b5a"));
        nm.createNotificationChannel(live);
        nm.createNotificationChannel(arrival);
    }

    private PendingIntent openAppIntent(int requestCode) {
        Intent i = new Intent(this, MainActivity.class).setFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        return PendingIntent.getActivity(this, requestCode, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    private PendingIntent cancelIntent(String id) {
        Intent i = new Intent(this, BusAlertService.class);
        if (id == null) i.setAction(ACTION_CANCEL_ALL);
        else i.setAction(ACTION_CANCEL).putExtra("id", id);
        int rc = id == null ? 7 : id.hashCode();
        return PendingIntent.getService(this, rc, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
    }

    private static String minutesText(int m) {
        if (m < 0) return "sin pasos previstos ahora";
        if (m == 0) return "llegando";
        return m == 1 ? "1 min" : m + " min";
    }

    /** Texto corto para la isla / chip: "L6 9′", "L6 ya" o "L6 …" (Android lo recorta si es largo). */
    private static String shortText(String line, int m) {
        if (m < 0) return line + " …";
        if (m == 0) return line + " ya";
        return line + " " + m + "′";
    }

    private Notification buildOngoing(JSONArray alerts) {
        NotificationCompat.Builder b = new NotificationCompat.Builder(this, CH_LIVE)
            .setSmallIcon(R.drawable.ic_stat_bus)
            .setColor(Color.parseColor("#006b5a"))
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(openAppIntent(1))
            // Live Update (Android 16+): la isla / chip de la barra de estado muestra el texto corto
            .setRequestPromotedOngoing(true);

        if (alerts.length() <= 1) {
            JSONObject a = alerts.length() == 1 ? alerts.optJSONObject(0) : null;
            if (a == null) {
                b.setContentTitle("Avisos de bus").setContentText("Preparando…");
            } else {
                int last = a.optInt("last", -1);
                String line = a.optString("line");
                b.setContentTitle(last >= 0 ? (last == 0 ? "El " + line + " está llegando" : "El " + line + " llega en " + minutesText(last))
                                            : line + " · buscando el próximo paso")
                 .setContentText(a.optString("stopName") + (a.has("walk")
                     ? " · te aviso para salir (" + a.optInt("walk") + " min andando)"
                     : " · te aviso a " + a.optInt("minutes") + " min"))
                 .setShortCriticalText(shortText(line, last))
                 .addAction(0, "Cancelar aviso", cancelIntent(a.optString("id")));
            }
        } else {
            // Varios avisos: el texto corto muestra el más próximo; el detalle, todos
            StringBuilder big = new StringBuilder();
            int bestM = Integer.MAX_VALUE; String bestLine = "";
            for (int k = 0; k < alerts.length(); k++) {
                JSONObject a = alerts.optJSONObject(k);
                if (a == null) continue;
                int last = a.optInt("last", -1);
                if (big.length() > 0) big.append('\n');
                big.append(a.optString("line")).append(" · ").append(a.optString("stopName")).append(": ").append(minutesText(last));
                if (last >= 0 && last < bestM) { bestM = last; bestLine = a.optString("line"); }
            }
            b.setContentTitle(alerts.length() + " avisos de bus activos")
             .setContentText(bestM != Integer.MAX_VALUE ? "El más cercano: " + bestLine + " en " + minutesText(bestM) : "Buscando próximos pasos…")
             .setStyle(new NotificationCompat.BigTextStyle().bigText(big.toString()))
             .setShortCriticalText(bestM != Integer.MAX_VALUE ? shortText(bestLine, bestM) : "…")
             .addAction(0, "Cancelar todos", cancelIntent(null));
        }
        return b.build();
    }

    private void notifyArrival(JSONObject a, int m) {
        String line = a.optString("line");
        boolean walk = a.has("walk");
        String title = walk ? "🚶 Sal ya hacia " + a.optString("stopName")
            : m <= 0 ? "🚌 El " + line + " está llegando" : "🚌 El " + line + " llega en " + minutesText(m);
        String text = walk
            ? "El " + line + " llega en " + minutesText(m) + " y tardas " + a.optInt("walk") + " min andando"
            : "a " + a.optString("stopName") + (a.optString("lineName").isEmpty() ? "" : " · " + a.optString("lineName"));
        Notification n = new NotificationCompat.Builder(this, CH_ARRIVAL)
            .setSmallIcon(R.drawable.ic_stat_bus)
            .setColor(Color.parseColor("#006b5a"))
            .setContentTitle(title)
            .setContentText(text)
            .setStyle(new NotificationCompat.BigTextStyle().bigText(text + (walk ? "\nSi sales ahora, llegas a tiempo." : "\nEs hora de salir hacia la parada.")))
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setDefaults(NotificationCompat.DEFAULT_SOUND)
            .setVibrate(new long[] { 0, 400, 200, 400, 200, 700 })
            .setAutoCancel(true)
            .setContentIntent(openAppIntent(2))
            .build();
        notifySafe(2000 + Math.abs(a.optString("id").hashCode() % 1000), n);
    }

    private void notifyEnd(JSONObject a, String title, String text) {
        Notification n = new NotificationCompat.Builder(this, CH_LIVE)
            .setSmallIcon(R.drawable.ic_stat_bus)
            .setColor(Color.parseColor("#006b5a"))
            .setContentTitle(title)
            .setContentText(text)
            .setAutoCancel(true)
            .setContentIntent(openAppIntent(3))
            .build();
        notifySafe(3000 + Math.abs(a.optString("id").hashCode() % 1000), n);
    }

    private void notifySafe(int id, Notification n) {
        try { NotificationManagerCompat.from(this).notify(id, n); }
        catch (SecurityException ignored) { /* sin permiso de notificaciones */ }
    }

    private void goForeground(Notification n) {
        int type = Build.VERSION.SDK_INT >= 34 ? ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE : 0;
        ServiceCompat.startForeground(this, ONGOING_ID, n, type);
    }
}
