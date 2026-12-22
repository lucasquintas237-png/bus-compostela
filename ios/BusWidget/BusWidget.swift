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
    func snapshot(for c: ElegirParada, in context: Context) async -> EntradaParada {
        // en la galería, el ejemplo al momento: sin esperar a la red
        if context.isPreview { return placeholder(in: context) }
        return await entrada(c.parada) ?? placeholder(in: context)
    }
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
    /// "ya", "12 min" o, desde una hora, la hora ("mañana 07:32"): de noche STELA ya da el primero de mañana
    func espera(_ d: Date, ya: String = "ya") -> String {
        let m = min(d)
        if m == 0 { return ya }
        if m < 60 { return "\(m) min" }
        let h = d.hora
        return Calendar.current.isDate(d, inSameDayAs: e.date) ? h : "mañana \(h)"
    }
    var visibles: [LineaW] { e.lineas.filter { $0.llega > e.date.addingTimeInterval(-60) } }

    var body: some View {
        switch familia {
        case .accessoryInline:
            if let l = visibles.first { Text("\(l.sinoptico) \(espera(l.llega)) · \(e.nombre)") } else { Text(e.nombre) }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(e.nombre).font(.caption.weight(.semibold)).lineLimit(1)
                ForEach(visibles.prefix(2), id: \.sinoptico) { l in
                    Text("\(l.sinoptico)  \(espera(l.llega))").font(.caption).monospacedDigit()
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
                        Text(espera(l.llega, ya: "Ya")).font(.subheadline.weight(.semibold)).monospacedDigit()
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
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    AnilloLlegada(a: ctx.attributes, s: ctx.state, tam: 44)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(ctx.attributes.sinoptico) · Hacia \(ctx.attributes.destino)").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(ctx.attributes.parada).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.top, 4)
                    Spacer(minLength: 4)
                    CuentaLlegada(a: ctx.attributes, s: ctx.state, fuente: .system(size: 28, weight: .semibold, design: .rounded), color: .primary)
                }
                RecorridoVivo(a: ctx.attributes, s: ctx.state)
                HStack {
                    if ctx.state.conGPS {
                        Text("GPS hace \(Text(ctx.state.actualizado, style: .relative))").font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                    }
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
                // arriba: el bus en su anillo que se cierra solo, la línea y la cuenta atrás grande
                DynamicIslandExpandedRegion(.leading) {
                    AnilloLlegada(a: ctx.attributes, s: ctx.state).padding(.leading, 4).padding(.top, 2)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    CuentaLlegada(a: ctx.attributes, s: ctx.state).padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    CabeceraIsla(a: ctx.attributes).padding(.top, 4)
                }
                // abajo: el recorrido que le queda con el bus deslizándose y el botón de cancelar
                DynamicIslandExpandedRegion(.bottom) {
                    RecorridoVivo(a: ctx.attributes, s: ctx.state, enIsla: true)
                        .padding(.horizontal, 6).padding(.top, 4)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: "bus.fill").font(.caption2)
                    Text(ctx.attributes.sinoptico).font(.caption.weight(.bold))
                }
                .foregroundStyle(Color.sobreNegro(ctx.attributes.estilo))
            } compactTrailing: {
                Text(timerInterval: Date.now...max(Date.now.addingTimeInterval(1), ctx.state.llega), countsDown: true)
                    .monospacedDigit().multilineTextAlignment(.trailing).frame(width: 44)
                    .foregroundStyle(Color.sobreNegro(ctx.attributes.estilo))
            } minimal: {
                AnilloLlegada(a: ctx.attributes, s: ctx.state, tam: 22)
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
        WidgetIr()
        ActividadLlegada()
        ControlCasa()
        ControlTrabajo()
        ControlCerca()
    }
}
