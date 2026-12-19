package app.buscompostela.santiago;

import android.animation.ValueAnimator;
import android.app.Activity;
import android.graphics.Bitmap;
import android.graphics.BitmapShader;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Matrix;
import android.graphics.RenderEffect;
import android.graphics.RuntimeShader;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Build;
import android.util.TypedValue;
import android.view.Choreographer;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.animation.DecelerateInterpolator;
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
 * TODO lo que se ve (cristal de la barra, iconos y la píldora de selección) lo pinta un único shader AGSL
 * aplicado a la WebView con RenderEffect:
 *  - "content": lo que hay detrás (la propia web), refractado como una lente en la zona de la barra.
 *  - "icons": una imagen con los iconos y textos, que el shader compone encima del cristal.
 *  - la píldora es una SEGUNDA lente dentro del mismo shader: refracta el contenido y amplía los iconos
 *    que tiene debajo. Al pulsar o arrastrar se "levanta": crece, amplía 1,16× y sigue al dedo con muelle;
 *    al soltar cae con rebote sobre la pestaña y la abre (como la barra de pestañas de iOS 26).
 * Encima solo queda una vista transparente que recibe los toques.
 */
@CapacitorPlugin(name = "GlassNav")
public class GlassNavPlugin extends Plugin {

    private static final String GLASS_AGSL =
        "uniform shader content;\n" +
        "uniform shader icons;\n" +
        "uniform shader badges;\n" +    // globo de avisos (rojo), aparte para que la píldora no lo tiña
        "uniform float4 bar;\n" +       // rectángulo de la barra (px de la WebView)
        "uniform float radius;\n" +
        "uniform float dark;\n" +
        "uniform float4 pill;\n" +      // rectángulo de la píldora/lente
        "uniform float lift;\n" +       // 0 = en reposo, 1 = levantada (pulsada o arrastrando)
        "uniform half3 accent;\n" +     // color de acento del tema (azul): lo que tapa la píldora se tiñe de él
        "uniform float2 lensK;\n" +
        "uniform float4 lensP;\n" +
        "uniform float2 barK;\n" +      // lente de la barra: x = refractionHeight, y = refractionAmount (px)    // x = depthEffect (0-1), y = aberración cromática (0-1), z = tinte del cristal (0-1, 0.5 = por defecto)     // lente de Kyant0 (LiquidBottomTabs): x = refractionHeight (10dp), y = refractionAmount (14dp)
        "float sdRound(float2 p, float2 c, float2 hs, float r) {\n" +
        "  float2 q = abs(p - c) - (hs - r);\n" +
        "  return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;\n" +
        "}\n" +
        // --- lente copiada de Kyant0/AndroidLiquidGlass (backdrop, internal/Shaders.kt) ---
        "float sdRoundedRect(float2 coord, float2 halfSize, float radius) {\n" +
        "  float2 cornerCoord = abs(coord) - (halfSize - float2(radius));\n" +
        "  float outside = length(max(cornerCoord, 0.0)) - radius;\n" +
        "  float inside = min(max(cornerCoord.x, cornerCoord.y), 0.0);\n" +
        "  return outside + inside;\n" +
        "}\n" +
        "float2 gradSdRoundedRect(float2 coord, float2 halfSize, float radius) {\n" +
        "  float2 cornerCoord = abs(coord) - (halfSize - float2(radius));\n" +
        "  if (cornerCoord.x >= 0.0 || cornerCoord.y >= 0.0) {\n" +
        "    return sign(coord) * normalize(max(cornerCoord, 0.0) + float2(0.0001));\n" +
        "  } else {\n" +
        "    float gradX = step(cornerCoord.y, cornerCoord.x);\n" +
        "    return sign(coord) * float2(gradX, 1.0 - gradX);\n" +
        "  }\n" +
        "}\n" +
        "float circleMap(float x) { return 1.0 - sqrt(max(1.0 - x * x, 0.0)); }\n" +
        "half4 main(float2 p) {\n" +
        "  float2 bc = (bar.xy + bar.zw) * 0.5;\n" +
        "  float2 bhs = (bar.zw - bar.xy) * 0.5;\n" +
        "  float db = sdRound(p, bc, bhs, radius);\n" +
        "  float2 pc = (pill.xy + pill.zw) * 0.5;\n" +
        "  float2 phs = max((pill.zw - pill.xy) * 0.5, float2(1.0));\n" +
        "  float dpl = sdRound(p, pc, phs, min(phs.x, phs.y));\n" +
        "  half4 base = content.eval(p);\n" +
        "  if (db > 1.5 && dpl > 1.5) return base;\n" +
        "  half4 outc = base;\n" +
        // ---------- cristal de la barra ----------
        "  if (db < 1.5) {\n" +
        "    float2 n = (p - bc) / max(bhs, float2(1.0));\n" +
        "    float2 dir = normalize(n + float2(0.0001));\n" +
        // misma lente de Kyant0 que la píldora (SDF del rectángulo redondeado + perfil circular), con banda más ancha
        "    float2 bcc = p - bc;\n" +
        "    float bsd = min(sdRoundedRect(bcc, bhs, radius), 0.0);\n" +
        "    float2 brc = p;\n" +
        "    float bd = 0.0;\n" +
        "    float2 bgrad = float2(0.0);\n" +
        "    if (-bsd < barK.x) {\n" +
        "      bd = circleMap(1.0 - -bsd / barK.x) * -barK.y;\n" +
        "      bgrad = normalize(gradSdRoundedRect(bcc, bhs, min(radius * 1.5, min(bhs.x, bhs.y))) + lensP.x * normalize(bcc + float2(0.0001)));\n" +
        "      brc = p + bd * bgrad;\n" +
        "    }\n" +
        "    half4 col = half4(0.0);\n" +
        "    for (int i = -1; i <= 1; i++) { for (int j = -1; j <= 1; j++) {\n" +
        "      col += content.eval(brc + float2(float(i), float(j)) * 3.5); } }\n" +   // cristal esmerilado
        "    col /= 9.0;\n" +
        "    float2 bdc = bd * bgrad * lensP.y * (bcc.x * bcc.y) / (bhs.x * bhs.y);\n" +   // dispersión como Kyant0 (esquinas)
        "    col.r = mix(col.r, content.eval(brc + bdc).r, 0.5);\n" +
        "    col.b = mix(col.b, content.eval(brc - bdc).b, 0.5);\n" +
        "    half3 tint = dark > 0.5 ? half3(0.06, 0.08, 0.07) : half3(1.0, 1.0, 1.0);\n" +
        "    col.rgb = mix(col.rgb, tint, (dark > 0.5 ? 0.30 : 0.24) * lensP.z * 2.0);\n" +
        "    float edge = 1.0 - smoothstep(0.0, 3.0, -db);\n" +
        "    float light = clamp(dot(dir, normalize(float2(-0.5, -1.0))), 0.0, 1.0);\n" +
        "    col.rgb += half3(edge * (0.18 + 0.55 * light * light));\n" +
        "    col.rgb -= half3(smoothstep(0.2, 1.0, n.y) * (1.0 - smoothstep(0.0, 10.0, -db)) * 0.08);\n" +
        "    half4 ic = icons.eval(p - bar.xy);\n" +               // iconos (premultiplicados) sobre el cristal
        "    col = ic + col * (1.0 - ic.a);\n" +
        "    half4 bg1 = badges.eval(p - bar.xy);\n" +
        "    col = bg1 + col * (1.0 - bg1.a);\n" +
        "    col.a = 1.0;\n" +
        "    outc = mix(base, col, half(clamp(0.5 - db, 0.0, 1.0)));\n" +
        "  }\n" +
        // ---------- píldora: segunda lente ----------
        "  if (dpl < 1.5) {\n" +
        // Lente de Kyant0 (LiquidBottomTabs): solo refracta al pulsar (altura y cantidad × lift), en una banda junto al canto,
        // con perfil circular y la normal del rectángulo redondeado; sin ampliación del centro.
        "    float2 cc = p - pc;\n" +
        "    float rr = min(phs.x, phs.y);\n" +
        "    float sd = min(sdRoundedRect(cc, phs, rr), 0.0);\n" +
        "    float refrH = lensK.x * lift;\n" +
        "    float refrA = -lensK.y * lift;\n" +                        // Lens.kt pasa -refractionAmount
        "    float d = 0.0;\n" +
        "    float2 grad = float2(0.0);\n" +
        "    float2 rc = p;\n" +
        "    if (refrH > 0.5 && -sd < refrH) {\n" +
        "      d = circleMap(1.0 - -sd / refrH) * refrA;\n" +
        "      float gradRadius = min(rr * 1.5, min(phs.x, phs.y));\n" +
        "      grad = normalize(gradSdRoundedRect(cc, phs, gradRadius) + lensP.x * normalize(cc + float2(0.0001)));\n" +
        "      rc = p + d * grad;\n" +
        "    }\n" +
        "    float2 pdir = normalize(cc / phs + float2(0.0001));\n" +
        "    half4 lc = half4(0.0);\n" +
        "    if (d == 0.0) {\n" +                                         // sin refracción: el mismo cristal suave de antes
        "      for (int i = -1; i <= 1; i++) { for (int j = -1; j <= 1; j++) {\n" +
        "        lc += content.eval(p + float2(float(i), float(j)) * 2.0); } }\n" +
        "      lc /= 9.0;\n" +
        "    } else {\n" +                                                // dispersión de 7 tonos (RefractionWithDispersion)
        "      float dispersionIntensity = lensP.y * (cc.x * cc.y) / (phs.x * phs.y);\n" +
        "      float2 dc = d * grad * dispersionIntensity;\n" +
        "      half4 red = content.eval(rc + dc);\n" +
        "      lc.r += red.r / 3.5; lc.a += red.a / 7.0;\n" +
        "      half4 orange = content.eval(rc + dc * (2.0 / 3.0));\n" +
        "      lc.r += orange.r / 3.5; lc.g += orange.g / 7.0; lc.a += orange.a / 7.0;\n" +
        "      half4 yellow = content.eval(rc + dc * (1.0 / 3.0));\n" +
        "      lc.r += yellow.r / 3.5; lc.g += yellow.g / 3.5; lc.a += yellow.a / 7.0;\n" +
        "      half4 green = content.eval(rc);\n" +
        "      lc.g += green.g / 3.5; lc.a += green.a / 7.0;\n" +
        "      half4 cyan = content.eval(rc - dc * (1.0 / 3.0));\n" +
        "      lc.g += cyan.g / 3.5; lc.b += cyan.b / 3.0; lc.a += cyan.a / 7.0;\n" +
        "      half4 blue = content.eval(rc - dc * (2.0 / 3.0));\n" +
        "      lc.b += blue.b / 3.0; lc.a += blue.a / 7.0;\n" +
        "      half4 purple = content.eval(rc - dc);\n" +
        "      lc.r += purple.r / 7.0; lc.b += purple.b / 3.0; lc.a += purple.a / 7.0;\n" +
        "    }\n" +
        "    half3 tint2 = dark > 0.5 ? half3(0.20, 0.23, 0.22) : half3(1.0, 1.0, 1.0);\n" +
        "    lc.rgb = mix(lc.rgb, tint2, (dark > 0.5 ? 0.20 - 0.08 * lift : 0.34 - 0.14 * lift) * lensP.z * 2.0);\n" +
        // iconos: la misma lente, y cada icono escala de 1 a 1,2 alrededor de su propio centro al pulsar (como Kyant0)
        "    float tabW = (bar.z - bar.x) * 0.25;\n" +
        // solo la componente horizontal: en vertical el canto de abajo (píldora aplastada) recogía el texto otra vez
        "    float2 lp = float2(rc.x, p.y) - bar.xy;\n" +
        "    float2 tcen = float2((floor(lp.x / tabW) + 0.5) * tabW, (bar.w - bar.y) * 0.5);\n" +
        "    float2 ip = bar.xy + tcen + (lp - tcen) / (1.0 + 0.2 * lift);\n" +
        "    float inBar = step(bar.x, ip.x) * step(ip.x, bar.z) * step(bar.y, ip.y) * step(ip.y, bar.w);\n" +
        "    half4 ic2 = icons.eval(ip - bar.xy) * half(inBar);\n" +  // iconos de debajo, refractados por la lente
        "    ic2.rgb = mix(ic2.rgb, accent * ic2.a, 0.95);\n" +            // iconos y textos bajo la píldora → color de acento
        "    lc.rgb = mix(lc.rgb, accent, half(0.07 + 0.05 * lift));\n" +  // un toque del acento en el cristal de la lente
        "    lc = ic2 + lc * (1.0 - ic2.a);\n" +
        "    lc.a = 1.0;\n" +
        "    float pedge = 1.0 - smoothstep(0.0, 2.5, -dpl);\n" +
        "    float pl = clamp(dot(pdir, normalize(float2(-0.4, -1.0))), 0.0, 1.0);\n" +
        "    lc.rgb += half3(pedge * (0.22 + 0.6 * pl) * (0.55 + 0.45 * lift));\n" +
        "    outc = mix(outc, lc, half(clamp(0.5 - dpl, 0.0, 1.0)));\n" +
        "    half4 bg2 = badges.eval(p - bar.xy);\n" +                  // el globo, encima de la lente y sin deformar: nunca desaparece
        "    outc = bg2 + outc * (1.0 - bg2.a);\n" +
        "  }\n" +
        "  return outc;\n" +
        "}\n";

    private static final String[] TABS = { "inicio", "mapa", "lineas", "avisos" };
    private static final String[] LABELS = { "Favoritas", "Mapa", "Líneas", "Avisos" };
    private static final int[] ICONS = { R.drawable.glass_ic_star, R.drawable.glass_ic_map, R.drawable.glass_ic_bus, R.drawable.glass_ic_campaign };

    private FrameLayout overlay, bar;
    private LinearLayout row;
    private TextView badge;
    private final FrameLayout[] items = new FrameLayout[4];
    private final ImageView[] iconViews = new ImageView[4];
    private final TextView[] labelViews = new TextView[4];
    private String active = "inicio";
    private boolean hidden = false;   // escondida un rato (p. ej. en «Ver dónde va», a pantalla completa)
    private boolean dark = false, dragging = false;
    private int badgeCount = 0, bottomInset = 0, hoverIdx = -1;
    private RuntimeShader shader;
    private Bitmap iconsBmp, badgeBmp;
    private float pillX = -1, pillTargetX = 0, lift = 0, pillVel = 0;
    // ajustes de la lente (valores por defecto = LiquidBottomTabs de Kyant0)
    private float lensH = 10f, lensA = 14f, lensDepth = 0f, lensChroma = 1f, lensTint = 0.5f;
    private Integer accentColor = null;   // primario del tema web (p. ej. el azul de Material You)
    private ValueAnimator settle, liftAnim;

    private void readAccent(PluginCall call) {
        String a = call.getString("accent", null);
        if (a != null && a.matches("#[0-9a-fA-F]{6}")) { try { accentColor = Color.parseColor(a); } catch (Exception ignored) {} }
    }
    private int accentColor() {
        if (accentColor != null) return accentColor;
        return dark ? Color.parseColor("#F8485E") : Color.parseColor("#C8102E");
    }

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
        readAccent(call);
        readLens(call);
        getActivity().runOnUiThread(() -> {
            if (overlay == null) build();
            styleItems();
            bar.post(() -> { pillX = -1; snapPillToActive(); renderIcons(); applyShader(); });
            JSObject r = new JSObject();
            r.put("height", Math.round((dp(64) + dp(12) + bottomInset) / getContext().getResources().getDisplayMetrics().density));
            call.resolve(r);
        });
    }

    @PluginMethod
    public void disable(PluginCall call) {
        getActivity().runOnUiThread(() -> {
            WebView wv = getBridge().getWebView();
            wv.setRenderEffect(null);
            if (overlay != null) { ((ViewGroup) overlay.getParent()).removeView(overlay); overlay = null; }
            call.resolve();
        });
    }

    /** Esconde la barra (y su cristal) sin desmontarla: {hidden: true|false} */
    @PluginMethod
    public void setHidden(PluginCall call) {
        hidden = Boolean.TRUE.equals(call.getBoolean("hidden", false));
        getActivity().runOnUiThread(() -> {
            if (overlay != null) {
                overlay.setVisibility(hidden ? View.GONE : View.VISIBLE);
                if (hidden) getBridge().getWebView().setRenderEffect(null);
                else if (bar != null) bar.post(this::applyShader);
            }
            call.resolve();
        });
    }

    @PluginMethod
    public void setActive(PluginCall call) {
        String t = call.getString("tab", "inicio");
        getActivity().runOnUiThread(() -> {
            boolean changed = !t.equals(active);
            active = t;
            if (overlay != null && changed && !dragging) { styleItems(); renderIcons(); settleTo(indexOf(active)); }
            call.resolve();
        });
    }

    @PluginMethod
    public void setBadge(PluginCall call) {
        badgeCount = call.getInt("count", 0);
        getActivity().runOnUiThread(() -> { if (overlay != null) { styleItems(); renderIcons(); applyShader(); } call.resolve(); });
    }

    @PluginMethod
    public void setLens(PluginCall call) {
        readLens(call);
        getActivity().runOnUiThread(() -> {
            if (overlay != null) {
                applyShader();
                // vista previa: la lente solo refracta con la píldora levantada, así que se levanta un momento
                if (!dragging) {
                    animateLift(1f, 160);
                    if (bar != null) {
                        bar.removeCallbacks(dropPreview);
                        bar.postDelayed(dropPreview, 1100);
                    }
                }
            }
            call.resolve();
        });
    }

    private final Runnable dropPreview = () -> { if (!dragging) animateLift(0f, 360); };

    /** height/amount en dp, depth 0-1, chroma 0-1, tint 0-1 (los que falten se quedan como están). */
    private void readLens(PluginCall call) {
        Float h = call.getFloat("height"), a = call.getFloat("amount"), d = call.getFloat("depth"), c = call.getFloat("chroma"), ti = call.getFloat("tint");
        if (h != null) lensH = Math.max(0f, Math.min(40f, h));
        if (a != null) lensA = Math.max(0f, Math.min(48f, a));
        if (d != null) lensDepth = Math.max(0f, Math.min(1f, d));
        if (c != null) lensChroma = Math.max(0f, Math.min(1f, c));
        if (ti != null) lensTint = Math.max(0f, Math.min(1f, ti));
    }

    @PluginMethod
    public void setDark(PluginCall call) {
        dark = Boolean.TRUE.equals(call.getBoolean("dark", false));
        readAccent(call);
        getActivity().runOnUiThread(() -> { if (overlay != null) { styleItems(); renderIcons(); applyShader(); } call.resolve(); });
    }

    // ---------------- vistas (solo para medir y recibir toques; lo visible lo pinta el shader) ----------------
    private void build() {
        Activity a = getActivity();
        ViewGroup root = a.findViewById(android.R.id.content);
        overlay = new FrameLayout(a);
        root.addView(overlay, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        bar = new FrameLayout(a);
        FrameLayout.LayoutParams blp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(64), Gravity.BOTTOM);
        blp.leftMargin = dp(16); blp.rightMargin = dp(16); blp.bottomMargin = dp(12);
        overlay.addView(bar, blp);

        row = new LinearLayout(a);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setAlpha(0f);   // invisible en pantalla: se dibuja en un bitmap que usa el shader
        bar.addView(row, new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        for (int i = 0; i < 4; i++) {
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
            tv.setSingleLine(true);
            // ancho de toda la pestaña: con WRAP_CONTENT se medía en normal y al pasar a negrita se cortaba ("Favorita")
            LinearLayout.LayoutParams tlp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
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
                badge.setMinWidth(dp(18));
                FrameLayout.LayoutParams bp = new FrameLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(18), Gravity.CENTER_HORIZONTAL | Gravity.TOP);
                bp.topMargin = dp(5); bp.leftMargin = dp(22);
                item.addView(badge, bp);
            }
            items[i] = item; iconViews[i] = iv; labelViews[i] = tv;
            row.addView(item, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1f));
        }

        bar.setOnTouchListener(this::onBarTouch);

        ViewCompat.setOnApplyWindowInsetsListener(overlay, (v, ins) -> {
            Insets sys = ins.getInsets(WindowInsetsCompat.Type.systemBars());
            bottomInset = sys.bottom;
            FrameLayout.LayoutParams lp = (FrameLayout.LayoutParams) bar.getLayoutParams();
            lp.bottomMargin = dp(12) + bottomInset;
            bar.setLayoutParams(lp);
            bar.post(() -> { snapPillToActive(); applyShader(); });
            return ins;
        });
        ViewCompat.requestApplyInsets(overlay);
        bar.addOnLayoutChangeListener((v, l, t, r, b, ol, ot, or, ob) -> {
            if (r - l != or - ol || b - t != ob - ot) { renderIcons(); snapPillToActive(); }
            applyShader();
        });
    }

    private int indexOf(String tab) { for (int i = 0; i < 4; i++) if (TABS[i].equals(tab)) return i; return 0; }
    private float centerOf(int i) { FrameLayout it = items[i]; return it == null ? 0 : it.getLeft() + it.getWidth() / 2f; }
    private int tabAt(float x) { int w = Math.max(1, bar.getWidth()); return Math.max(0, Math.min(3, (int) (x / (w / 4f)))); }

    private void snapPillToActive() {
        if (bar == null || bar.getWidth() == 0) return;
        if (pillX < 0 || (!dragging && (settle == null || !settle.isRunning()))) pillX = centerOf(indexOf(active));
        pillTargetX = pillX;
    }

    private void styleItems() {
        int fg = dark ? Color.parseColor("#E9EEEC") : Color.parseColor("#2A3330");
        int accent = accentColor();
        int idx = indexOf(active);
        for (int i = 0; i < 4; i++) {
            boolean on = i == idx;
            iconViews[i].setColorFilter(on ? accent : fg);
            labelViews[i].setTextColor(on ? accent : fg);
            labelViews[i].setTypeface(on ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT);
        }
        if (badge != null) {
            badge.setVisibility(badgeCount > 0 ? View.VISIBLE : View.GONE);
            badge.setText(String.valueOf(badgeCount));
        }
    }

    /** Dibuja iconos y textos en un bitmap que el shader compone (y amplía dentro de la lente). */
    private void renderIcons() {
        if (row == null || row.getWidth() == 0 || row.getHeight() == 0) return;
        // a ICON_SS× la resolución de pantalla: la lente amplía los iconos y, a 1×, se veían pixelados
        int bw = row.getWidth() * ICON_SS, bh = row.getHeight() * ICON_SS;
        if (iconsBmp == null || iconsBmp.getWidth() != bw || iconsBmp.getHeight() != bh) {
            iconsBmp = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888);
            badgeBmp = Bitmap.createBitmap(bw, bh, Bitmap.Config.ARGB_8888);
        }
        // el globo de avisos va en su propia capa: así la píldora no lo tiñe del color de acento
        boolean showBadge = badge != null && badge.getVisibility() == View.VISIBLE;
        if (showBadge) badge.setVisibility(View.INVISIBLE);
        iconsBmp.eraseColor(Color.TRANSPARENT);
        Canvas ic = new Canvas(iconsBmp);
        ic.scale(ICON_SS, ICON_SS);
        row.draw(ic);
        badgeBmp.eraseColor(Color.TRANSPARENT);
        if (showBadge) {
            badge.setVisibility(View.VISIBLE);
            Canvas c = new Canvas(badgeBmp);
            c.scale(ICON_SS, ICON_SS);
            float x = 0, y = 0;
            for (View v = badge; v != null && v != row; v = (View) v.getParent()) { x += v.getLeft() + v.getTranslationX(); y += v.getTop() + v.getTranslationY(); }
            c.translate(x, y);
            badge.draw(c);
        }
        setInputs();
    }

    private void setInputs() {
        if (shader == null) return;
        Bitmap empty = null;
        if (iconsBmp == null || badgeBmp == null) empty = Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888);
        shader.setInputShader("icons", hiRes(iconsBmp != null ? iconsBmp : empty, iconsBmp != null));
        shader.setInputShader("badges", hiRes(badgeBmp != null ? badgeBmp : empty, badgeBmp != null));
    }

    private static final int ICON_SS = 2;   // 2x: al reducir a la barra el filtro lineal promedia 2x2 exactos (sin dientes)

    /** Shader del bitmap en coordenadas de la vista (escala 1/ICON_SS) y con filtrado lineal: nítido al ampliarlo. */
    private static BitmapShader hiRes(Bitmap b, boolean scaled) {
        BitmapShader s = new BitmapShader(b, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP);
        if (scaled) { Matrix m = new Matrix(); m.setScale(1f / ICON_SS, 1f / ICON_SS); s.setLocalMatrix(m); }
        if (Build.VERSION.SDK_INT >= 33) s.setFilterMode(BitmapShader.FILTER_MODE_LINEAR);
        return s;
    }

    // ---------------- interacción: la píldora se levanta, sigue al dedo y cae con rebote ----------------
    private final Choreographer.FrameCallback follow = new Choreographer.FrameCallback() {
        @Override public void doFrame(long t) {
            if (!dragging || overlay == null) return;
            float before = pillX;
            pillX += (pillTargetX - pillX) * 0.28f;          // muelle suave hacia el dedo
            // velocidad (px por fotograma, suavizada) para aplastar la píldora al arrastrar, como Kyant0
            pillVel += ((pillX - before) - pillVel) * 0.35f;
            applyShader();
            Choreographer.getInstance().postFrameCallback(this);
        }
    };

    private boolean onBarTouch(View v, MotionEvent e) {
        float x = Math.max(dp(30), Math.min(bar.getWidth() - dp(30), e.getX()));
        switch (e.getActionMasked()) {
            case MotionEvent.ACTION_DOWN:
                if (settle != null) settle.cancel();
                dragging = true;
                pillTargetX = x;
                hoverIdx = tabAt(e.getX());
                animateLift(1f, 170);
                v.performHapticFeedback(HapticFeedbackConstants.CONTEXT_CLICK);
                Choreographer.getInstance().postFrameCallback(follow);
                return true;
            case MotionEvent.ACTION_MOVE:
                pillTargetX = x;
                int h = tabAt(e.getX());
                if (h != hoverIdx) { hoverIdx = h; v.performHapticFeedback(HapticFeedbackConstants.CLOCK_TICK); }
                return true;
            case MotionEvent.ACTION_UP:
            case MotionEvent.ACTION_CANCEL:
                dragging = false;
                int idx = e.getActionMasked() == MotionEvent.ACTION_UP ? tabAt(e.getX()) : indexOf(active);
                boolean changed = !TABS[idx].equals(active);
                active = TABS[idx];
                styleItems(); renderIcons();
                settleTo(idx);
                animateLift(0f, 320);
                if (e.getActionMasked() == MotionEvent.ACTION_UP) {
                    v.performHapticFeedback(changed ? HapticFeedbackConstants.CONFIRM : HapticFeedbackConstants.CONTEXT_CLICK);
                    JSObject d = new JSObject();
                    d.put("tab", active);
                    notifyListeners("tap", d);
                }
                return true;
        }
        return false;
    }

    private void animateLift(float to, long ms) {
        if (liftAnim != null) liftAnim.cancel();
        liftAnim = ValueAnimator.ofFloat(lift, to);
        liftAnim.setDuration(ms);
        liftAnim.setInterpolator(new DecelerateInterpolator());
        liftAnim.addUpdateListener(an -> { lift = (float) an.getAnimatedValue(); if (!dragging) applyShader(); });
        liftAnim.start();
    }

    private void settleTo(int idx) {
        if (bar == null || bar.getWidth() == 0) return;
        if (settle != null) settle.cancel();
        float from = pillX < 0 ? centerOf(idx) : pillX, to = centerOf(idx);
        settle = ValueAnimator.ofFloat(from, to);
        settle.setDuration(460);
        settle.setInterpolator(new OvershootInterpolator(1.8f));   // pequeño rebote al caer
        settle.addUpdateListener(an -> { float nx = (float) an.getAnimatedValue(); pillVel += ((nx - pillX) - pillVel) * 0.35f; pillX = nx; pillTargetX = pillX; applyShader(); });
        settle.addListener(new android.animation.AnimatorListenerAdapter() {
            @Override public void onAnimationEnd(android.animation.Animator a) { pillVel = 0; applyShader(); }
        });
        settle.start();
    }

    // ---------------- shader ----------------
    @RequiresApi(33)
    private void applyShader() {
        if (overlay == null || bar == null || bar.getWidth() == 0) return;
        WebView wv = getBridge().getWebView();
        if (hidden) { wv.setRenderEffect(null); return; }
        int[] wl = new int[2], bl = new int[2];
        wv.getLocationInWindow(wl);
        bar.getLocationInWindow(bl);
        float l = bl[0] - wl[0], t = bl[1] - wl[1], bw = bar.getWidth(), bh = bar.getHeight();
        try {
            if (shader == null) {
                shader = new RuntimeShader(GLASS_AGSL);
                android.util.Log.i("GlassNav", "shader AGSL compilado");
                if (iconsBmp == null) renderIcons();
                setInputs();
            }
            // la píldora (como el indicador de Kyant0): al pulsar crece 78/56 ≈ ×1,39 y se aplasta según la velocidad (±20 %)
            float itemW = bw / 4f;
            float scale = 1f + (78f / 56f - 1f) * lift;
            float squash = Math.max(-0.2f, Math.min(0.2f, Math.abs(pillVel) / dp(6) * 0.2f)) * lift;
            float pw = (itemW - dp(8)) * scale * (1f + squash);
            float ph = (bh - dp(12)) * scale * (1f - squash);
            shader.setFloatUniform("lensK", dp(lensH), dp(lensA));   // refractionHeight · refractionAmount (dp)
            shader.setFloatUniform("lensP", lensDepth, lensChroma, lensTint, 0f);
            shader.setFloatUniform("barK", Math.min(dp(lensH * 2.4f), bh * 0.45f), dp(lensA * 1.7f));   // barra: banda ~24dp y ~24dp de refracción con los valores por defecto
            float px = (pillX < 0 ? itemW / 2f : pillX);
            shader.setFloatUniform("bar", l, t, l + bw, t + bh);
            shader.setFloatUniform("radius", bh / 2f);
            shader.setFloatUniform("dark", dark ? 1f : 0f);
            shader.setFloatUniform("pill", l + px - pw / 2f, t + bh / 2f - ph / 2f, l + px + pw / 2f, t + bh / 2f + ph / 2f);
            shader.setFloatUniform("lift", lift);
            int ac = accentColor();
            shader.setFloatUniform("accent", Color.red(ac) / 255f, Color.green(ac) / 255f, Color.blue(ac) / 255f);
            wv.setRenderEffect(RenderEffect.createRuntimeShaderEffect(shader, "content"));
        } catch (Exception e) {
            android.util.Log.e("GlassNav", "shader AGSL no disponible: " + e.getMessage());
            wv.setRenderEffect(null);
            row.setAlpha(1f);
            GradientDrawable fallback = new GradientDrawable();
            fallback.setCornerRadius(bh / 2f);
            fallback.setColor(dark ? Color.argb(235, 30, 36, 34) : Color.argb(235, 245, 251, 247));
            bar.setBackground(fallback);
        }
        int hDp = Math.round((bh + dp(12) + bottomInset) / getContext().getResources().getDisplayMetrics().density);
        if (hDp != lastHeightDp) {
            lastHeightDp = hDp;
            JSObject h = new JSObject();
            h.put("height", hDp);
            notifyListeners("height", h);
        }
    }
    private int lastHeightDp = -1;
}
