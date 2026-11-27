package app.buscompostela.santiago;

import android.content.Intent;
import android.os.Bundle;
import android.webkit.WebView;

import androidx.activity.OnBackPressedCallback;

import com.getcapacitor.BridgeActivity;

public class MainActivity extends BridgeActivity {

    /** Ruta de la web a abrir (p. ej. "#/parada/410"), enviada por el widget. */
    public static final String EXTRA_ROUTE = "route";
    static volatile String pendingRoute = null;

    @Override
    public void onCreate(Bundle savedInstanceState) {
        registerPlugin(BusAlertsPlugin.class);
        registerPlugin(GlassNavPlugin.class);
        super.onCreate(savedInstanceState);
        takeRoute(getIntent());   // arranque en frío: la web la recoge con BusAlerts.consumeRoute()
        // "atrás": la web decide (cerrar hoja/isla/buscador o volver a la pantalla anterior); solo en inicio sale
        getOnBackPressedDispatcher().addCallback(this, new OnBackPressedCallback(true) {
            @Override public void handleOnBackPressed() {
                WebView wv = getBridge() != null ? getBridge().getWebView() : null;
                if (wv == null) { moveTaskToBack(true); return; }
                wv.evaluateJavascript("(window.__onBack && window.__onBack()) ? 1 : 0", v -> { if (!"1".equals(v)) moveTaskToBack(true); });
            }
        });
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        String r = takeRoute(intent);
        // app ya abierta: navegar directamente
        if (r != null && getBridge() != null && getBridge().getWebView() != null) {
            pendingRoute = null;
            getBridge().getWebView().post(() -> getBridge().getWebView().evaluateJavascript("location.hash=" + jsString(r), null));
        }
    }

    private String takeRoute(Intent i) {
        if (i == null) return null;
        String r = i.getStringExtra(EXTRA_ROUTE);
        // solo rutas internas sencillas: "#/", "#/parada/123"…
        if (r == null || !r.matches("#/[a-z]*(/\\d{1,6})?")) return null;
        i.removeExtra(EXTRA_ROUTE);
        pendingRoute = r;
        return r;
    }

    private static String jsString(String s) { return "'" + s.replace("\\", "\\\\").replace("'", "\\'") + "'"; }
}
