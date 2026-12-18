import SwiftUI

// MARK: - El bus de STELA en 3D
// 72 fotos de una vuelta completa (Giro/giro_00…71.jpg, una cada 5°), sacadas del vídeo del bus girando.
// Foto 11: de lado, con las puertas, morro a la derecha (va hacia el este); 29: por detrás (norte); 47: el otro lado
// (oeste); 65: de frente (sur). Así, el rumbo del GPS dice qué foto toca: el bus mira hacia donde va de verdad.

struct BusGiro: View {
    /// rumbo en grados (0 norte, 90 este); nil y giraSolo = da vueltas despacio
    var rumbo: Double? = nil
    var giraSolo = false
    @State private var angulo: Double = 0          // rumbo que se enseña (sin dar la vuelta larga al pasar de 359 a 0)
    @State private var dedo: Double = 0            // grados que se ha girado con el dedo
    @State private var arrastrando = false
    @State private var origen = Date()             // para girar solo desde donde lo dejaste
    @State private var volver: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var rm

    static let proporcion: CGFloat = 840.0 / 270.0
    static func indice(_ rumbo: Double) -> Int { ((Int(((145 - rumbo) / 5).rounded()) % 72) + 72) % 72 }
    static func foto(_ i: Int) -> UIImage { UIImage(named: String(format: "giro_%02d.jpg", i)) ?? UIImage() }
    static func rumboCorto(_ desde: Double, _ hasta: Double) -> Double { desde + ((hasta - desde).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180 }

    var body: some View {
        Group {
            if giraSolo && !rm && !arrastrando {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                    Fotograma(angulo: angulo - ctx.date.timeIntervalSince(origen) * 22)
                }
            } else {
                Fotograma(angulo: angulo + dedo)
            }
        }
        .aspectRatio(Self.proporcion, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .onChanged { v in
                    if !arrastrando {
                        // empezar desde la foto que se ve ahora mismo
                        if giraSolo && !rm { angulo -= Date().timeIntervalSince(origen) * 22 }
                        volver?.cancel()
                        arrastrando = true
                    }
                    dedo = -v.translation.width * 0.6
                }
                .onEnded { v in
                    // un poco de inercia al soltar
                    let extra = -v.predictedEndTranslation.width * 0.6 - dedo
                    angulo += dedo; dedo = 0
                    withAnimation(.easeOut(duration: 0.8)) { angulo += max(-120, min(120, extra * 0.5)) }
                    origen = Date().addingTimeInterval(0.8)
                    arrastrando = false
                    // con rumbo de verdad, al rato vuelve a mirar hacia donde va el bus
                    if let r = rumbo {
                        volver = Task {
                            try? await Task.sleep(for: .seconds(2.5))
                            if Task.isCancelled { return }
                            withAnimation(.spring(duration: 1.4, bounce: 0.15)) { angulo = Self.rumboCorto(angulo, r) }
                        }
                    }
                }
        )
        .onAppear { angulo = rumbo ?? 120; origen = Date() }
        .onChange(of: rumbo) { _, r in
            guard let r, !arrastrando else { return }
            withAnimation(.easeInOut(duration: 1.2)) { angulo = Self.rumboCorto(angulo, r) }
        }
        .sensoryFeedback(.selection, trigger: arrastrando ? BusGiro.indice(angulo + dedo) / 6 : 0)
        .accessibilityElement()
        .accessibilityLabel("Bus de STELA")
        .accessibilityHint("Desliza para girarlo")
    }

    /// "hacia el norte", "hacia el sureste"…
    static func haciaDonde(_ r: Double) -> String {
        let n = ["el norte", "el noreste", "el este", "el sureste", "el sur", "el suroeste", "el oeste", "el noroeste"]
        return n[((Int((r / 45).rounded()) % 8) + 8) % 8]
    }
}

/// una foto del giro; animable, para que al cambiar de rumbo pase por las fotos de en medio
private struct Fotograma: View, Animatable {
    var angulo: Double
    var animatableData: Double { get { angulo } set { angulo = newValue } }
    var body: some View {
        Image(uiImage: BusGiro.foto(BusGiro.indice(angulo))).resizable().interpolation(.high).scaledToFill()
    }
}

/// pantalla vacía con el bus girando despacio (en vez del icono gris)
struct VacioBus: View {
    let titulo: String
    let texto: String
    var body: some View {
        VStack(spacing: 14) {
            BusGiro(giraSolo: true).frame(maxWidth: 340)
            Text(titulo).font(.title3.weight(.bold))
            Text(texto).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .listRowBackground(Color.clear)
    }
}
