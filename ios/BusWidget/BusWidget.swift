import WidgetKit
import SwiftUI
import AppIntents
import ActivityKit

// MARK: - Widget de una parada (pantalla de inicio y de bloqueo)

struct ElegirParada: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Parada"
    static let description = IntentDescription("Los próximos buses de una parada de Santiago")
    @Parameter(title: "Número de parada", default: 409) var parada: Int
}

struct LineaW: Hashable { let sinoptico: String; let estilo: String?; let llega: Date }

struct EntradaParada: TimelineEntry {
    let date: Date
    let id: Int
    let nombre: String
    let lineas: [LineaW]
    let fallo: Bool
}

struct Proveedor: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> EntradaParada {
        EntradaParada(date: .now, id: 409, nombre: "Praza de Galicia",
                      lineas: [LineaW(sinoptico: "L5", estilo: "#f18b52", llega: .now.addingTimeInterval(240)), LineaW(sinoptico: "C1", estilo: "#dddddd", llega: .now.addingTimeInterval(720))], fallo: false)
    }
    func snapshot(for c: ElegirParada, in context: Context) async -> EntradaParada { await entrada(c.parada) ?? placeholder(in: context) }
    func timeline(for c: ElegirParada, in context: Context) async -> Timeline<EntradaParada> {
        guard let e = await entrada(c.parada) else {
            return Timeline(entries: [EntradaParada(date: .now, id: c.parada, nombre: "Parada \(c.parada)", lineas: [], fallo: true)], policy: .after(.now.addingTimeInterval(300)))
        }
        // una entrada por minuto con los tiempos descontados; iOS vuelve a pedir datos en unos minutos
        let entradas = (0..<15).map { i in EntradaParada(date: e.date.addingTimeInterval(Double(i) * 60), id: e.id, nombre: e.nombre, lineas: e.lineas, fallo: false) }
        return Timeline(entries: entradas, policy: .after(.now.addingTimeInterval(5 * 60)))
    }
    func entrada(_ id: Int) async -> EntradaParada? {
        guard let p = try? await API.get("paradas/\(id)", as: Parada.self) else { return nil }
        let ls = (p.lineas ?? []).sorted { $0.min < $1.min }.map { LineaW(sinoptico: $0.sinoptico, estilo: $0.estilo, llega: Date.now.addingTimeInterval(Double($0.min) * 60)) }
        return EntradaParada(date: .now, id: id, nombre: p.nombre, lineas: ls, fallo: false)
    }
}

struct ChapaW: View {
    let t: String; let estilo: String?
    var body: some View {
        Text(t).font(.caption.weight(.bold)).foregroundStyle(Color.sobre(estilo)).lineLimit(1).minimumScaleFactor(0.6)
            .frame(width: 34, height: 22).background(Color(hex: estilo ?? "#607d8b"), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct VistaParada: View {
    let e: EntradaParada
    @Environment(\.widgetFamily) var familia

    func min(_ d: Date) -> Int { max(0, Int((d.timeIntervalSince(e.date) / 60).rounded())) }
    var visibles: [LineaW] { e.lineas.filter { $0.llega > e.date.addingTimeInterval(-60) } }

    var body: some View {
        switch familia {
        case .accessoryInline:
            if let l = visibles.first { Text("\(l.sinoptico) \(min(l.llega) == 0 ? "ya" : "\(min(l.llega)) min") · \(e.nombre)") } else { Text(e.nombre) }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(e.nombre).font(.caption.weight(.semibold)).lineLimit(1)
                ForEach(visibles.prefix(2), id: \.sinoptico) { l in
                    Text("\(l.sinoptico)  \(min(l.llega) == 0 ? "ya" : "\(min(l.llega)) min")").font(.caption).monospacedDigit()
                }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(e.nombre).font(.caption.weight(.semibold)).lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "bus.fill").font(.caption).foregroundStyle(Color.stela)
                }
                if e.fallo { Text("Sin datos ahora").font(.caption).foregroundStyle(.secondary) }
                else if visibles.isEmpty { Text("Sin buses próximos").font(.caption).foregroundStyle(.secondary) }
                ForEach(visibles.prefix(familia == .systemSmall ? 3 : 4), id: \.sinoptico) { l in
                    HStack(spacing: 8) {
                        ChapaW(t: l.sinoptico, estilo: l.estilo)
                        Spacer(minLength: 0)
                        Text(min(l.llega) == 0 ? "Ya" : "\(min(l.llega)) min").font(.subheadline.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(min(l.llega) <= 2 ? .green : .primary)
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}

struct WidgetParada: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "parada", intent: ElegirParada.self, provider: Proveedor()) { e in
            VistaParada(e: e)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: "buscompostela://parada/\(e.id)"))
        }
        .configurationDisplayName("Próximos buses")
        .description("Elige una parada para ver sus próximos buses. Mantén pulsado el widget › Editar para cambiar el número")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Actividad en directo de "Avisarme": cuenta atrás en la pantalla bloqueada y la Dynamic Island

/// El recorrido del bus hasta tu parada, dibujado: la calle en el color de la línea, las paradas que le quedan,
/// el bus donde va según su GPS y tu parada al final. La fina barra de abajo avanza sola con el tiempo.
struct RecorridoVivo: View {
    let a: LlegadaAttributes
    let s: LlegadaAttributes.ContentState
    var compacto = false        // en la Dynamic Island hay poca altura: sin barra de tiempo y con el botón de cancelar en la fila de texto
    var color: Color { Color(hex: a.estilo) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let w = g.size.width, ini: CGFloat = 14, fin = w - 16
                let x = ini + (fin - ini) * CGFloat(s.conGPS ? max(0.04, min(0.92, s.avance)) : max(0.04, min(0.92, s.avance)))
                let n = min(s.quedan, 6)
                ZStack(alignment: .leading) {
                    // calle que queda (clara) y la recorrida (llena)
                    Capsule().fill(color.opacity(0.28)).frame(width: fin - ini, height: 6).offset(x: ini)
                    Capsule().fill(color).frame(width: max(6, x - ini), height: 6).offset(x: ini)
                    // paradas que le quedan, repartidas entre el bus y tu parada
                    ForEach(0..<n, id: \.self) { k in
                        Circle().fill(.white).stroke(color, lineWidth: 2.5).frame(width: 9, height: 9)
                            .offset(x: x + (fin - x) * CGFloat(k + 1) / CGFloat(n + 1) - 4.5)
                    }
                    // tu parada
                    Image(systemName: "mappin.circle.fill").font(.system(size: 22)).foregroundStyle(.white, Color.stela)
                        .offset(x: fin - 11)
                    // el bus
                    Image(systemName: "bus.fill").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.sobre(a.estilo))
                        .frame(width: 28, height: 28).background(color, in: Circle())
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                        .offset(x: x - 14)
                }
                .frame(height: 30)
            }
            .frame(height: 30)
            if !compacto {
                ProgressView(timerInterval: s.desde...max(s.desde.addingTimeInterval(1), s.llega), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear).tint(color.opacity(0.7)).scaleEffect(y: 0.6)
            }
            HStack(spacing: 4) {
                if s.retraso >= 2 {
                    Text("+\(s.retraso) min").font(.caption.weight(.bold)).foregroundStyle(.orange)
                        .padding(.horizontal, 5).background(Color.orange.opacity(0.2), in: Capsule())
                }
                if s.conGPS {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.caption2)
                    Text(s.quedan == 0 ? "Llegando a tu parada" : (s.siguientes.first.map { "Hacia \($0)" } ?? "En camino")).lineLimit(1)
                } else {
                    Image(systemName: "clock").font(.caption2)
                    Text("Según los minutos de STELA").lineLimit(1)
                }
                Spacer(minLength: 4)
                if s.conGPS && s.quedan > 0 { Text("\(s.quedan) parada\(s.quedan == 1 ? "" : "s")").monospacedDigit() }
                if compacto {
                    Button(intent: CancelarAvisoIntent(avisoId: a.avisoId)) {
                        Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain).foregroundStyle(.white).background(Color.red.opacity(0.85), in: Circle())
                    .accessibilityLabel("Cancelar aviso")
                }
            }
            .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ActividadLlegada: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LlegadaAttributes.self) { ctx in
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ChapaW(t: ctx.attributes.sinoptico, estilo: ctx.attributes.estilo)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Llega a \(ctx.attributes.parada)").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("Hacia \(ctx.attributes.destino)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(timerInterval: Date.now...max(Date.now, ctx.state.llega), countsDown: true)
                        .font(.title2.weight(.semibold)).monospacedDigit().multilineTextAlignment(.trailing).frame(width: 78)
                }
                RecorridoVivo(a: ctx.attributes, s: ctx.state)
                HStack {
                    Spacer()
                    Button(intent: CancelarAvisoIntent(avisoId: ctx.attributes.avisoId)) {
                        Label("Cancelar aviso", systemImage: "bell.slash.fill").font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered).tint(.red)
                }
            }
            .padding(16)
            .activityBackgroundTint(Color(.systemBackground).opacity(0.7))
            .widgetURL(URL(string: "buscompostela://dondeva/\(ctx.attributes.paradaId)/\(ctx.attributes.lineaId)"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        ChapaW(t: ctx.attributes.sinoptico, estilo: ctx.attributes.estilo)
                        Text(ctx.attributes.parada).font(.caption.weight(.semibold)).lineLimit(1)
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: Date.now...max(Date.now, ctx.state.llega), countsDown: true)
                        .font(.title3.weight(.semibold)).monospacedDigit().multilineTextAlignment(.trailing).frame(width: 70)
                        .foregroundStyle(Color(hex: ctx.attributes.estilo))
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // tocar la isla abre "Ver dónde va"; aquí solo el dibujo y el botón de cancelar, que caben en su altura
                    RecorridoVivo(a: ctx.attributes, s: ctx.state, compacto: true)
                        .padding(.horizontal, 6).padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 3) {
                    Image(systemName: "bus.fill").font(.caption2)
                    Text(ctx.attributes.sinoptico).font(.caption.weight(.bold))
                }
                .foregroundStyle(Color(hex: ctx.attributes.estilo))
            } compactTrailing: {
                Text(timerInterval: Date.now...max(Date.now, ctx.state.llega), countsDown: true)
                    .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 42)
            } minimal: {
                Image(systemName: "bus.fill").foregroundStyle(Color(hex: ctx.attributes.estilo))
            }
            .keylineTint(Color(hex: ctx.attributes.estilo))
            .widgetURL(URL(string: "buscompostela://dondeva/\(ctx.attributes.paradaId)/\(ctx.attributes.lineaId)"))
        }
    }
}
@main
struct BusWidgets: WidgetBundle {
    var body: some Widget {
        WidgetParada()
        ActividadLlegada()
    }
}
