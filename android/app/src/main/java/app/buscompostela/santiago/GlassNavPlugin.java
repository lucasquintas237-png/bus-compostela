package app.buscompostela.santiago;

import android.app.Activity;
import android.graphics.Color;
import android.graphics.RenderEffect;
import android.graphics.RuntimeShader;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.View;
import android.view.ViewGroup;
import android.view.animation.OvershootInterpolator;
import android.webkit.WebView;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.annotation.RequiresApi;
import androidx.core.graphics.Insets;
import androidx.core.view.ViewCompat;
import androidx.core.view.WindowInsetsCompat;

import com.getcapacitor.JSObject;
import com.getcapacitor.Plugin;
import com.getcapacitor.PluginCall;
import com.getcapacitor.PluginMethod;
import com.getcapacitor.annotation.CapacitorPlugin;

/**
 * Barra de navegación "Liquid Glass" (opcional, Android 13+).
 *
 * - El cristal es un shader AGSL (RuntimeShader) aplicado a la WebView con RenderEffect: solo en la zona
 *   de la barra deforma el contenido como una lente (más refracción en el borde), lo desenfoca, añade
 *   aberración cromática en el canto y un brillo especular. Lo calcula la GPU.
 * - Encima va una barra nativa flotante (iconos + píldora de selección); al tocar avisa a la web ("tap").
 */
@CapacitorPlugin(name = "GlassNav")
public class GlassNavPlugin extends Plugin {

    // ---------------- shader AGSL ----------------
    private static final String GLASS_AGSL =
        "uniform shader content;\n" +
        "uniform float4 bar;      // izquierda, arriba, derecha, abajo (px de la WebView)\n" +
        "uniform float radius;\n" +
        "uniform float dark;\n" +
        "float sdRound(float2 p, float2 c, float2 hs, float r) {\n" +
        "  float2 q = abs(p - c) - (hs - r);\n" +
        "  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;\n" +
        "}\n" +
        "half4 main(float2 p) {\n" +
        "  float2 c = (bar.xy + bar.zw) * 0.5;\n" +
        "  float2 hs = (bar.zw - bar.xy) * 0.5;\n" +
        "  float d = sdRound(p, c, hs, radius);\n" +
        "  half4 base = content.eval(p);\n" +
        "  if (d > 1.5) return base;\n" +
        // lente: el contenido se curva hacia dentro cerca del borde
        "  float rim = clamp(1.0 + d / 26.0, 0.0, 1.0);\n" +          // 1 en el borde, 0 hacia dentro
        "  float bend = rim * rim * rim;\n" +
        "  float2 n = (p - c) / max(hs, float2(1.0));\n" +
        "  float2 dir = normalize(n + float2(0.0001));\n" +
        "  float2 off = -dir * bend * 22.0;\n" +
        // desenfoque suave (9 muestras)
        "  half4 col = half4(0.0);\n" +
        "  for (int i = -1; i <= 1; i++) {\n" +
        "    for (int j = -1; j <= 1; j++) {\n" +
        "      col += content.eval(p + off + float2(float(i), float(j)) * 3.5);\n" +
        "    }\n" +
        "  }\n" +
        "  col /= 9.0;\n" +
        // aberración cromática en el canto
        "  half rr = content.eval(p + off * 1.25).r;\n" +
        "  half bb = content.eval(p + off * 0.75).b;\n" +
        "  col.r = mix(col.r, rr, half(bend));\n" +
        "  col.b = mix(col.b, bb, half(bend));\n" +
        // tinte del cristal
        "  half3 tint = dark > 0.5 ? half3(0.06, 0.08, 0.07) : half3(1.0, 1.0, 1.0);\n" +
        "  col.rgb = mix(col.rgb, tint, dark > 0.5 ? 0.30 : 0.22);\n" +
        // brillo especular en el canto (luz desde arriba a la izquierda) y sombra interior abajo
        "  float edge = 1.0 - smoothstep(0.0, 3.0, -d);\n" +
        "  float light = clamp(dot(dir, normalize(float2(-0.5, -1.0))), 0.0, 1.0);\n" +
        "  col.rgb += half3(edge * (0.18 + 0.55 * light * light));\n" +
        "  float lowerShade = smoothstep(0.2, 1.0, n.y) * (1.0 - smoothstep(0.0, 10.0, -d));\n" +
        "  col.rgb -= half3(lowerShade * 0.08);\n" +
        // borde suavizado (antialias)
        "  float a = clamp(0.5 - d, 0.0, 1.0);\n" +
        "  return mix(base, col, half(a));\n" +
        "}\n";

    private static final String[] TABS = { "inicio", "mapa", "lineas", "avisos" };
    private static final String[] LABELS = { "Favoritas", "Mapa", "Líneas", "Avisos" };
    private static final int[] ICONS = { R.drawable.glass_ic_star, R.drawable.glass_ic_map, R.drawable.glass_ic_bus, R.drawable.glass_ic_campaign };

    private FrameLayout overlay, bar;
    private View pill;
    private TextView badge;
    private final FrameLayout[] items = new FrameLayout[4];
    private final ImageView[] iconViews = new ImageView[4];
    private final TextView[] labelViews = new TextView[4];
    private String active = "inicio";
    private boolean dark = false;
    private int badgeCount = 0, bottomInset = 0;
    private RuntimeShader shader;

    private int dp(float v) { return Math.round(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, getContext().getResources().getDisplayMetrics())); }

    @PluginMethod
    public void isSupported(PluginCall call) {
        JSObject r = new JSObject();
        r.put("supported", Build.VERSION.SDK_INT >= 33);
        call.resolve(r);
    }

    @PluginMethod
    public void enable(PluginCall call) {
        if (Build.VERSION.SDK_INT < 33) { call.reject("Necesita Android 13 o posterior", "UNSUPPORTED"); return; }
        active = call.getString("active", active);
        dark = Boolean.TRUE.equals(call.getBoolean("dark", dark));
        badgeCount = call.getInt("badge", badgeCount);
        getActivity().runOnUiThread(() -> {
            if (overlay == null) build();
            refreshItems(false);
            overlay.post(this::applyShader);
            JSObject r = new JSObject();
            r.put("height", Math.round((dp(64) + dp(12) + bottomInset) / getContext().getResources().getDisplayMetrics().density));
            call.resolve(r);
        });
    }

    @PluginMethod
    public void disable(PluginCall call) {
        getActivity().runOnUiThread(() -> {
            WebView wv = getBridge().getWebView();
            if (Build.VERSION.SDK_INT >= 31) wv.setRenderEffect(null);
            if (overlay != null) { ((ViewGroup) overlay.getParent()).removeView(overlay); overlay = null; }
            call.resolve();
        });
    }

    @PluginMethod
    public void setActive(PluginCall call) {
        String t = call.getString("tab", "inicio");
        getActivity().runOnUiThread(() -> { active = t; if (overlay != null) refreshItems(true); call.resolve(); });
    }

    @PluginMethod
    public void setBadge(PluginCall call) {
        badgeCount = call.getInt("count", 0);
        getActivity().runOnUiThread(() -> { if (overlay != null) refreshItems(false); call.resolve(); });
    }

    @PluginMethod
    public void setDark(PluginCall call) {
        dark = Boolean.TRUE.equals(call.getBoolean("dark", false));
        getActivity().runOnUiThread(() -> { if (overlay != null) { refreshItems(false); applyShader(); } call.resolve(); });
    }

    // ---------------- vista nativa ----------------
    private void build() {
        Activity a = getActivity();
        ViewGroup root = a.findViewById(android.R.id.content);
        overlay = new FrameLayout(a);          // no intercepta toques fuera de la barra
        root.addView(overlay, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        bar = new FrameLayout(a);
        bar.setClickable(true);
        FrameLayout.LayoutParams blp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(64), Gravity.BOTTOM);
        blp.leftMargin = dp(16); blp.rightMargin = dp(16); blp.bottomMargin = dp(12);
        overlay.addView(bar, blp);

        pill = new View(a);
        bar.addView(pill, new FrameLayout.LayoutParams(dp(64), dp(52), Gravity.CENTER_VERTICAL));

        LinearLayout row = new LinearLayout(a);
        row.setOrientation(LinearLayout.HORIZONTAL);
        bar.addView(row, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        for (int i = 0; i < 4; i++) {
            final int idx = i;
            FrameLayout item = new FrameLayout(a);
            LinearLayout col = new LinearLayout(a);
            col.setOrientation(LinearLayout.VERTICAL);
            col.setGravity(Gravity.CENTER);
            ImageView iv = new ImageView(a);
            iv.setImageResource(ICONS[i]);
            col.addView(iv, new LinearLayout.LayoutParams(dp(24), dp(24)));
            TextView tv = new TextView(a);
            tv.setText(LABELS[i]);
            tv.setTextSize(TypedValue.COMPLEX_UNIT_SP, 11);
            tv.setGravity(Gravity.CENTER);
            LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            tlp.topMargin = dp(2);
            col.addView(tv, tlp);
            item.addView(col, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT, Gravity.CENTER));
            if (i == 3) {
                badge = new TextView(a);
                badge.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10);
                badge.setTypeface(Typeface.DEFAULT_BOLD);
                badge.setTextColor(Color.WHITE);
                badge.setGravity(Gravity.CENTER);
                GradientDrawable bg = new GradientDrawable(); bg.setColor(Color.parseColor("#BA1A1A")); bg.setCornerRadius(dp(9));
                badge.setBackground(bg);
                badge.setPadding(dp(4), 0, dp(4), 0);
                FrameLayout.LayoutParams bp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(18), Gravity.CENTER_HORIZONTAL | Gravity.TOP);
                bp.topMargin = dp(5); bp.leftMargin = dp(22);
                badge.setMinWidth(dp(18));
                item.addView(badge, bp);
            }
            item.setOnClickListener(v -> {
                v.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK);
                v.animate().scaleX(0.9f).scaleY(0.9f).setDuration(90).withEndAction(() ->
                    v.animate().scaleX(1f).scaleY(1f).setInterpolator(new OvershootInterpolator(3f)).setDuration(260).start()).start();
                JSObject d = new JSObject();
                d.put("tab", TABS[idx]);
                notifyListeners("tap", d);
            });
            items[i] = item; iconViews[i] = iv; labelViews[i] = tv;
            row.addView(item, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
        }

        // flotar por encima de la barra de gestos del sistema
        ViewCompat.setOnApplyWindowInsetsListener(overlay, (v, ins) -> {
            Insets sys = ins.getInsets(WindowInsetsCompat.Type.systemBars());
            bottomInset = sys.bottom;
            FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) bar.getLayoutParams();
            lp.bottomMargin = dp(12) + bottomInset;
            bar.setLayoutParams(lp);
            bar.post(this::applyShader);
            return ins;
        });
        ViewCompat.requestApplyInsets(overlay);
        bar.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> { if (l != ol || t != ot || r != or || b != ob) { applyShader(); refreshItems(false); } });
    }

    private void refreshItems(boolean animate) {
        int fg = dark ? Color.parseColor("#F2F5F3") : Color.parseColor("#141A18");
        int fgDim = dark ? Color.parseColor("#B3BCB8") : Color.parseColor("#3F4946");
        int idx = 0;
        for (int i = 0; i < 4; i++) if (TABS[i].equals(active)) idx = i;
        for (int i = 0; i < 4; i++) {
            boolean on = i == idx;
            iconViews[i].setColorFilter(on ? fg : fgDim);
            labelViews[i].setTextColor(on ? fg : fgDim);
            labelViews[i].setTypeface(on ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        }
        GradientDrawable pg = new GradientDrawable();
        pg.setCornerRadius(dp(26));
        pg.setColor(dark ? Color.argb(46, 255, 255, 255) : Color.argb(120, 255, 255, 255));
        pg.setStroke(dp(1), dark ? Color.argb(40, 255, 255, 255) : Color.argb(90, 255, 255, 255));
        pill.setBackground(pg);
        if (badge != null) {
            badge.setVisibility(badgeCount > 0 ? View.VISIBLE : View.GONE);
            badge.setText(String.valueOf(badgeCount));
        }
        final int target = idx;
        bar.post(() -> {
            FrameLayout it = items[target];
            if (it == null || it.getWidth() == 0) return;
            FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) pill.getLayoutParams();
            int w = it.getWidth() - dp(10);
            if (lp.width != w) { lp.width = w; pill.setLayoutParams(lp); }
            float x = it.getLeft() + dp(5);
            if (animate) {
                // píldora líquida: se estira mientras viaja y rebota al llegar
                float dist = Math.abs(x - pill.getTranslationX());
                pill.animate().translationX(x).scaleX(1f).setInterpolator(new OvershootInterpolator(1.4f)).setDuration(420).start();
                pill.setScaleX(1f + Math.min(dist / (float) dp(220), 0.35f));
            } else {
                pill.setTranslationX(x);
            }
        });
    }

    @RequiresApi(33)
    private void applyShader() {
        if (overlay == null || bar == null || bar.getWidth() == 0) return;
        WebView wv = getBridge().getWebView();
        int[] wl = new int[2], bl = new int[2];
        wv.getLocationInWindow(wl);
        bar.getLocationInWindow(bl);
        float l = bl[0] - wl[0], t = bl[1] - wl[1];
        try {
            if (shader == null) {
                shader = new RuntimeShader(GLASS_AGSL);
                android.util.Log.i("GlassNav", "shader AGSL compilado");
            }
            shader.setFloatUniform("bar", l, t, l + bar.getWidth(), t + bar.getHeight());
            shader.setFloatUniform("radius", bar.getHeight() / 2f);
            shader.setFloatUniform("dark", dark ? 1f : 0f);
            wv.setRenderEffect(RenderEffect.createRuntimeShaderEffect(shader, "content"));
        } catch (Exception e) {
            // si el shader no compila en algún móvil, la barra sigue funcionando sin cristal
            android.util.Log.e("GlassNav", "shader AGSL no disponible: " + e.getMessage());
            wv.setRenderEffect(null);
            GradientDrawable fallback = new GradientDrawable();
            fallback.setCornerRadius(bar.getHeight() / 2f);
            fallback.setColor(dark ? Color.argb(235, 30, 36, 34) : Color.argb(235, 245, 251, 247));
            bar.setBackground(fallback);
        }
        // la web necesita la altura real (cápsula + margen + barra de gestos)
        JSObject h = new JSObject();
        h.put("height", Math.round((bar.getHeight() + dp(12) + bottomInset) / getContext().getResources().getDisplayMetrics().density));
        notifyListeners("height", h);
    }
}
