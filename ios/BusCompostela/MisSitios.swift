import SwiftUI
import AppIntents
import CoreLocation
import UserNotifications

// MARK: - Casa y Trabajo: dos sitios guardados para ir con un toque, con la mejor opción en directo

enum MiSitio: String, CaseIterable, Identifiable {
    case casa, trabajo
    var id: String { rawValue }
    var titulo: String { self == .casa ? "Casa" : "Trabajo" }
    var icono: String { self == .casa ? "house.fill" : "briefcase.fill" }
    var accion: String { self == .casa ? "Volver a casa" : "Ir al trabajo" }
    fileprivate var clave: String { "miSitio." + rawValue }
}

@MainActor final class MisSitios: ObservableObject {
    static let shared = MisSitios()
    @Published private(set) var sitios: [MiSitio: Lugar] = [:]

    private init() {
        for s in MiSitio.allCases {
            if let d = UserDefaults.standard.data(forKey: s.clave), let l = try? JSONDecoder().decode(Lugar.self, from: d) { sitios[s] = l }
        }
        // capturas: un ejemplo de cada (sin guardarlo)
        if Demo.on && sitios.isEmpty {
            sitios[.casa] = Lugar(nombre: "Casa", detalle: "Rúa de San Pedro", lat: 42.8826, lon: -8.5372)
            sitios[.trabajo] = Lugar(nombre: "Trabajo", detalle: "Hospital Clínico", lat: 42.8698, lon: -8.5653)
        }
    }
    subscript(_ s: MiSitio) -> Lugar? { sitios[s] }
    var guardados: [(MiSitio, Lugar)] { MiSitio.allCases.compactMap { s in sitios[s].map { (s, $0) } } }

    /// se guarda con el nombre "Casa" o "Trabajo" y la dirección de detalle
    func guardar(_ l: Lugar, en s: MiSitio) {
        let extra = l.detalle.isEmpty || l.detalle == "Santiago de Compostela" ? "" : " · " + l.detalle
        let detalle = l.esUbicacion ? "Donde estabas al guardarlo" : l.nombre + extra
        let nuevo = Lugar(nombre: s.titulo, detalle: detalle, lat: l.lat, lon: l.lon)
        sitios[s] = nuevo
        if let d = try? JSONEncoder().encode(nuevo) { UserDefaults.standard.set(d, forKey: s.clave) }
    }
    func quitar(_ s: MiSitio) {
        sitios[s] = nil
        UserDefaults.standard.removeObject(forKey: s.clave)
    }
}

/// Los dos botones de Favoritas: con el sitio guardado, la mejor forma de ir ahora mismo; sin él, "Añadir"
struct MisSitiosFila: View {
    @ObservedObject private var sitios = MisSitios.shared
    @EnvironmentObject var ubi: Ubicacion
    @EnvironmentObject var nav: Navegacion
    @State private var eligiendo: MiSitio?
    @State private var mejor: [MiSitio: Opcion] = [:]
    @State private var sinBus: Set<MiSitio> = []
    @State private var ultimo: [MiSitio: (linea: String, hora: String, min: Int)] = [:]

    /// se recalcula al moverte unos 100 m o al cambiar los sitios
    var clave: String {
        let c = ubi.coord.map { "\(Int($0.latitude * 1000)),\(Int($0.longitude * 1000))" } ?? "-"
        return c + sitios.guardados.map { "\($0.0.rawValue)\($0.1.lat),\($0.1.lon)" }.joined()
    }

    var body: some View {
        HStack(spacing: 10) {
            ForEach(MiSitio.allCases) { s in boton(s) }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
        .sheet(item: $eligiendo) { s in
            ElegirLugar(titulo: s.titulo, conUbicacion: true) { l in sitios.guardar(l, en: s); eligiendo = nil }
        }
        .task(id: clave) {
            if ubi.coord == nil && !sitios.guardados.isEmpty { ubi.pedir() }
            while !Task.isCancelled {
                await calcular()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    func boton(_ s: MiSitio) -> some View {
        let l = sitios[s]
        return Button {
            if let l { nav.ir(.planificar(l)) } else { eligiendo = s }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: s.icono).foregroundStyle(l == nil ? Color.secondary : Color.stela)
                    Text(s.titulo).font(.headline).foregroundStyle(Color.primary)
                    Spacer(minLength: 0)
                }
                resumen(s, l).font(.subheadline).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if l != nil {
                Button { eligiendo = s } label: { Label("Cambiar \(s.titulo.lowercased())", systemImage: "pencil") }
                Button(role: .destructive) { sitios.quitar(s); mejor[s] = nil } label: { Label("Quitar", systemImage: "trash") }
            }
        }
        .accessibilityHint(l == nil ? "Guarda tu \(s.titulo.lowercased()) para ir con un toque" : "Abre cómo ir")
    }

    @ViewBuilder func resumen(_ s: MiSitio, _ l: Lugar?) -> some View {
        if l == nil {
            Label("Añadir", systemImage: "plus.circle.fill").foregroundStyle(Color.accentColor)
        } else if let l, let c = ubi.coord, Planificador.metros(c, l.coord) < 200 {
            Text("Ya estás aquí").foregroundStyle(Color.secondary)
        } else if ubi.coord == nil {
            Text(l?.detalle ?? "").foregroundStyle(Color.secondary)
        } else if let op = mejor[s] {
            VStack(alignment: .leading, spacing: 2) {
                if let b = op.buses.first {
                    HStack(spacing: 6) {
                        Chapa(texto: b.sinoptico, estilo: b.estilo)
                        Text(op.salirEn <= 0 ? "Sal ya" : "Sal en \(op.salirEn) min")
                            .foregroundStyle(op.salirEn <= 0 ? Color.orange : Color.primary).fontWeight(.semibold)
                    }
                } else {
                    Text("Mejor andando").fontWeight(.semibold)
                }
                Text("Llegas a las \(op.llegada.formatted(date: .omitted, time: .shortened))").foregroundStyle(Color.secondary).monospacedDigit()
                if let u = ultimo[s] {
                    Label("Último \(u.linea): \(u.hora)", systemImage: "moon.fill").font(.caption.weight(.semibold))
                        .foregroundStyle(.orange).labelStyle(.titleAndIcon)
                }
            }
        } else if sinBus.contains(s) {
            Text("Ahora no hay bus").foregroundStyle(Color.secondary)
        } else {
            ProgressView().controlSize(.small)
        }
    }

    func calcular() async {
        guard let c = ubi.coord else { return }
        let aqui = Lugar(nombre: "Mi ubicación", lat: c.latitude, lon: c.longitude, esUbicacion: true)
        for (s, l) in sitios.guardados where Planificador.metros(c, l.coord) >= 200 {
            guard let ops = try? await Planificador.planificar(desde: aqui, hasta: l) else { continue }
            if Task.isCancelled { return }
            if let op = ops.first { mejor[s] = op; sinBus.remove(s) } else { mejor[s] = nil; sinBus.insert(s) }
            await ultimoBus(s, ops.first)
        }
    }

    /// ¿Es de los últimos buses del día? Con el horario de STELA de la parada donde lo coges: si el último de hoy pasa en
    /// menos de hora y media, se enseña y se programa un aviso para salir a tiempo (aunque cierres la app)
    func ultimoBus(_ s: MiSitio, _ op: Opcion?) async {
        let id = "ultimo-\(s.rawValue)"
        guard let op, let primero = op.tramos.first(where: { t in if case .bus = t { return true }; return false }),
              case .bus(let tray, let sube, _, _, _, _, _) = primero,
              let h = try? await API.get("horarios/\(sube.id)", as: HorarioParada.self),
              let l = h.lineas.first(where: { $0.id == tray.linea }) else { ultimo[s] = nil; return }
        // pasos conocidos: el de tiempo real (si lo hay) y los del horario, en minutos desde ahora
        var pasos: [(min: Int, hhmm: String)] = []
        if case .bus(_, _, _, _, _, _, let p?) = primero {
            let f = DateFormatter(); f.dateFormat = "HH:mm"; f.timeZone = TimeZone(identifier: "Europe/Madrid")
            pasos.append((p, f.string(from: Date().addingTimeInterval(Double(p) * 60))))
        }
        for x in l.pasos where !pasos.contains(where: { abs($0.min - x.min) <= 3 }) { pasos.append((x.min, x.hhmm)) }
        pasos.sort { $0.min < $1.min }
        // es el último si tras él hay un hueco de 2 h o más (o no hay más y el horario no viene lleno)
        var u: (min: Int, hhmm: String)? = nil
        for (i, x) in pasos.enumerated() where x.min >= 0 && x.min <= 90 {
            if i + 1 < pasos.count ? pasos[i + 1].min - x.min >= 120 : l.pasos.count < 3 { u = x; break }
        }
        guard let u else {
            ultimo[s] = nil
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [id])
            return
        }
        ultimo[s] = (l.sinoptico, u.hhmm, u.min)
        // aviso: cuando toca salir andando hacia la parada, con 10 min de margen
        var andar = 0
        if case .pie(_, _, let m, _) = op.tramos.first { andar = m }
        let enMin = u.min - andar - 10
        guard enMin > 0, await Alertas.shared.permiso() else { return }
        let c = UNMutableNotificationContent()
        c.title = "Último \(l.sinoptico) a \(s.titulo.lowercased())"
        c.body = "Pasa por \(sube.nombre) a las \(u.hhmm). Sal en 10 min (\(andar) min andando hasta la parada)"
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        let centro = UNUserNotificationCenter.current()
        centro.removePendingNotificationRequests(withIdentifiers: [id])
        try? await centro.add(UNNotificationRequest(identifier: id, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: Double(enMin) * 60, repeats: false)))
    }
}

/// "Tus sitios" en Cómo ir y al elegir un sitio: Casa y Trabajo, si están guardados
struct FilasMisSitios: View {
    @ObservedObject private var sitios = MisSitios.shared
    let elegir: (Lugar) -> Void
    var body: some View {
        ForEach(MiSitio.allCases) { s in
            if let l = sitios[s] {
                Button { elegir(l) } label: {
                    Label { VStack(alignment: .leading) { Text(l.nombre).foregroundStyle(Color.primary); Text(l.detalle).font(.caption).foregroundStyle(Color.secondary) } }
                          icon: { Image(systemName: s.icono).foregroundStyle(Color.stela) }
                }
            }
        }
    }
}

// MARK: - Siri y Atajos: "Volver a casa" e "Ir al trabajo"

struct VolverACasaIntent: AppIntent {
    static let title: LocalizedStringResource = "Volver a casa"
    static let description = IntentDescription("Abre Bus Compostela con la mejor forma de ir a tu casa ahora mismo")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        Alertas.shared.nav?.abrir(url: URL(string: "buscompostela://casa")!)
        return .result()
    }
}

struct IrAlTrabajoIntent: AppIntent {
    static let title: LocalizedStringResource = "Ir al trabajo"
    static let description = IntentDescription("Abre Bus Compostela con la mejor forma de ir a tu trabajo ahora mismo")
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        Alertas.shared.nav?.abrir(url: URL(string: "buscompostela://trabajo")!)
        return .result()
    }
}
