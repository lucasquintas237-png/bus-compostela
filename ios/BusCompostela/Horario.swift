import SwiftUI

/// Horario programado de una parada (de /api/horarios/{id}): los 3 próximos pasos de cada línea, de hoy o de mañana
struct HorarioParada: Codable { let lineas: [HorLinea] }
struct HorLinea: Codable, Identifiable {
    let id: Int
    let sinoptico: String
    let estilo: String?
    let destino: String
    let pasos: [HorPaso]
}
struct HorPaso: Codable { let hora: String; let min: Int }

extension HorPaso {
    /// "07:04"
    var hhmm: String { String(hora.suffix(5)) }
}

/// Las líneas que ahora no tienen tiempo real, con sus próximas horas según el horario de STELA
struct HorarioSeccion: View {
    let lineas: [HorLinea]
    var body: some View {
        if !lineas.isEmpty {
            Section {
                ForEach(lineas) { l in FilaHorario(l: l) }
            } header: {
                Text("Según el horario")
            } footer: {
                Text("Horas programadas por STELA. Pueden variar con el tráfico")
            }
        }
    }
}

struct FilaHorario: View {
    let l: HorLinea
    var body: some View {
        let manana = l.pasos.first.map { Texto.esManana($0.min) } ?? false
        HStack(spacing: 12) {
            Chapa(texto: l.sinoptico, estilo: l.estilo)
            VStack(alignment: .leading, spacing: 2) {
                Text("Hacia " + Texto.destino(l.destino)).lineLimit(1)
                Text((manana ? "Mañana · " : "") + l.pasos.map(\.hhmm).joined(separator: " · "))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Color.secondary)
            }
            Spacer(minLength: 4)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(l.sinoptico) hacia \(Texto.destino(l.destino)), \(manana ? "mañana " : "")a las \(l.pasos.map(\.hhmm).joined(separator: ", "))")
    }
}
