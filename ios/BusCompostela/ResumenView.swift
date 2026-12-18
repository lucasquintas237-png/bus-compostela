import SwiftUI

// MARK: - "Tu año en bus": historias a pantalla completa, con fondos vivos del color de tus líneas

enum Diapo: Int, CaseIterable { case portada, dias, parada, linea, horas, puntual, red, extras, final }

struct ResumenView: View {
    let r: Resumen
    var demo: Int? = nil                       // capturas: se queda en esa diapositiva, sin avanzar
    @Environment(\.dismiss) private var dismiss
    @State private var i = 0
    @State private var progreso: Double = 0
    @State private var redReal: PuntRed?
    private let duracion = 7.0

    var red: PuntRed? { r.ejemplo ? PuntRed.ejemplo : redReal }
    var miPunt: PuntBase? { red?.lineas.first { $0.sinoptico == r.topLinea?.sinoptico } }
    var diapos: [Diapo] {
        Diapo.allCases.filter {
            switch $0 {
            case .parada: return !r.topParadas.isEmpty
            case .linea: return r.topLinea != nil
            case .puntual: return miPunt != nil
            case .red: return (red?.lineas.count ?? 0) >= 3
            default: return true
            }
        }
    }
    var actual: Diapo { diapos[min(i, diapos.count - 1)] }

    var body: some View {
        ZStack {
            FondoVivo(colores: Paleta.de(actual, r)).animation(.easeInOut(duration: 0.8), value: actual)
            Group {
                switch actual {
                case .portada: DiapoPortada(r: r)
                case .dias: DiapoDias(r: r)
                case .parada: DiapoParada(r: r)
                case .linea: DiapoLinea(r: r)
                case .horas: DiapoHoras(r: r)
                case .puntual: DiapoPuntual(r: r, p: miPunt!)
                case .red: DiapoRed(red: red!)
                case .extras: DiapoExtras(r: r)
                case .final: DiapoFinal(r: r, punt: miPunt, cerrar: { dismiss() })
                }
            }
            .id(actual)
            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.04)), removal: .opacity))
            .padding(.horizontal, 28)
            .padding(.top, 70).padding(.bottom, 40)
            VStack(spacing: 10) {
                barras
                HStack {
                    if r.ejemplo {
                        Text("Ejemplo").font(.caption.weight(.bold)).padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.white.opacity(0.22), in: Capsule())
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.body.weight(.bold)).frame(width: 36, height: 36).background(.white.opacity(0.18), in: Circle())
                    }
                    .accessibilityLabel("Cerrar")
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.top, 8)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .global) { p in
            if actual == .final { return }
            if p.x < 110 { atras() } else { adelante() }
        }
        .gesture(DragGesture(minimumDistance: 40).onEnded { if $0.translation.height > 120 { dismiss() } })
        .statusBarHidden()
        .task {
            if let d = demo { i = min(d, diapos.count - 1); progreso = 0.5 }
            if !r.ejemplo { redReal = try? await API.get("puntualidad", as: PuntRed.self) }
        }
        .task(id: i) {
            guard demo == nil else { return }
            progreso = 0
            if actual == .final { progreso = 1; return }
            while progreso < 1 {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled { return }
                progreso += 0.05 / duracion
            }
            adelante()
        }
        .sensoryFeedback(.selection, trigger: i)
    }

    var barras: some View {
        HStack(spacing: 4) {
            ForEach(diapos.indices, id: \.self) { k in
                GeometryReader { g in
                    Capsule().fill(.white.opacity(0.25))
                        .overlay(alignment: .leading) {
                            Capsule().fill(.white).frame(width: g.size.width * (k < i ? 1 : k == i ? progreso : 0))
                        }
                }
                .frame(height: 3)
            }
        }
    }

    func adelante() { if i < diapos.count - 1 { withAnimation(.smooth(duration: 0.45)) { i += 1 } } }
    func atras() { if i > 0 { withAnimation(.smooth(duration: 0.45)) { i -= 1 } } }
}

// MARK: - Fondos

enum Paleta {
    static func color(_ hex: String?) -> Color { Color(hex: hex ?? "#c8102e") }
    /// nueve colores para la malla: oscuros en las esquinas (para que el texto blanco se lea) y el color vivo en el centro
    static func malla(_ a: Color, _ b: Color) -> [Color] {
        let os = Color(red: 0.05, green: 0.05, blue: 0.09)
        return [a.mix(with: os, by: 0.72), a.mix(with: os, by: 0.45), b.mix(with: os, by: 0.7),
                b.mix(with: os, by: 0.35), a.mix(with: os, by: 0.1), a.mix(with: os, by: 0.4),
                a.mix(with: os, by: 0.65), b.mix(with: os, by: 0.3), a.mix(with: os, by: 0.78)]
    }
    static func de(_ d: Diapo, _ r: Resumen) -> [Color] {
        let lin = color(r.topLinea?.estilo)
        switch d {
        case .portada: return malla(Color(hex: "#c8102e"), Color(hex: "#ff7a00"))
        case .dias: return malla(Color(hex: "#2f5bff"), Color(hex: "#00b3a4"))
        case .parada: return malla(Color(hex: "#c8102e"), Color(hex: "#7a1fa2"))
        case .linea: return malla(lin, lin.mix(with: .white, by: 0.25))
        case .horas: return malla(Color(hex: "#ff9500"), Color(hex: "#ff2d55"))
        case .puntual: return malla(Color(hex: "#1f9d55"), lin)
        case .red: return malla(Color(hex: "#0a84ff"), Color(hex: "#5e5ce6"))
        case .extras: return malla(Color(hex: "#bf5af2"), Color(hex: "#ff375f"))
        case .final: return malla(lin, Color(hex: "#c8102e"))
        }
    }
}

/// malla de colores que se mueve despacio (MeshGradient de iOS 18); quieta con "Reducir movimiento"
struct FondoVivo: View {
    let colores: [Color]
    @Environment(\.accessibilityReduceMotion) private var rm
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: rm)) { ctx in
            let t = Float(ctx.date.timeIntervalSinceReferenceDate)
            MeshGradient(width: 3, height: 3, points: FondoVivo.puntos(rm ? 0 : t), colors: colores)
        }
        .ignoresSafeArea()
    }
    static func puntos(_ t: Float) -> [SIMD2<Float>] {
        let cx: Float = 0.5 + 0.2 * sin(t * 0.55)
        let cy: Float = 0.5 + 0.16 * cos(t * 0.7)
        let ry: Float = 0.5 + 0.12 * sin(t * 0.9)
        let ly: Float = 0.5 + 0.1 * cos(t * 0.8)
        let bx: Float = 0.5 + 0.14 * cos(t * 0.45)
        let tx: Float = 0.5 + 0.12 * sin(t * 0.6)
        return [SIMD2(0, 0), SIMD2(tx, 0), SIMD2(1, 0),
                SIMD2(0, ly), SIMD2(cx, cy), SIMD2(1, ry),
                SIMD2(0, 1), SIMD2(bx, 1), SIMD2(1, 1)]
    }
}

// MARK: - Piezas

/// número que cuenta hacia arriba al aparecer
struct Contador: View, Animatable {
    var valor: Double
    var animatableData: Double { get { valor } set { valor = newValue } }
    var body: some View { Text(Int(valor.rounded()), format: .number).monospacedDigit() }
}

struct Grande: ViewModifier {
    var tam: CGFloat = 96
    func body(content: Content) -> some View {
        content.font(.system(size: tam, weight: .black, design: .rounded)).minimumScaleFactor(0.4).lineLimit(1)
    }
}
extension View { func grande(_ t: CGFloat = 96) -> some View { modifier(Grande(tam: t)) } }

struct ChapaGrande: View {
    let texto: String
    let estilo: String?
    var tam: CGFloat = 22
    var body: some View {
        Text(texto).font(.system(size: tam, weight: .heavy, design: .rounded))
            .padding(.horizontal, tam * 0.6).padding(.vertical, tam * 0.3)
            .background(Color(hex: estilo ?? "#607d8b"), in: RoundedRectangle(cornerRadius: tam * 0.45, style: .continuous))
            .foregroundStyle(Color.sobre(estilo))
    }
}

/// aparece con muelle, con un retraso para ir de arriba abajo
struct Entrada: ViewModifier {
    let ver: Bool
    var d: Double = 0
    func body(content: Content) -> some View {
        content.opacity(ver ? 1 : 0).offset(y: ver ? 0 : 24).blur(radius: ver ? 0 : 6)
            .animation(.spring(duration: 0.7, bounce: 0.25).delay(d), value: ver)
    }
}
extension View { func entrada(_ v: Bool, _ d: Double = 0) -> some View { modifier(Entrada(ver: v, d: d)) } }

// MARK: - Diapositivas

struct DiapoPortada: View {
    let r: Resumen
    @State private var ver = false
    @EnvironmentObject var redLineas: Red
    var chapas: [(String, String?)] {
        let l = redLineas.lineas.prefix(14).map { ($0.sinoptico, $0.estilo) }
        return l.isEmpty ? [("L1", "#e30613"), ("L5", "#f39200"), ("L6", "#6d1b63"), ("C1", "#d9d9d9"), ("L2", "#003b6f"), ("C4", "#f2d27a")] : Array(l)
    }
    var body: some View {
        ZStack {
            // chapas de líneas flotando
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                GeometryReader { g in
                    ForEach(chapas.indices, id: \.self) { k in
                        let fx = 0.08 + 0.84 * Double((k * 37) % 100) / 100
                        let fy = 0.05 + 0.5 * Double((k * 53) % 100) / 100
                        ChapaGrande(texto: chapas[k].0, estilo: chapas[k].1, tam: 16 + CGFloat(k % 3) * 5)
                            .rotationEffect(.degrees(Double((k * 23) % 40) - 20 + 6 * sin(t * 0.8 + Double(k))))
                            .position(x: g.size.width * fx, y: g.size.height * fy + 10 * sin(t * 0.9 + Double(k) * 1.7))
                            .opacity(ver ? 0.95 : 0).scaleEffect(ver ? 1 : 0.3)
                            .animation(.spring(duration: 0.8, bounce: 0.45).delay(0.05 * Double(k)), value: ver)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                Spacer()
                Text("Bus Compostela").font(.headline).opacity(0.8).entrada(ver, 0.3)
                Text("Tu \(String(r.anio))\nen bus").font(.system(size: 76, weight: .black, design: .rounded)).lineSpacing(-8)
                    .minimumScaleFactor(0.5).entrada(ver, 0.45)
                Text("Toca para empezar").font(.callout.weight(.medium)).opacity(0.7).entrada(ver, 0.8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { ver = true }
    }
}

struct DiapoDias: View {
    let r: Resumen
    @State private var ver = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Spacer()
            Text("Abriste la app").font(.title2.weight(.semibold)).entrada(ver)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Contador(valor: ver ? Double(r.dias) : 0).grande(120)
                Text("días").font(.system(size: 34, weight: .bold, design: .rounded))
            }
            .entrada(ver, 0.15)
            .animation(.easeOut(duration: 1.4).delay(0.2), value: ver)
            Spacer().frame(height: 26)
            Text("y miraste cuándo pasaba tu bus").font(.title2.weight(.semibold)).entrada(ver, 0.9)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Contador(valor: ver ? Double(r.consultas) : 0).grande(84)
                Text("veces").font(.system(size: 30, weight: .bold, design: .rounded))
            }
            .entrada(ver, 1.0)
            .animation(.easeOut(duration: 1.4).delay(1.1), value: ver)
            Spacer()
            Text("Unas \(String(format: "%.1f", Double(r.consultas) / Double(max(1, r.dias))).replacingOccurrences(of: ".", with: ",")) al día que usaste la app")
                .font(.callout).opacity(0.75).entrada(ver, 1.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { ver = true }
    }
}

struct DiapoParada: View {
    let r: Resumen
    @State private var ver = false
    var body: some View {
        let max1 = Double(r.topParadas.first?.veces ?? 1)
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            Image(systemName: "signpost.right.fill").font(.system(size: 44)).padding(18).background(.white.opacity(0.15), in: Circle())
                .scaleEffect(ver ? 1 : 0.2).rotationEffect(.degrees(ver ? 0 : -90))
                .animation(.spring(duration: 0.8, bounce: 0.5), value: ver)
            Text("Tu parada del año").font(.title3.weight(.semibold)).opacity(0.85).entrada(ver, 0.2)
            Text(r.topParadas.first?.titulo ?? "").font(.system(size: 42, weight: .heavy, design: .rounded)).lineLimit(3).minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true).entrada(ver, 0.35)
            Text("La miraste \(r.topParadas.first?.veces ?? 0) veces").font(.title3).opacity(0.85).entrada(ver, 0.55)
            Spacer().frame(height: 22)
            ForEach(Array(r.topParadas.enumerated()), id: \.offset) { k, p in
                HStack(spacing: 12) {
                    Text("\(k + 1)").font(.system(size: 22, weight: .black, design: .rounded)).frame(width: 26)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(p.titulo).font(.subheadline.weight(.semibold)).lineLimit(1)
                        GeometryReader { g in
                            Capsule().fill(.white.opacity(k == 0 ? 0.95 : 0.55))
                                .frame(width: ver ? g.size.width * Double(p.veces) / max1 : 0)
                                .animation(.spring(duration: 1.0, bounce: 0.2).delay(0.9 + 0.15 * Double(k)), value: ver)
                        }
                        .frame(height: 8)
                    }
                    Text("\(p.veces)").font(.subheadline.weight(.bold)).monospacedDigit()
                }
                .entrada(ver, 0.8 + 0.15 * Double(k))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { ver = true }
    }
}

struct DiapoLinea: View {
    let r: Resumen
    @State private var ver = false
    var body: some View {
        let l = r.topLinea!
        VStack(spacing: 18) {
            Spacer()
            Text("Tu línea").font(.title2.weight(.semibold)).entrada(ver)
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                let t = ctx.date.timeIntervalSinceReferenceDate
                ChapaGrande(texto: l.sinoptico, estilo: l.estilo, tam: 92)
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 18)
                    .rotation3DEffect(.degrees(ver ? 12 * sin(t * 1.1) : 90), axis: (x: 0.2, y: 1, z: 0), perspective: 0.6)
                    .scaleEffect(ver ? 1 : 0.4)
            }
            .frame(height: 200)
            .animation(.spring(duration: 1.0, bounce: 0.45).delay(0.2), value: ver)
            Text(l.nombre).font(.title.weight(.bold)).multilineTextAlignment(.center).entrada(ver, 0.6)
            Text("La consultaste \(l.veces) veces").font(.title3).opacity(0.9).entrada(ver, 0.8)
            if l.pct >= 25 {
                Text("El \(l.pct) % de las veces que miraste una línea, era esta").font(.callout).opacity(0.75).multilineTextAlignment(.center).entrada(ver, 1.0)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .onAppear { ver = true }
    }
}

struct DiapoHoras: View {
    let r: Resumen
    @State private var ver = false
    var body: some View {
        let m = Double(max(1, r.horas.max() ?? 1)), pico = r.horaPico, per = r.personaje
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            Text(per.titulo).font(.system(size: 54, weight: .black, design: .rounded)).minimumScaleFactor(0.5).lineLimit(2).entrada(ver)
            Text(per.texto).font(.title3).opacity(0.85).entrada(ver, 0.15)
            Spacer().frame(height: 30)
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(0..<24, id: \.self) { h in
                    Capsule()
                        .fill(h == pico ? Color.white : Color.white.opacity(0.4))
                        .frame(height: ver ? max(4, 190 * Double(r.horas[h]) / m) : 4)
                        .animation(.spring(duration: 0.9, bounce: 0.35).delay(0.4 + 0.03 * Double(h)), value: ver)
                }
            }
            .frame(height: 190, alignment: .bottom)
            HStack {
                ForEach(["0 h", "6 h", "12 h", "18 h", "24 h"], id: \.self) { t in Text(t); if t != "24 h" { Spacer() } }
            }
            .font(.caption.weight(.semibold)).opacity(0.7)
            Text("Tu hora punta: las \(pico):00").font(.title3.weight(.bold)).padding(.top, 10).entrada(ver, 1.3)
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { ver = true }
    }
}

struct DiapoPuntual: View {
    let r: Resumen
    let p: PuntBase
    @State private var ver = false
    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            HStack(spacing: 8) {
                Text("¿Fue puntual tu")
                ChapaGrande(texto: p.sinoptico, estilo: p.estilo, tam: 20)
                Text("?")
            }
            .font(.title2.weight(.semibold)).entrada(ver)
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 26)
                Circle().trim(from: 0, to: ver ? Double(p.puntual) / 100 : 0)
                    .stroke(AngularGradient(colors: [.white.opacity(0.7), .white], center: .center), style: StrokeStyle(lineWidth: 26, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 1.6).delay(0.3), value: ver)
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Contador(valor: ver ? Double(p.puntual) : 0).grande(76)
                        Text("%").font(.system(size: 34, weight: .bold, design: .rounded))
                    }
                    .animation(.easeInOut(duration: 1.6).delay(0.3), value: ver)
                    Text("a su hora").font(.headline).opacity(0.85)
                }
            }
            .frame(width: 250, height: 250)
            .padding(.vertical, 10)
            Text("Llegó cuando dijo STELA, con ±1,5 min de margen").font(.title3.weight(.semibold)).multilineTextAlignment(.center).entrada(ver, 1.4)
            Text(abs(p.retraso) < 1 ? "Y cuando falló, por muy poco" : p.retraso > 0 ? "De media, \(Puntualidad.minutos(p.retraso)) min más tarde de lo prometido" : "De media, se adelantó \(Puntualidad.minutos(p.retraso)) min")
                .font(.callout).opacity(0.8).multilineTextAlignment(.center).entrada(ver, 1.6)
            Spacer()
            Text(r.ejemplo ? "Datos de ejemplo" : "Medido por Bus Compostela desde diciembre de 2026").font(.caption).opacity(0.6)
        }
        .frame(maxWidth: .infinity)
        .onAppear { ver = true }
    }
}

struct DiapoRed: View {
    let red: PuntRed
    @State private var ver = false
    var body: some View {
        let ls = Array(red.lineas.sorted { $0.puntual > $1.puntual }.prefix(10))
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            Text("Toda la red").font(.title3.weight(.semibold)).opacity(0.85).entrada(ver)
            if let mejor = ls.first {
                HStack(spacing: 10) {
                    Text("La más puntual:").font(.system(size: 30, weight: .heavy, design: .rounded))
                    ChapaGrande(texto: mejor.sinoptico, estilo: mejor.estilo, tam: 26)
                }
                .minimumScaleFactor(0.6).lineLimit(1).entrada(ver, 0.1)
            }
            Spacer().frame(height: 16)
            ForEach(Array(ls.enumerated()), id: \.offset) { k, l in
                HStack(spacing: 10) {
                    ChapaGrande(texto: l.sinoptico, estilo: l.estilo, tam: 13).frame(width: 54, alignment: .leading)
                    GeometryReader { g in
                        Capsule().fill(l.color.mix(with: .white, by: 0.15))
                            .frame(width: ver ? g.size.width * Double(l.puntual) / 100 : 0)
                            .animation(.spring(duration: 1.0, bounce: 0.2).delay(0.4 + 0.08 * Double(k)), value: ver)
                    }
                    .frame(height: 14)
                    Text("\(l.puntual) %").font(.subheadline.weight(.bold)).monospacedDigit().frame(width: 48, alignment: .trailing)
                }
            }
            if let peor = ls.last, ls.count >= 3 {
                Text("La que más se hace esperar es la \(peor.sinoptico): \(Puntualidad.minutos(peor.retraso)) min más tarde de media")
                    .font(.callout).opacity(0.8).padding(.top, 12).entrada(ver, 1.3)
            }
            Spacer()
            if let t = red.puntual { Text("En total, el \(t) % de \(red.muestras.formatted()) buses medidos llegaron a su hora").font(.caption).opacity(0.65) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { ver = true }
    }
}

struct DiapoExtras: View {
    let r: Resumen
    @State private var ver = false
    var body: some View {
        let datos: [(String, Int, String)] = [("signpost.right.fill", r.paradasDistintas, "paradas distintas"), ("bus.fill", r.lineasDistintas, "líneas distintas"),
                                             ("location.viewfinder", r.seguidos, "veces viste dónde iba el bus"), ("bell.fill", r.avisos, "avisos")]
        VStack(alignment: .leading, spacing: 16) {
            Spacer()
            Text("Y además…").font(.system(size: 44, weight: .black, design: .rounded)).entrada(ver)
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(Array(datos.enumerated()), id: \.offset) { k, d in
                    VStack(alignment: .leading, spacing: 8) {
                        Image(systemName: d.0).font(.title2)
                        Contador(valor: ver ? Double(d.1) : 0).grande(48)
                            .animation(.easeOut(duration: 1.2).delay(0.4 + 0.12 * Double(k)), value: ver)
                        Text(d.2).font(.subheadline.weight(.semibold)).opacity(0.85).lineLimit(2, reservesSpace: true)
                    }
                    .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .scaleEffect(ver ? 1 : 0.6).opacity(ver ? 1 : 0)
                    .animation(.spring(duration: 0.7, bounce: 0.45).delay(0.2 + 0.12 * Double(k)), value: ver)
                }
            }
            if r.rutas > 0 { Text("Y planeaste \(r.rutas) rutas para ir a sitios nuevos").font(.callout).opacity(0.8).entrada(ver, 1.0) }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { ver = true }
    }
}

struct DiapoFinal: View {
    let r: Resumen
    let punt: PuntBase?
    let cerrar: () -> Void
    @State private var ver = false
    @State private var imagen: UIImage?
    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            TarjetaCompartir(r: r, punt: punt)
                .frame(width: 300, height: 533)
                .shadow(color: .black.opacity(0.4), radius: 30, y: 20)
                .rotation3DEffect(.degrees(ver ? 0 : 25), axis: (x: 1, y: 0, z: 0))
                .scaleEffect(ver ? 1 : 0.8).opacity(ver ? 1 : 0)
                .animation(.spring(duration: 0.9, bounce: 0.35), value: ver)
            HStack(spacing: 12) {
                if let imagen {
                    ShareLink(item: Image(uiImage: imagen), preview: SharePreview("Mi \(String(r.anio)) en bus", image: Image(uiImage: imagen))) {
                        Label("Compartir", systemImage: "square.and.arrow.up").font(.headline).frame(maxWidth: .infinity).frame(height: 52)
                            .background(.white, in: Capsule()).foregroundStyle(.black)
                    }
                }
                Button(action: cerrar) {
                    Text("Cerrar").font(.headline).frame(maxWidth: .infinity).frame(height: 52).background(.white.opacity(0.2), in: Capsule())
                }
            }
            .entrada(ver, 0.5)
            Spacer(minLength: 0)
        }
        .onAppear {
            ver = true
            let rd = ImageRenderer(content: TarjetaCompartir(r: r, punt: punt).frame(width: 360, height: 640))
            rd.scale = 3
            imagen = rd.uiImage
        }
    }
}

/// la tarjeta para compartir (también se dibuja como imagen 1080×1920)
struct TarjetaCompartir: View {
    let r: Resumen
    let punt: PuntBase?
    var body: some View {
        let lin = Paleta.color(r.topLinea?.estilo)
        let os = Color(red: 0.06, green: 0.06, blue: 0.1)
        VStack(alignment: .leading, spacing: 0) {
            Text("Mi \(String(r.anio)) en bus").font(.system(size: 34, weight: .black, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            Text("Santiago de Compostela").font(.subheadline.weight(.semibold)).opacity(0.75)
            Spacer(minLength: 16)
            if let l = r.topLinea {
                HStack(spacing: 12) {
                    ChapaGrande(texto: l.sinoptico, estilo: l.estilo, tam: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Mi línea").font(.caption.weight(.semibold)).opacity(0.7)
                        Text(l.nombre).font(.headline).lineLimit(1)
                    }
                }
                Spacer(minLength: 14)
            }
            fila("Días con bus", "\(r.dias)")
            fila("Consultas", r.consultas.formatted())
            if let p = r.topParadas.first { fila("Mi parada", p.titulo) }
            fila("Mi hora", "las \(r.horaPico):00")
            if let punt { fila("Mi \(punt.sinoptico), a su hora", "\(punt.puntual) %") }
            Spacer(minLength: 16)
            Text(r.personaje.titulo).font(.system(size: 28, weight: .black, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
            Spacer(minLength: 10)
            HStack {
                Image(systemName: "bus.fill")
                Text("Bus Compostela").font(.footnote.weight(.bold))
                Spacer()
                if r.ejemplo { Text("ejemplo").font(.caption2.weight(.bold)).opacity(0.7) }
            }
            .opacity(0.85)
        }
        .padding(26)
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            LinearGradient(colors: [lin.mix(with: os, by: 0.15), lin.mix(with: os, by: 0.55), Color(hex: "#c8102e").mix(with: os, by: 0.45)],
                           startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 34, style: .continuous))
        .environment(\.colorScheme, .dark)
    }
    func fila(_ a: String, _ b: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(a).font(.caption.weight(.semibold)).opacity(0.7)
            Text(b).font(.system(size: 22, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Entrada en Favoritas (diciembre y enero) y en Ajustes

struct TarjetaResumen: View {
    @State private var abierto: Resumen?
    static var temporada: Bool { let m = Calendar.current.component(.month, from: Date()); return m == 12 || m == 1 }
    var body: some View {
        Button {
            abierto = Resumen.delUsuario()
        } label: {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tu \(String(Resumen.anioActual)) en bus").font(.title3.weight(.heavy))
                    Text(Diario.shared.delAnio(Resumen.anioActual).count >= 20 ? "Tus paradas, tu línea y si fue puntual" : "Mira cómo será: se llena a medida que usas la app")
                        .font(.subheadline).opacity(0.85)
                }
                Spacer()
                Image(systemName: "play.fill").font(.title3).frame(width: 44, height: 44).background(.white.opacity(0.22), in: Circle())
            }
            .foregroundStyle(.white)
            .padding(18)
            .background(FondoVivo(colores: Paleta.malla(Color(hex: "#c8102e"), Color(hex: "#ff7a00"))))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .buttonStyle(.plain)
        .fullScreenCover(item: Binding(get: { abierto.map { ResumenAbierto(r: $0) } }, set: { abierto = $0?.r })) { x in ResumenView(r: x.r) }
    }
}
struct ResumenAbierto: Identifiable { let r: Resumen; var id: Int { r.hashValue } }
