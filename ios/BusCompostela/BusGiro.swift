import SwiftUI
import AVFoundation

// MARK: - El bus de STELA en 3D, con el vídeo de una vuelta completa (Giro/giro.mp4, 20 s a 60 fps)
// Gira solo reproduciendo el vídeo; con el dedo o con el rumbo del GPS se va al fotograma de ese ángulo
// (1200 fotogramas: 0,3° cada uno). El vídeo lleva un fotograma clave cada 6 para que saltar sea instantáneo.
// En el segundo 0,6 se ve de lado con las puertas y el morro a la derecha (va hacia el este); en el 8, por detrás
// (norte); en el 13, el otro lado (oeste); en el 18, de frente (sur). 18° por segundo.

@MainActor final class GiroVideo: ObservableObject {
    let player: AVPlayer
    private var buscando = false
    private var pendiente: CMTime?
    private var fin: NSObjectProtocol?
    static let duracion = 20.0

    init() {
        let url = Bundle.main.url(forResource: "giro", withExtension: "mp4")
        player = AVPlayer(playerItem: url.map { AVPlayerItem(url: $0) })
        player.isMuted = true
        player.preventsDisplaySleepDuringVideoPlayback = false
        player.actionAtItemEnd = .none
        // vuelta infinita
        fin = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.player.seek(to: .zero); if (self?.player.rate ?? 0) == 0 { self?.player.play() } }
        }
    }
    deinit { if let fin { NotificationCenter.default.removeObserver(fin) } }

    /// segundo del vídeo en el que el bus mira hacia ese rumbo
    static func segundo(_ rumbo: Double) -> Double {
        let t = ((145 - rumbo) / 18).truncatingRemainder(dividingBy: duracion)
        return min(duracion - 0.02, t < 0 ? t + duracion : t)
    }
    var rumboActual: Double { 145 - player.currentTime().seconds * 18 }

    func girar(velocidad: Float = 0.8) { player.rate = velocidad }
    func parar() { player.pause() }

    /// salta al fotograma exacto; si ya hay un salto en marcha, se queda solo con el último (así no se atasca)
    func ir(_ rumbo: Double) {
        if player.rate != 0 { player.pause() }
        let t = CMTime(seconds: Self.segundo(rumbo), preferredTimescale: 600)
        if buscando { pendiente = t; return }
        buscando = true
        player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.buscando = false
                if let p = self.pendiente { self.pendiente = nil; self.player.seek(to: p, toleranceBefore: .zero, toleranceAfter: .zero) }
            }
        }
    }
}

struct BusGiro: View {
    /// rumbo en grados (0 norte, 90 este); nil y giraSolo = da vueltas despacio
    var rumbo: Double? = nil
    var giraSolo = false
    @StateObject private var v = GiroVideo()
    @State private var angulo: Double = 0
    @State private var inicio: Double?          // ángulo al empezar a arrastrar
    @State private var mover: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var rm

    static let proporcion: CGFloat = 1800.0 / 580.0
    static func rumboCorto(_ desde: Double, _ hasta: Double) -> Double { desde + ((hasta - desde).truncatingRemainder(dividingBy: 360) + 540).truncatingRemainder(dividingBy: 360) - 180 }

    var body: some View {
        CapaVideo(player: v.player)
            .aspectRatio(Self.proporcion, contentMode: .fit)
            .background(Color(white: 0.925))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { g in
                        if inicio == nil { mover?.cancel(); inicio = v.player.rate != 0 ? v.rumboActual : angulo }
                        angulo = (inicio ?? 0) - g.translation.width * 0.6
                        v.ir(angulo)
                    }
                    .onEnded { g in
                        inicio = nil
                        // inercia al soltar y, con rumbo de verdad, al rato vuelve a mirar hacia donde va el bus
                        let extra = max(-120, min(120, -(g.predictedEndTranslation.width - g.translation.width) * 0.3))
                        animar(a: angulo + extra, en: 0.7) {
                            if let r = rumbo {
                                try? await Task.sleep(for: .seconds(2.5))
                                await girarHasta(Self.rumboCorto(angulo, r), en: 1.2)
                            } else if giraSolo && !rm {
                                try? await Task.sleep(for: .seconds(1.5))
                                v.girar()
                            }
                        }
                    }
            )
            .onAppear {
                if let r = rumbo { angulo = r; v.ir(r) }
                else if giraSolo && !rm { angulo = 120; v.ir(120); v.girar() }
                else { angulo = 120; v.ir(120) }
            }
            .onDisappear { mover?.cancel(); v.parar() }
            .onChange(of: rumbo) { _, r in
                guard let r, inicio == nil else { return }
                animar(a: Self.rumboCorto(angulo, r), en: 1.2)
            }
            .accessibilityElement()
            .accessibilityLabel("Bus de STELA")
            .accessibilityHint("Desliza para girarlo")
    }

    /// gira hasta un ángulo pasando por todos los fotogramas, suave al final
    func animar(a destino: Double, en s: Double, despues: (@MainActor () async -> Void)? = nil) {
        mover?.cancel()
        mover = Task { @MainActor in
            await girarHasta(destino, en: s)
            if Task.isCancelled { return }
            await despues?()
        }
    }
    @MainActor func girarHasta(_ destino: Double, en s: Double) async {
        let desde = angulo, pasos = max(1, Int(s * 60))
        for k in 1...pasos {
            if Task.isCancelled { return }
            let x = Double(k) / Double(pasos), e = 1 - pow(1 - x, 3)     // ease-out
            angulo = desde + (destino - desde) * e
            v.ir(angulo)
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// "hacia el norte", "hacia el sureste"…
    static func haciaDonde(_ r: Double) -> String {
        let n = ["el norte", "el noreste", "el este", "el sureste", "el sur", "el suroeste", "el oeste", "el noroeste"]
        return n[((Int((r / 45).rounded()) % 8) + 8) % 8]
    }
}

/// el vídeo en una capa de AVPlayer, sin controles
private struct CapaVideo: UIViewRepresentable {
    let player: AVPlayer
    final class Vista: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var capa: AVPlayerLayer { layer as! AVPlayerLayer }
    }
    func makeUIView(context: Context) -> Vista {
        let v = Vista()
        v.capa.player = player
        v.capa.videoGravity = .resizeAspectFill
        v.backgroundColor = UIColor(white: 0.925, alpha: 1)
        return v
    }
    func updateUIView(_ v: Vista, context: Context) { v.capa.player = player }
}

/// pantalla vacía con el bus girando despacio (en vez del icono gris)
struct VacioBus: View {
    let titulo: String
    let texto: String
    var body: some View {
        VStack(spacing: 14) {
            BusGiro(giraSolo: true).frame(maxWidth: 340)
            Text(titulo).font(.title3.weight(.bold))
            Text(texto).font(.subheadline).foregroundStyle(Color.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .listRowBackground(Color.clear)
    }
}
