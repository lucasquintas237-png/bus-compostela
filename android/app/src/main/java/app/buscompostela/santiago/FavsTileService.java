package app.buscompostela.santiago;

import android.app.PendingIntent;
import android.content.Intent;
import android.graphics.drawable.Icon;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.service.quicksettings.Tile;
import android.service.quicksettings.TileService;

import org.json.JSONArray;
import org.json.JSONObject;

import java.util.List;

/**
 * Mosaico de ajustes rápidos: al bajar la cortina muestra la primera parada favorita y sus próximos
 * buses ("L6 4′ · L13 9′"). Al tocarlo abre la app en esa parada.
 */
public class FavsTileService extends TileService {

    private final Handler main = new Handler(Looper.getMainLooper());

    @Override
    public void onStartListening() {
        super.onStartListening();
        JSONObject fav = firstFav();
        if (fav == null) {
            paint("Bus Compostela", "Sin favoritas", Tile.STATE_INACTIVE);
            return;
        }
        String name = fav.optString("nombre", "Parada " + fav.optInt("id"));
        paint(shortName(name), "Actualizando…", Tile.STATE_ACTIVE);
        final int stopId = fav.optInt("id");
        new Thread(() -> {
            String api = BusAlertService.prefs(this).getString("api", BusAlertService.DEFAULT_API);
            List<JSONObject> buses = FavsWidget.fetchBuses(this, api, stopId);
            String sub;
            if (buses == null) sub = "Sin conexión";
            else if (buses.isEmpty()) sub = "Sin buses próximos";
            else {
                StringBuilder sb = new StringBuilder();
                for (int i = 0; i < Math.min(2, buses.size()); i++) {
                    JSONObject b = buses.get(i);
                    int m = b.optInt("minutosProximoPaso");
                    if (sb.length() > 0) sb.append(" · ");
                    sb.append(b.optString("sinoptico")).append(' ').append(m <= 0 ? "ya" : m + "′");
                }
                sub = sb.toString();
            }
            final String s = sub;
            main.post(() -> paint(shortName(name), s, Tile.STATE_ACTIVE));
        }).start();
    }

    @Override
    public void onClick() {
        super.onClick();
        JSONObject fav = firstFav();
        String route = fav == null ? "#/" : "#/parada/" + fav.optInt("id");
        Intent i = new Intent(this, MainActivity.class)
            .putExtra(MainActivity.EXTRA_ROUTE, route)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_SINGLE_TOP);
        if (Build.VERSION.SDK_INT >= 34) {
            PendingIntent pi = PendingIntent.getActivity(this, 40, i, PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
            startActivityAndCollapse(pi);
        } else {
            startActivityAndCollapseCompat(i);
        }
    }

    @SuppressWarnings("deprecation")
    private void startActivityAndCollapseCompat(Intent i) { startActivityAndCollapse(i); }

    private JSONObject firstFav() {
        try {
            JSONArray favs = new JSONArray(FavsWidget.prefs(this).getString("favs", "[]"));
            return favs.length() > 0 ? favs.optJSONObject(0) : null;
        } catch (Exception e) { return null; }
    }

    /** El mosaico tiene poco espacio: "Os Tilos (rúa Vidueiro 2)" → "Os Tilos" */
    private static String shortName(String n) {
        String s = n.replaceAll("\\s*\\(.*\\)\\s*", " ").trim();
        return s.isEmpty() ? n : s;
    }

    private void paint(String label, String subtitle, int state) {
        Tile t = getQsTile();
        if (t == null) return;
        t.setIcon(Icon.createWithResource(this, R.drawable.ic_stat_bus));
        t.setLabel(label);
        if (Build.VERSION.SDK_INT >= 29) t.setSubtitle(subtitle);
        else t.setLabel(label + " · " + subtitle);
        t.setState(state);
        t.updateTile();
    }
}
