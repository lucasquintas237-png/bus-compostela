import WidgetKit
import SwiftUI
import AppIntents
import CoreLocation

// MARK: - Widget "Volver a casa" / "Ir al trabajo": desde donde estás, el mejor bus ahora mismo
// El widget no puede leer los sitios guardados en la app (eso pediría un App Group firmado), así que la dirección
// se escribe en el propio widget (Mantén pulsado › Editar). La ruta la calcula el servidor (/api/ir).

struct ElegirDestino: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Ir a un sitio"
    static let description = IntentDescription("El mejor bus desde donde estás hasta tu casa, tu trabajo o cualquier sitio de Santiago")
    @Parameter(title: "Nombre", default: "Casa") var nombre: String
    @Parameter(title: "Dirección", default: "") var direccion: String
}

struct TramoIr: Decodable, Hashable {
    let tipo: String
    let min: Int?
    let sinoptico: String?
    let estilo: String?
    let sube: ParadaIr?
    let espera: Int?
    let viaje: Int?
    struct ParadaIr: Decodable, Hashable { let id: Int; let nombre: String }
}
struct OpcionIr: Decodable, Hashable {
    let total: Int
    let salirEn: Int
    let conTiempoReal: Bool
    let tramos: [TramoIr]
    var buses: [TramoIr] { tramos.filter { $0.tipo == "bus" } }
}
struct SitioIr: Codable { let nombre: String; let lat: Double; let lon: Double }

struct EntradaIr: TimelineEntry {
    enum Estado { case ok(OpcionIr, calculado: Date), sinDireccion, sinUbicacion, yaEstas, sinBus, fallo }
    let date: Date
    let nombre: String
    let estado: Estado
}

/// Una sola posición para el widget (con el permiso de ubicación que ya tiene la app)
@MainActor final class UbicacionWidget: NSObject, CLLocationManagerDelegate {
    private let lm = CLLocationManager()
    private var cont: CheckedContinuation<CLLocation?, Never>?
    static func una() async -> CLLocation? { await UbicacionWidget().pedir() }
    func pedir() async -> CLLocation? {
        guard lm.isAuthorizedForWidgetUpdates else { return nil }
        if let l = lm.location, l.timestamp.timeIntervalSinceNow > -120 { return l }
        return await withCheckedContinuation { c in
            cont = c
            lm.delegate = self
            lm.desiredAccuracy = kCLLocationAccuracyHundredMeters
            lm.requestLocation()
            // sin señal de GPS iOS puede tardar más de lo que deja a un widget: a los 8 s, la última posición conocida
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(8))
                self.cont?.resume(returning: self.lm.location); self.cont = nil
            }
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        Task { @MainActor in self.cont?.resume(returning: l.last); self.cont = nil }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {
        Task { @MainActor in self.cont?.resume(returning: m.location); self.cont = nil }
    }
}

struct ProveedorIr: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> EntradaIr {
        EntradaIr(date: .now, nombre: "Casa", estado: .ok(OpcionIr(total: 18, salirEn: 4, conTiempoReal: true, tramos: [
            TramoIr(tipo: "pie", min: 3, sinoptico: nil, estilo: nil, sube: nil, espera: nil, viaje: nil),
            TramoIr(tipo: "bus", min: nil, sinoptico: "L6", estilo: "#6f1a5f", sube: .init(id: 410, nombre: "Praza de Galicia nº 3"), espera: 4, viaje: 9),
            TramoIr(tipo: "pie", min: 2, sinoptico: nil, estilo: nil, sube: nil, espera: nil, viaje: nil)]), calculado: .now))
    }
    func snapshot(for c: ElegirDestino, in context: Context) async -> EntradaIr {
        context.isPreview ? placeholder(in: context) : await entrada(c)
    }
    func timeline(for c: ElegirDestino, in context: Context) async -> Timeline<EntradaIr> {
        let e = await entrada(c)
        guard case .ok = e.estado else { return Timeline(entries: [e], policy: .after(.now.addingTimeInterval(10 * 60))) }
        // una entrada por minuto ("sal en 4 min", "3 min"…); iOS vuelve a calcular en unos minutos
        let es = (0..<12).map { i in EntradaIr(date: e.date.addingTimeInterval(Double(i) * 60), nombre: e.nombre, estado: e.estado) }
        return Timeline(entries: es, policy: .after(.now.addingTimeInterval(5 * 60)))
    }

    /// La dirección escrita en el widget, buscada una sola vez: se guarda su posición en el propio widget
    /// (antes se mandaba la dirección de casa al servidor cada pocos minutos)
    static func lugar(_ dir: String) async -> SitioIr? {
        let clave = "lugar:" + dir.lowercased()
        if let d = UserDefaults.standard.data(forKey: clave), let s = try? JSONDecoder().decode(SitioIr.self, from: d) { return s }
        guard let s = try? await API.get("lugares?q=\(API.q(dir))", as: [SitioIr].self).first else { return nil }
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: clave) }
        return s
    }

    func entrada(_ c: ElegirDestino) async -> EntradaIr {
        let nombre = c.nombre.isEmpty ? "Casa" : c.nombre
        let dir = c.direccion.trimmingCharacters(in: .whitespaces)
        guard dir.count >= 3 else { return EntradaIr(date: .now, nombre: nombre, estado: .sinDireccion) }
        guard let sitio = await ProveedorIr.lugar(dir) else { return EntradaIr(date: .now, nombre: nombre, estado: .fallo) }
        guard let aqui = await UbicacionWidget.una() else { return EntradaIr(date: .now, nombre: nombre, estado: .sinUbicacion) }
        let o = aqui.coordinate
        if CLLocation(latitude: sitio.lat, longitude: sitio.lon).distance(from: aqui) < 200 {
            return EntradaIr(date: .now, nombre: nombre, estado: .yaEstas)
        }
        guard let ops = try? await API.get("ir?desde=\(API.aprox(o.latitude)),\(API.aprox(o.longitude))&hasta=\(API.aprox(sitio.lat)),\(API.aprox(sitio.lon))", as: [OpcionIr].self) else {
            return EntradaIr(date: .now, nombre: nombre, estado: .fallo)
        }
        guard let op = ops.first else { return EntradaIr(date: .now, nombre: nombre, estado: .sinBus) }
        return EntradaIr(date: .now, nombre: nombre, estado: .ok(op, calculado: .now))
    }
}

struct VistaIr: View {
    let e: EntradaIr
    @Environment(\.widgetFamily) var familia

    var icono: String {
        switch e.nombre.lowercased() { case "casa": "house.fill"; case "trabajo": "briefcase.fill"; default: "mappin.circle.fill" }
    }
    /// minutos que quedan para salir en esta entrada del timeline
    func salirEn(_ op: OpcionIr, _ calculado: Date) -> Int { op.salirEn - Int(e.date.timeIntervalSince(calculado) / 60) }
    func llegada(_ op: OpcionIr, _ calculado: Date) -> String {
        calculado.addingTimeInterval(Double(op.total) * 60).hora
    }
    var mensaje: String? {
        switch e.estado {
        case .sinDireccion: "Mantén pulsado › Editar y escribe la dirección"
        case .sinUbicacion: "Abre la app y permite la ubicación"
        case .yaEstas: "Ya estás aquí"
        case .sinBus: "Ahora no hay bus"
        case .fallo: "Sin datos ahora"
        case .ok: nil
        }
    }

    var body: some View {
        switch familia {
        case .accessoryInline:
            if case .ok(let op, let c) = e.estado, let b = op.buses.first {
                Text("\(e.nombre): \(b.sinoptico ?? "") · \(textoSalir(salirEn(op, c)))")
            } else { Text("\(e.nombre): \(mensaje ?? "")") }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label(e.nombre, systemImage: icono).font(.caption.weight(.semibold))
                if case .ok(let op, let c) = e.estado {
                    if !op.buses.isEmpty {
                        Text("\(op.buses.compactMap(\.sinoptico).joined(separator: " → ")) · \(textoSalir(salirEn(op, c)))").font(.caption)
                    } else { Text("Mejor andando · \(op.total) min").font(.caption) }
                    Text("Llegas a las \(llegada(op, c))").font(.caption).foregroundStyle(.secondary)
                } else { Text(mensaje ?? "").font(.caption).lineLimit(2) }
            }
        default:
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: icono).foregroundStyle(Color.stela)
                    Text(e.nombre).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                }
                if case .ok(let op, let c) = e.estado {
                    if op.buses.isEmpty {
                        Text("Mejor andando").font(.subheadline.weight(.semibold))
                        Text("\(op.total) min").font(.caption).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(Array(op.buses.enumerated()), id: \.offset) { _, b in ChapaW(t: b.sinoptico ?? "", estilo: b.estilo) }
                        }
                        let s = salirEn(op, c)
                        Text(textoSalir(s)).font(.title3.weight(.bold)).monospacedDigit()
                            .foregroundStyle(s <= 0 ? Color.orange : Color.primary).minimumScaleFactor(0.7).lineLimit(1)
                        if familia != .systemSmall, let b = op.buses.first, let p = b.sube {
                            Text("Desde \(p.nombre)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Text("Llegas a las \(llegada(op, c))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Spacer(minLength: 0)
                    Text(mensaje ?? "").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    func textoSalir(_ m: Int) -> String { m <= 0 ? "Sal ya" : "Sal en \(m) min" }
}

struct WidgetIr: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "ir", intent: ElegirDestino.self, provider: ProveedorIr()) { e in
            VistaIr(e: e)
                .containerBackground(.fill.tertiary, for: .widget)
                .widgetURL(URL(string: ["casa", "trabajo"].contains(e.nombre.lowercased()) ? "buscompostela://\(e.nombre.lowercased())" : "buscompostela://cerca"))
        }
        .configurationDisplayName("Casa y Trabajo")
        .description("El mejor bus desde donde estás. Mantén pulsado › Editar para poner el nombre y la dirección")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryInline])
    }
}
