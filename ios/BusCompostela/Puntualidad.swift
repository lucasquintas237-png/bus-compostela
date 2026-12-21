import SwiftUI

// MARK: - Puntualidad real
// La mide el Worker cada 2 min: lo que STELA promete unos 10 min antes frente a cuándo llega el bus de verdad.

struct PuntBase: Codable, Hashable {
    let lineaId: Int
    let sinoptico: String
    let estilo: String?
    let n: Int
    let retraso: Double      // minutos (+ = llega más tarde de lo prometido)
    let puntual: Int         // % a ±1,5 min
    let tarde: Int
    let pronto: Int
    var color: Color { Color(hex: estilo ?? "#607d8b") }
}

struct PuntParada: Codable, Hashable, Identifiable {
    let lineaId: Int
    let sinoptico: String
    let estilo: String?
    let n: Int
    let retraso: Double
    let puntual: Int
    let tarde: Int
    let pronto: Int
    let ahora: PuntBase?     // a esta hora del día (±1 h), si hay bastantes datos
    var id: Int { lineaId }
}

struct PuntRed: Codable, Hashable {
    let muestras: Int
    let puntual: Int?
    let lineas: [PuntBase]
}

enum Puntualidad {
    static func minutos(_ r: Double) -> String {
        let v = abs(r)
        if v >= 10 { return "\(Int(v.rounded()))" }
        let s = String(format: "%.1f", v).replacingOccurrences(of: ".", with: ",")
        return s.hasSuffix(",0") ? String(s.dropLast(2)) : s
    }
    static func frase(_ r: Double) -> String {
        if abs(r) < 1 { return "Llega cuando dice STELA" }
        return r > 0 ? "Suele llegar \(minutos(r)) min más tarde de lo que dice STELA"
                     : "Suele llegar \(minutos(r)) min antes de lo que dice STELA"
    }
    /// nota corta para el próximo bus, solo si se suele desviar 1 min o más
    static func nota(_ p: PuntParada?) -> String? {
        guard let p else { return nil }
        let r = p.ahora?.retraso ?? p.retraso
        guard abs(r) >= 1 else { return nil }
        return r > 0 ? "A esta hora suele llegar \(minutos(r)) min más tarde" : "A esta hora suele adelantarse \(minutos(r)) min"
    }
}

/// barra de tres colores: antes (azul), a su hora (verde) y más tarde (naranja)
struct BarraPuntualidad: View {
    let pronto: Int
    let puntual: Int
    let tarde: Int
    var alto: CGFloat = 6
    var body: some View {
        GeometryReader { g in
            let t = CGFloat(max(1, pronto + puntual + tarde))
            HStack(spacing: 0) {
                Rectangle().fill(Color.blue).frame(width: g.size.width * CGFloat(pronto) / t)
                Rectangle().fill(Color.green).frame(width: g.size.width * CGFloat(puntual) / t)
                Rectangle().fill(Color.orange).frame(width: g.size.width * CGFloat(tarde) / t)
            }
            .clipShape(Capsule())
        }
        .frame(height: alto)
        .accessibilityHidden(true)
    }
}

/// sección "Puntualidad aquí" de la ficha de una parada (no sale hasta que hay al menos 5 buses medidos)
struct PuntualidadSeccion: View {
    let lista: [PuntParada]
    var body: some View {
        if !lista.isEmpty {
            Section {
                ForEach(lista.sorted { $0.puntual > $1.puntual }) { x in
                    HStack(alignment: .center, spacing: 12) {
                        Chapa(texto: x.sinoptico, estilo: x.estilo)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline) {
                                Text("A su hora el \(x.puntual) %").font(.subheadline.weight(.semibold))
                                Spacer(minLength: 4)
                                Text("\(x.n) buses").font(.caption).monospacedDigit().foregroundStyle(Color(.tertiaryLabel))
                            }
                            BarraPuntualidad(pronto: x.pronto, puntual: x.puntual, tarde: x.tarde)
                            Text(Puntualidad.frase(x.ahora?.retraso ?? x.retraso)).font(.caption).foregroundStyle(Color.secondary)
                        }
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text("Puntualidad aquí")
            } footer: {
                Text("Medida por Bus Compostela: lo que promete STELA unos 10 min antes frente a cuándo llega el bus. A su hora es ±1,5 min; en azul, antes, y en naranja, más tarde")
            }
        }
    }
}
