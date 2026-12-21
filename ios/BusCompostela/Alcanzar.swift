import SwiftUI
import CoreLocation

// MARK: - Alcanzar el bus: si no llegas a tu parada (o se te acaba de escapar), en qué parada de más adelante
// llegas andando antes que él. El bus, con su GPS y el horario de STELA; tú, andando a unos 4,5 km/h.

struct Alcance: Identifiable {
    let p: ParadaEnTrazado
    let bus: Int        // minutos hasta que el bus pasa por esa parada
    let andar: Int      // minutos andando desde donde estás
    var id: Int { p.i }
    var sobra: Int { bus - andar }
}

enum Alcanzar {
    /// Paradas por delante del bus (y después de `desde`) en las que llegas antes que él, las de menos andar primero
    static func paradas(t: Trazado, busS: Double, fixT: Date, retraso: Double, desde s0: Double, tu c: CLLocationCoordinate2D) -> [Alcance] {
        let pasado = Date().timeIntervalSince(fixT) / 60
        let ahora = t.minuto(en: busS) + pasado
        return (t.paradas ?? [])
            .filter { $0.s > max(busS, s0) + 15 }
            .compactMap { p -> Alcance? in
                let bus = Int((Double(p.minuto) - ahora + retraso).rounded())
                let andar = Planificador.andar(Planificador.metros(c, p.coord))
                guard bus >= 1, bus <= 40, andar <= 25, bus - andar >= 1 else { return nil }
                return Alcance(p: p, bus: bus, andar: andar)
            }
            .sorted { $0.andar != $1.andar ? $0.andar < $1.andar : $0.bus < $1.bus }
    }

    /// El bus de la línea que acaba de pasar por tu parada (va por delante de ella, a menos de 1,5 km)
    static func escapado(parada: Int, linea: Int, vehiculos: [Vehiculo]) async -> (t: Trazado, s: Double, fixT: Date)? {
        var best: (t: Trazado, s: Double, fixT: Date, d: Double)?
        for t in await Trazados.shared.de(linea) {
            guard let me = t.paradas?.first(where: { $0.id == parada }) else { continue }
            for v in vehiculos where v.lineaId == linea {
                guard let pv = t.encajar(.init(latitude: v.lat, longitude: v.lon), rumbo: v.rumbo ?? 0, enMarcha: (v.velocidad ?? 0) >= 5, esperado: nil),
                      pv.d < 60, pv.s > me.s - 20, pv.s - me.s < 1500 else { continue }
                let d = pv.s - me.s
                if best == nil || d < best!.d {
                    best = (t, pv.s, min(Date(), Date(timeIntervalSince1970: (v.t ?? Date().timeIntervalSince1970 * 1000) / 1000)), d)
                }
            }
        }
        return best.map { ($0.t, $0.s, $0.fixT) }
    }
}

/// La sección de "Ver dónde va": solo sale si no llegas a tu parada o si el bus acaba de pasar
struct SeccionAlcanzar: View {
    let loc: Localizado
    @EnvironmentObject var ubi: Ubicacion
    @EnvironmentObject var nav: Navegacion

    /// (trazado, posición del bus, hora del GPS, retraso sobre el horario, a partir de dónde buscar)
    var bus: (t: Trazado, s: Double, fixT: Date, retraso: Double, s0: Double)? {
        if let e = loc.escapado { return (e.t, e.s, e.fixT, 0, e.s) }
        guard let t = loc.trazado, !loc.otraVuelta, !loc.enCabecera, let eta = loc.eta,
              let me = t.paradas?.first(where: { abs($0.s - loc.paradaS) < 1 }) else { return nil }
        // lo que STELA dice que tarda hasta tu parada frente a lo que marca el horario desde donde está
        let retraso = Double(eta) - (Double(me.minuto) - t.minuto(en: loc.busS))
        return (t, loc.busS, loc.fixT, retraso, loc.busS)
    }

    /// ¿llegas andando a tu parada antes que el bus?
    var noLlegas: Bool {
        if loc.escapado != nil { return true }
        guard let c = ubi.coord, let eta = loc.eta else { return false }
        return Planificador.andar(Planificador.metros(c, loc.parada.coordenadas.cl)) > eta
    }

    var body: some View {
        if let b = bus, noLlegas {
            Section {
                if let c = ubi.coord {
                    let ops = Alcanzar.paradas(t: b.t, busS: b.s, fixT: b.fixT, retraso: b.retraso, desde: b.s0, tu: c)
                    if ops.isEmpty {
                        Label("Ya no llegas andando a ninguna de sus paradas", systemImage: "figure.walk.motion.trianglebadge.exclamationmark").foregroundStyle(Color.secondary)
                    }
                    ForEach(Array(ops.prefix(3).enumerated()), id: \.element.id) { n, a in
                        Button { nav.ir(.comoLlegar(a.p.id)) } label: { fila(a, mejor: n == 0) }
                    }
                } else {
                    Button { ubi.pedir() } label: { Label("Usar mi ubicación para alcanzarlo", systemImage: "location") }
                }
            } header: {
                Text(loc.escapado != nil ? "Se te escapó: alcánzalo más adelante" : "No llegas a tu parada: alcánzalo en otra")
            } footer: {
                Text("Con el GPS del bus y su horario. Toca una parada para ver el camino andando")
            }
        }
    }

    func fila(_ a: Alcance, mejor: Bool) -> some View {
        let justo = a.sobra <= 2
        return HStack(spacing: 12) {
            Image(systemName: justo ? "figure.run" : "figure.walk")
                .font(.title3).foregroundStyle(justo ? Color.orange : Color.green).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(a.p.nombre).foregroundStyle(Color.primary).fontWeight(mejor ? .semibold : .regular).lineLimit(2)
                Text("\(a.andar) min andando · el bus pasa en \(a.bus) min").font(.caption).foregroundStyle(Color.secondary).monospacedDigit()
            }
            Spacer(minLength: 4)
            Text(justo ? "Corre" : "Sobran \(a.sobra - 1) min").font(.caption.weight(.semibold)).fixedSize()
                .foregroundStyle(justo ? Color.orange : Color.green).multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
