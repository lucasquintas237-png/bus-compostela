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

struct ActividadLlegada: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LlegadaAttributes.self) { ctx in
            HStack(spacing: 12) {
                ChapaW(t: ctx.attributes.sinoptico, estilo: ctx.attributes.estilo).scaleEffect(1.3).frame(width: 48)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ctx.attributes.parada).font(.headline).lineLimit(1)
                    Text("Hacia \(ctx.attributes.destino)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text(timerInterval: Date.now...max(Date.now, ctx.state.llega), countsDown: true)
                    .font(.title2.weight(.semibold)).monospacedDigit().multilineTextAlignment(.trailing).frame(width: 80)
            }
            .padding()
            .activityBackgroundTint(Color(.systemBackground).opacity(0.6))
            .widgetURL(URL(string: "buscompostela://parada/\(ctx.attributes.paradaId)"))
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { ChapaW(t: ctx.attributes.sinoptico, estilo: ctx.attributes.estilo) }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(timerInterval: Date.now...max(Date.now, ctx.state.llega), countsDown: true).monospacedDigit().frame(width: 64)
                }
                DynamicIslandExpandedRegion(.bottom) { Text("Llega a \(ctx.attributes.parada)").font(.caption).lineLimit(1) }
            } compactLeading: {
                Text(ctx.attributes.sinoptico).font(.caption.weight(.bold)).foregroundStyle(Color(hex: ctx.attributes.estilo))
            } compactTrailing: {
                Text(timerInterval: Date.now...max(Date.now, ctx.state.llega), countsDown: true).monospacedDigit().frame(width: 44)
            } minimal: {
                Image(systemName: "bus.fill").foregroundStyle(Color(hex: ctx.attributes.estilo))
            }
            .widgetURL(URL(string: "buscompostela://parada/\(ctx.attributes.paradaId)"))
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
