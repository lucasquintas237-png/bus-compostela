import SwiftUI
import MapKit

struct ParadaView: View {
    let id: Int
    var lineaFiltro: Int? = nil
    @EnvironmentObject var favs: Favoritas
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var ajustes: Ajustes
    @EnvironmentObject var alertas: Alertas
    @State private var p: Parada?
    @State private var error: String?

    var body: some View {
        List {
            if let p {
                let ls = (p.lineas ?? []).filter { lineaFiltro == nil || $0.id == lineaFiltro }.sorted { $0.min < $1.min }
                if p.desfasado == true {
                    Label("STELA va lento: tiempos de las \(String((p.actualizado ?? "").suffix(5))), ya descontados", systemImage: "icloud.slash")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let first = ls.first {
                    Section {
                        // el próximo bus, como un widget de iOS: línea, destino y los minutos en grande
                        ProximoBus(l: first)
                        if first.min > 0 {
                            Button { nav.ir(.dondeVa(parada: id, linea: first.id)) } label: { Label("Ver dónde va", systemImage: "location.viewfinder") }
                        }
                        if first.min > 1 {
                            Button { alertas.pedir(parada: p, linea: first) } label: { Label("Avisarme cuando llegue", systemImage: "bell") }
                        }
                    }
                    if ls.count > 1 {
                        Section("Después") {
                            ForEach(ls.dropFirst()) { l in
                                Button { nav.ir(.dondeVa(parada: id, linea: l.id)) } label: { FilaLlegada(l: l).foregroundStyle(Color.primary) }
                                    .swipeActions(edge: .trailing) {
                                        if l.min > 1 { Button { alertas.pedir(parada: p, linea: l) } label: { Label("Avisarme", systemImage: "bell") }.tint(.orange) }
                                    }
                                    .contextMenu {
                                        Button { nav.ir(.dondeVa(parada: id, linea: l.id)) } label: { Label("Ver dónde va", systemImage: "location.viewfinder") }
                                        if l.min > 1 { Button { alertas.pedir(parada: p, linea: l) } label: { Label("Avisarme", systemImage: "bell") } }
                                        if let li = Red.shared.linea(id: l.id) { Button { nav.ir(.linea(li)) } label: { Label("Ver la línea \(l.sinoptico)", systemImage: "point.topleft.down.to.point.bottomright.curvepath") } }
                                    }
                            }
                        }
                    }
                } else {
                    Vacio(titulo: "Sin buses", icono: "moon.zzz", texto: "Ahora mismo no hay buses previstos en esta parada")
                }
                Section {
                    Button { nav.verEnMapa(parada: id) } label: { Label("Ver en el mapa", systemImage: "map") }
                    Button { nav.ir(.comoLlegar(id)) } label: { Label("Cómo llegar andando", systemImage: "figure.walk") }
                }
                Section { } footer: { EnDirecto(hora: p.actualizado) }
            } else if let error {
                Vacio(titulo: "No se pudo cargar", icono: "wifi.exclamationmark", texto: error)
            } else { Cargando() }
        }
        .listSectionSpacing(.compact)
        .navigationTitle(p?.nombre ?? "Parada \(id)")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let p {
                    ShareLink(item: URL(string: "https://bus-compostela.lucasquintas237.workers.dev/#/parada/\(id)")!, subject: Text(p.nombre),
                              message: Text("Próximos buses en \(p.nombre) (parada \(id))"))
                }
                Button {
                    withAnimation { favs.alternar(id, nombre: p?.nombre ?? "Parada \(id)") }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: { Image(systemName: favs.tiene(id) ? "star.fill" : "star") }
                .tint(favs.tiene(id) ? .yellow : nil)
                .accessibilityLabel(favs.tiene(id) ? "Quitar de favoritas" : "Guardar en favoritas")
            }
        }
        .refreshable { await cargar() }
        .task(id: id) {
            await cargar()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(p?.desfasado == true ? 10 : ajustes.refresco))
                await cargar()
            }
        }
    }

    func cargar() async {
        do {
            let n = try await API.get(lineaFiltro.map { "lineas/\($0)/parada/\(id)" } ?? "paradas/\(id)", as: Parada.self)
            withAnimation(.snappy) { p = n; error = nil }
            favs.actualizarNombre(id, n.nombre)
        } catch { if p == nil { self.error = error.localizedDescription } }
    }
}

/// El próximo bus, como un widget de iOS: la línea, su destino y los minutos en grande
struct ProximoBus: View {
    let l: Llegada
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Chapa(texto: l.sinoptico, estilo: l.estilo)
                    Text(l.min <= 2 ? "Llegando" : "Próximo bus").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(l.nombre).font(.headline).lineLimit(2)
                if !l.hora.isEmpty { Text("Pasa a las \(l.hora)").font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 8)
            Minutos(m: l.min, grande: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}