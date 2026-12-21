import SwiftUI
import CoreLocation
import UserNotifications

// MARK: - ¿En qué bus vas? Si te mueves a la velocidad de un bus y uno de STELA va pegado a ti dos veces seguidas,
// vas montado en él. Entonces sabemos su recorrido y te podemos avisar antes de tu parada.
// Solo con la app abierta (o recién cerrada: el aviso queda programado por hora).

struct ViajeEnBus {
    let lineaId: Int
    let sinoptico: String
    let estilo: String?
    let trazado: Trazado
    var s: Double                        // por dónde vas en el recorrido (metros)
    var desde = Date()
    var destino: ParadaEnTrazado?        // dónde te quieres bajar
    var lejos = 0                        // comprobaciones seguidas lejos del recorrido

    var proximas: [ParadaEnTrazado] { (trazado.paradas ?? []).filter { $0.s > s + 20 } }
    /// minutos hasta una parada, con el horario de la línea desde donde vas
    func minutos(a p: ParadaEnTrazado) -> Int { max(0, Int((Double(p.minuto) - trazado.minuto(en: s)).rounded())) }
}

@MainActor final class EnBus: ObservableObject {
    static let shared = EnBus()
    @Published var viaje: ViajeEnBus?
    @Published var abierto = false
    private var historial: [(c: CLLocationCoordinate2D, t: Date)] = []
    private var candidato: (linea: Int, veces: Int, t: Date)?
    private var ignorar: (linea: Int, hasta: Date)?
    private static let idAviso = "en-bus-parada"

    /// cada 15 s mientras la app está abierta
    func vigilar(_ ubi: Ubicacion) async {
        while !Task.isCancelled {
            if let c = ubi.coord, !Demo.on { await comprobar(c) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    private func comprobar(_ c: CLLocationCoordinate2D) async {
        let ahora = Date()
        historial.append((c, ahora))
        historial = historial.filter { ahora.timeIntervalSince($0.t) < 120 }
        // un salto del GPS (más de 30 m/s ≈ 108 km/h entre dos lecturas) no es ir en bus: se empieza de cero desde aquí
        if historial.count >= 2 {
            let a = historial[historial.count - 2]
            let dt = max(1, ahora.timeIntervalSince(a.t))
            if Planificador.metros(a.c, c) / dt > 30 { historial = [(c, ahora)]; candidato = nil }
        }
        // velocidad media del último minuto y medio, y la de la última lectura (hay que ir moviéndose ahora, no antes)
        var vel = 0.0, velUltima = 0.0
        if let a = historial.first, ahora.timeIntervalSince(a.t) > 20 {
            vel = Planificador.metros(a.c, c) / ahora.timeIntervalSince(a.t)
        }
        if historial.count >= 2 {
            let a = historial[historial.count - 2]
            velUltima = Planificador.metros(a.c, c) / max(1, ahora.timeIntervalSince(a.t))
        }

        if var v = viaje {
            // ya vas en él: avanzar por su recorrido con tu propia posición
            if let pv = v.trazado.encajar(c, rumbo: 0, enMarcha: false, esperado: v.s), pv.d < 120 {
                if pv.s >= v.s - 30 { v.s = max(v.s, pv.s) }
                v.lejos = 0
            } else { v.lejos += 1 }
            // dos minutos sin moverte (menos de 40 m): ya no vas en el bus
            let quieto = historial.count >= 8 && historial.allSatisfy { Planificador.metros($0.c, c) < 40 }
            if v.lejos >= 3 || quieto || v.proximas.isEmpty || (v.destino != nil && v.s > v.destino!.s + 80) {
                terminar(); return
            }
            viaje = v
            await programarAviso()
            return
        }

        guard vel >= 3, velUltima >= 2 else { candidato = nil; return }          // andando o parado (≈ 11 km/h)
        guard let vs = try? await API.get("vehiculos", as: [Vehiculo].self) else { return }
        // el GPS del bus llega con retraso: cuanto más viejo, más margen
        let pegados = vs.filter { v in
            let edad = max(0, ahora.timeIntervalSince1970 - (v.t ?? ahora.timeIntervalSince1970 * 1000) / 1000)
            let margen = min(450, 60 + vel * edad)
            return Planificador.metros(c, .init(latitude: v.lat, longitude: v.lon)) < margen && v.lineaId != ignorar?.linea
        }
        if let i = ignorar, i.hasta < ahora { ignorar = nil }
        guard let mas = pegados.min(by: { Planificador.metros(c, .init(latitude: $0.lat, longitude: $0.lon)) < Planificador.metros(c, .init(latitude: $1.lat, longitude: $1.lon)) }) else {
            candidato = nil; return
        }
        if let k = candidato, k.linea == mas.lineaId, ahora.timeIntervalSince(k.t) >= 25 {
            candidato = (k.linea, k.veces + 1, ahora)
        } else if candidato?.linea != mas.lineaId {
            candidato = (mas.lineaId, 1, ahora)
        }
        guard let k = candidato, k.veces >= 2 else { return }
        // dos veces seguidas pegado al mismo bus y a su velocidad: vas en él. ¿Por qué recorrido? el que encaja con
        // tu posición y con hacia dónde te mueves
        let rumbo = historial.first.map { rumboEntre($0.c, c) } ?? 0
        var mejor: (t: Trazado, s: Double, d: Double)?
        for t in await Trazados.shared.de(mas.lineaId) {
            if let pv = t.encajar(c, rumbo: rumbo, enMarcha: true, esperado: nil), pv.d < 80, mejor == nil || pv.d < mejor!.d { mejor = (t, pv.s, pv.d) }
        }
        guard let m = mejor else { return }
        let l = Red.shared.linea(id: mas.lineaId)
        viaje = ViajeEnBus(lineaId: mas.lineaId, sinoptico: l?.sinoptico ?? mas.sinoptico, estilo: l?.estilo ?? mas.estilo, trazado: m.t, s: m.s)
        candidato = nil
    }

    private func rumboEntre(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let dx = (b.longitude - a.longitude) * M_LON, dy = (b.latitude - a.latitude) * M_LAT
        return (atan2(dx, dy) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// "No voy en este bus": se olvida y no vuelve a salir en 10 min
    func noVoy() {
        if let v = viaje { ignorar = (v.lineaId, Date().addingTimeInterval(600)) }
        terminar()
    }
    func terminar() {
        viaje = nil; abierto = false; candidato = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [Self.idAviso])
    }

    func bajarme(en p: ParadaEnTrazado?) async {
        viaje?.destino = p
        if p != nil { _ = await Alertas.shared.permiso() }
        await programarAviso()
    }

    /// aviso una parada antes de la tuya (o un minuto antes si es la siguiente); se recoloca en cada comprobación
    private func programarAviso() async {
        let centro = UNUserNotificationCenter.current()
        guard let v = viaje, let d = v.destino else { centro.removePendingNotificationRequests(withIdentifiers: [Self.idAviso]); return }
        let ps = v.proximas
        guard let i = ps.firstIndex(of: d) else { return }
        let anterior = i > 0 ? ps[i - 1] : nil
        let enMin = anterior.map { v.minutos(a: $0) } ?? max(0, v.minutos(a: d) - 1)
        let c = UNMutableNotificationContent()
        c.title = "Tu parada es la siguiente"
        c.body = "Bájate en \(d.nombre) · prepárate en el \(v.sinoptico)"
        c.sound = .default
        c.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(5, Double(enMin) * 60), repeats: false)
        centro.removePendingNotificationRequests(withIdentifiers: [Self.idAviso])
        try? await centro.add(UNNotificationRequest(identifier: Self.idAviso, content: c, trigger: trigger))
    }
}

/// La tarjeta flotante encima de las pestañas
struct TarjetaEnBus: View {
    @ObservedObject var en = EnBus.shared
    var body: some View {
        if let v = en.viaje {
            Button { en.abierto = true } label: {
                HStack(spacing: 10) {
                    Chapa(texto: v.sinoptico, estilo: v.estilo)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(v.destino.map { "Bájate en \($0.nombre)" } ?? "Vas en el \(v.sinoptico)").font(.subheadline.weight(.semibold)).lineLimit(1)
                        if let d = v.destino {
                            let n = v.proximas.firstIndex(of: d) ?? 0
                            Text(n == 0 ? "Es la siguiente · prepárate" : "Dentro de \(n + 1) paradas · unos \(v.minutos(a: d)) min").font(.caption).foregroundStyle(Color.secondary)
                        } else if let p = v.proximas.first {
                            Text("Próxima: \(p.nombre) · toca para avisarte en tu parada").font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: v.destino == nil ? "bell.badge" : "bell.fill").foregroundStyle(v.destino == nil ? Color.stela : Color.orange)
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .sheet(isPresented: $en.abierto) { EnBusView() }
        }
    }
}

/// Elegir dónde te bajas
struct EnBusView: View {
    @ObservedObject var en = EnBus.shared
    @Environment(\.dismiss) var cerrar
    var body: some View {
        NavigationStack {
            List {
                if let v = en.viaje {
                    Section {
                        ForEach(v.proximas.prefix(25), id: \.self) { p in
                            Button { Task { await en.bajarme(en: v.destino == p ? nil : p); cerrar() } } label: {
                                HStack {
                                    Image(systemName: v.destino == p ? "bell.fill" : "circle").foregroundStyle(v.destino == p ? Color.orange : Color.secondary)
                                    Text(p.nombre).foregroundStyle(Color.primary).lineLimit(1)
                                    Spacer()
                                    Text("\(v.minutos(a: p)) min").monospacedDigit().foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    } header: { Text("¿Dónde te bajas?") } footer: {
                        Text("Te avisamos una parada antes, aunque cierres la app. Los minutos son del horario de la línea desde donde vas")
                    }
                    Section {
                        Button(role: .destructive) { en.noVoy() } label: { Label("No voy en este bus", systemImage: "xmark.circle") }
                    }
                }
            }
            .navigationTitle(en.viaje.map { "Vas en el \($0.sinoptico)" } ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Listo") { cerrar() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
