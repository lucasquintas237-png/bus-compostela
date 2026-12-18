import SwiftUI

// MARK: - Piezas comunes de la interfaz

/// La chapa de color de cada línea, como las de transporte de Apple Maps
struct Chapa: View {
    let texto: String
    let estilo: String?
    var grande = false
    var body: some View {
        Text(texto)
            .font((grande ? Font.title3 : .subheadline).weight(.bold))
            .foregroundStyle(Color.sobre(estilo))
            .lineLimit(1).fixedSize()
            .frame(minWidth: grande ? 52 : 36, minHeight: grande ? 40 : 26)
            .padding(.horizontal, 6)
            .background(Color(hex: estilo ?? "#607d8b"), in: RoundedRectangle(cornerRadius: grande ? 10 : 6, style: .continuous))
            .accessibilityLabel("Línea \(texto)")
    }
}

struct Minutos: View {
    let m: Int
    var grande = false
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            if m >= 60 {
                // una hora o más: la hora a la que pasa ("07:32", con "mañana" si es otro día), no "1352 min"
                VStack(alignment: .trailing, spacing: 0) {
                    if Texto.esManana(m) { Text("mañana").font(grande ? .subheadline : .caption2).foregroundStyle(.secondary) }
                    Text(Date().addingTimeInterval(Double(m) * 60), format: .dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                        .font(grande ? .system(size: 44, weight: .semibold, design: .rounded) : .title3.weight(.semibold)).monospacedDigit()
                }
            } else {
                Text(m <= 0 ? "Ya" : "\(m)")
                    .font(grande ? .system(size: 56, weight: .semibold, design: .rounded) : .title2.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(m)))
                if m > 0 { Text("min").font(grande ? .title3 : .footnote).foregroundStyle(.secondary) }
            }
        }
        .foregroundStyle(m <= 2 ? Color.green : Color.primary)
        .accessibilityLabel(m <= 0 ? "Llegando" : m >= 60 ? "Pasa " + Texto.cuando(m) : "\(m) minutos")
    }
}

struct FilaLlegada: View {
    let l: Llegada
    var accionAviso: (() -> Void)?
    var conAviso = false
    var body: some View {
        HStack(spacing: 12) {
            Chapa(texto: l.sinoptico, estilo: l.estilo)
            VStack(alignment: .leading, spacing: 2) {
                // como Apple Maps: solo hacia dónde va, en una línea
                Text("→ " + Texto.destino(l.nombre)).font(.subheadline).lineLimit(1)
                Text(detalle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if conAviso { Image(systemName: "bell.fill").font(.caption).foregroundStyle(.orange).accessibilityLabel("Aviso activo") }
            if let a = accionAviso, l.min > 1, !conAviso {
                Button(action: a) { Image(systemName: "bell") }
                    .buttonStyle(.borderless).accessibilityLabel("Avisarme del \(l.sinoptico)")
            }
            Minutos(m: l.min)
        }
        .padding(.vertical, 2)
    }
    var detalle: String {
        var t = l.hora.isEmpty ? "" : "A las \(l.hora)"
        if let s = l.siguientes, !s.isEmpty { t += (t.isEmpty ? "" : " · ") + "después " + s.prefix(3).map { "\($0)" }.joined(separator: ", ") + " min" }
        return t
    }
}

struct FilaParada: View {
    let p: ParadaCorta
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "signpost.right.fill").font(.subheadline).foregroundStyle(.secondary)
                .frame(width: 32, height: 32).background(Color(.tertiarySystemFill), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(p.nombre).lineLimit(2)
                Text("Parada \(p.id)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                // las líneas en su propia fila; las que no caben se resumen en "+N"
                ViewThatFits(in: .horizontal) {
                    ForEach([8, 6, 4, 3], id: \.self) { n in chapitas(p.lineas ?? [], n) }
                }
            }
            Spacer()
            if let d = p.distancia { Text(Texto.distancia(d)).font(.subheadline).monospacedDigit().foregroundStyle(.secondary) }
        }
    }
}

func chapitas(_ ls: [LineaCorta], _ n: Int) -> some View {
    HStack(spacing: 4) {
        ForEach(ls.prefix(n), id: \.sinoptico) { l in
            Text(l.sinoptico).font(.caption2.weight(.bold)).foregroundStyle(Color.sobre(l.estilo))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Color(hex: l.estilo ?? "#607d8b"), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        if ls.count > n { Text("+\(ls.count - n)").font(.caption2).foregroundStyle(.secondary).fixedSize() }
    }
}

struct Vacio: View {
    let titulo: String, icono: String, texto: String
    var body: some View { ContentUnavailableView(titulo, systemImage: icono, description: Text(texto)) }
}

struct Cargando: View {
    var body: some View { HStack { Spacer(); ProgressView(); Spacer() }.padding(.vertical, 24).listRowBackground(Color.clear) }
}

/// "Actualizado 16:05 · Tiempo real" con el punto en directo
struct EnDirecto: View {
    let hora: String?
    @Environment(\.accessibilityReduceMotion) var rm
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(.green)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !rm)
            Text(hora.map { "Tiempo real · \($0.suffix(5))" } ?? "Tiempo real")
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}

/// Liquid Glass de iOS 26 donde se pueda; en versiones anteriores, el material translúcido de siempre
extension View {
    @ViewBuilder func vidrio<S: Shape>(_ forma: S) -> some View {
        if #available(iOS 26, *) { self.glassEffect(.regular.interactive(), in: forma) }
        else { self.background(.regularMaterial, in: forma) }
    }
    /// mapa de una pantalla con título (Ver dónde va, Cómo llegar): tarjeta redondeada debajo de la barra,
    /// en vez de pegado a las esquinas de la pantalla y metido bajo la hora
    func tarjetaMapa() -> some View {
        // primero el tamaño final y luego el redondeo: si se redondea antes, el mapa crece por debajo
        // y las esquinas de abajo quedan escondidas bajo la lista
        self.frame(maxWidth: .infinity, maxHeight: .infinity)
            .compositingGroup()
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 8)
    }
}