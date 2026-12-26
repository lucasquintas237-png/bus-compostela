import SwiftUI
import AppIntents

// Piezas de la actividad en directo de "Avisarme" (Dynamic Island y pantalla bloqueada).
// Están en Shared para que la app pueda enseñar la misma isla en la pantalla de demostración.
//
// Una actividad en directo no puede animarse sola fotograma a fotograma: lo que se mueve sin la app
// son los temporizadores del sistema (la cuenta atrás y el anillo, que se rellenan solos cada segundo)
// y las transiciones cuando la app manda una posición nueva del bus (el bus se desliza, los números ruedan).

private func rangoSeguro(_ a: Date, _ b: Date) -> ClosedRange<Date> { a...max(a.addingTimeInterval(1), b) }

/// El bus dentro de un anillo del color de la línea que se va cerrando solo hasta que llega
struct AnilloLlegada: View {
    let a: LlegadaAttributes
    let s: LlegadaAttributes.ContentState
    var tam: CGFloat = 46
    var fijo: Double? = nil          // solo para la demo dentro de la app

    var body: some View {
        let color = Color.sobreNegro(a.estilo)
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: tam * 0.085)
            if let f = fijo {
                Circle().trim(from: 0, to: f).stroke(color, style: StrokeStyle(lineWidth: tam * 0.085, lineCap: .round)).rotationEffect(.degrees(-90))
            } else {
                ProgressView(timerInterval: rangoSeguro(s.desde, s.llega), countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular).tint(color)
                    .frame(width: tam, height: tam)
            }
            Circle().fill(Color(hex: a.estilo)).padding(tam * 0.16)
            Image(systemName: "bus.fill").font(.system(size: tam * 0.32, weight: .semibold)).foregroundStyle(Color.sobre(a.estilo))
        }
        .frame(width: tam, height: tam)
        .accessibilityHidden(true)
    }
}

/// La cuenta atrás grande y la hora a la que llega
struct CuentaLlegada: View {
    let a: LlegadaAttributes
    let s: LlegadaAttributes.ContentState
    var fuente: Font = .system(size: 30, weight: .semibold, design: .rounded)
    var color: Color? = nil

    var llegando: Bool { s.llegando }

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if llegando {
                Text("Ya").font(fuente).foregroundStyle(.green)
            } else {
                Text(timerInterval: rangoSeguro(.now, s.llega), countsDown: true)
                    .font(fuente).monospacedDigit().multilineTextAlignment(.trailing)
                    .foregroundStyle(color ?? Color.sobreNegro(a.estilo))
                    .frame(width: 92, alignment: .trailing)
            }
            HStack(spacing: 3) {
                if s.retraso >= 2 {
                    Text("+\(s.retraso)").foregroundStyle(.orange).contentTransition(.numericText(value: Double(s.retraso)))
                }
                Text(llegando ? "llegando" : "a las \(s.llega.hora)")
                    .foregroundStyle(.secondary)
            }
            .font(.caption2.weight(.medium)).monospacedDigit()
        }
        .animation(.smooth, value: s.retraso)
        .accessibilityElement(children: .combine)
    }
}

/// El recorrido que le queda al bus hasta tu parada: la estela del color de la línea por donde ya pasó,
/// las paradas que le quedan como puntos, tu parada al final y el bus deslizándose cada vez que llega su GPS
struct RecorridoVivo: View {
    let a: LlegadaAttributes
    let s: LlegadaAttributes.ContentState
    var enIsla = false           // en la Dynamic Island: más bajo y con el botón de cancelar en la fila de texto

    var color: Color { Color(hex: a.estilo) }
    var tinta: Color { enIsla ? Color.sobreNegro(a.estilo) : color }
    var llegando: Bool { s.llegando }

    var body: some View {
        VStack(alignment: .leading, spacing: enIsla ? 6 : 8) {
            pista
            fila
        }
        .animation(.spring(duration: 0.9, bounce: 0.15), value: s.avance)
        .animation(.smooth, value: s.quedan)
        .animation(.smooth, value: s.siguientes.first)
    }

    private var pista: some View {
        GeometryReader { g in
            let ini: CGFloat = 4, fin = g.size.width - 12
            let f = CGFloat(max(0.03, min(0.94, s.avance)))
            let x = ini + (fin - ini) * f
            let n = s.conGPS ? min(s.quedan, 7) : 0
            let alto: CGFloat = enIsla ? 6 : 7
            ZStack(alignment: .leading) {
                // lo que queda: una calle tenue
                Capsule().fill(.primary.opacity(0.16)).frame(width: fin - ini, height: alto).offset(x: ini)
                // lo recorrido: una estela que se enciende hacia el bus
                Capsule()
                    .fill(LinearGradient(colors: [tinta.opacity(0.05), tinta.opacity(0.55), tinta], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(alto, x - ini), height: alto).offset(x: ini)
                // las paradas que le quedan, repartidas entre el bus y la tuya
                ForEach(0..<n, id: \.self) { k in
                    let px = x + (fin - x) * CGFloat(k + 1) / CGFloat(n + 1)
                    Circle().fill(.primary.opacity(k == 0 ? 0.9 : 0.45))
                        .frame(width: k == 0 ? 7 : 5, height: k == 0 ? 7 : 5)
                        .offset(x: px - (k == 0 ? 3.5 : 2.5))
                }
                // tu parada, con un halo
                ZStack {
                    Circle().fill(Color.stela.opacity(0.28)).frame(width: 22, height: 22)
                    Circle().fill(Color.stela).frame(width: 12, height: 12).overlay(Circle().stroke(.white, lineWidth: 2))
                }
                .offset(x: fin - 11)
                // el bus, con un brillo del color de la línea
                Image(systemName: "bus.fill").font(.system(size: enIsla ? 11 : 12, weight: .bold)).foregroundStyle(Color.sobre(a.estilo))
                    .frame(width: enIsla ? 30 : 32, height: enIsla ? 20 : 22)
                    .background(color, in: Capsule())
                    .overlay(Capsule().stroke(.white.opacity(enIsla ? 0.9 : 1), lineWidth: 1.5))
                    .shadow(color: tinta.opacity(0.7), radius: 6)
                    .offset(x: x - (enIsla ? 15 : 16))
            }
            .frame(height: 24)
        }
        .frame(height: 24)
    }

    private var fila: some View {
        HStack(spacing: 6) {
            Group {
                if llegando {
                    Label("Llegando a tu parada", systemImage: "figure.wave").foregroundStyle(.green)
                } else if s.otraVuelta == true {
                    Label("Terminando otra vuelta", systemImage: "arrow.triangle.2.circlepath")
                } else if s.enCabecera == true {
                    Label("En tu parada, esperando su hora", systemImage: "clock")
                } else if s.conGPS && s.quedan == 0 {
                    Label("Viene directo a tu parada", systemImage: "dot.radiowaves.left.and.right")
                } else if s.conGPS, let p = s.siguientes.first {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right").foregroundStyle(tinta)
                        Text(p).foregroundStyle(.primary.opacity(0.85))
                            .id(p).transition(.push(from: .bottom))
                    }
                } else {
                    Label("Según los minutos de STELA", systemImage: "clock")
                }
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            if s.conGPS && s.quedan > 0 {
                Text("\(s.quedan) parada\(s.quedan == 1 ? "" : "s")").monospacedDigit()
                    .contentTransition(.numericText(value: Double(s.quedan)))
            }
            if enIsla {
                Button(intent: CancelarAvisoIntent(avisoId: a.avisoId)) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 26, height: 26)
                }
                .buttonStyle(.plain).foregroundStyle(.white).background(.white.opacity(0.18), in: Circle())
                .accessibilityLabel("Cancelar aviso")
            }
        }
        .font(.caption.weight(.medium)).foregroundStyle(.secondary)
    }
}

/// La línea y hacia dónde va, para el centro de la isla abierta
struct CabeceraIsla: View {
    let a: LlegadaAttributes
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                Text(a.sinoptico).font(.subheadline.weight(.bold)).foregroundStyle(Color.sobreNegro(a.estilo))
                Text("Hacia \(a.destino)").font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            Text(a.parada).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// La isla abierta entera, dibujada dentro de la app para la captura de demostración
struct IslaDemo: View {
    let a = LlegadaAttributes(avisoId: "demo", paradaId: 409, lineaId: 5, parada: "Praza de Galicia", sinoptico: "L5", estilo: "#f18b52", destino: "Os Tilos")
    let s = LlegadaAttributes.ContentState(llega: .now.addingTimeInterval(372), avisar: .now.addingTimeInterval(252), minutos: 6, desde: .now.addingTimeInterval(-300),
                                           conGPS: true, quedan: 4, siguientes: ["Rúa do Hórreo", "Praza Roxa"], avance: 0.46, actualizado: .now, retraso: 2)
    var body: some View {
        VStack {
            VStack(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    AnilloLlegada(a: a, s: s, fijo: 0.46)
                    CabeceraIsla(a: a).padding(.top, 4)
                    CuentaLlegada(a: a, s: s)
                }
                RecorridoVivo(a: a, s: s, enIsla: true)
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 14)
            .background(.black, in: RoundedRectangle(cornerRadius: 44, style: .continuous))
            .environment(\.colorScheme, .dark)
            .padding(.horizontal, 10).padding(.top, 12)
            Spacer()
        }
        .background(Color(white: 0.55).ignoresSafeArea())
    }
}
