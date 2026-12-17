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
                Section {
                    HStack(spacing: 8) {
                        Button { nav.verEnMapa(parada: id) } label: { Label("Ver en el mapa", systemImage: "map").frame(maxWidth: .infinity) }
                        Button { nav.ir(.comoLlegar(id)) } label: { Label("Cómo llegar", systemImage: "figure.walk").frame(maxWidth: .infinity) }
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                if let first = ls.first {
                    Section {
                        ProximoBus(l: first, paradaId: id)
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                        if first.min > 0 {
                            HStack(spacing: 8) {
                                if first.min > 0 {
                                    Button { nav.ir(.dondeVa(parada: id, linea: first.id)) } label: { Label("Ver dónde va", systemImage: "location.viewfinder").frame(maxWidth: .infinity) }
                                }
                                if first.min > 1 {
                                    Button { alertas.pedir(parada: p, linea: first) } label: { Label("Avisarme", systemImage: "bell").frame(maxWidth: .infinity) }
                                }
                            }
                            .buttonStyle(.bordered).controlSize(.large)
                            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                        }
                    }
                    if ls.count > 1 {
                        Section("Después") {
                            ForEach(ls.dropFirst()) { l in
                                Button { nav.ir(.linea(Red.shared.linea(id: l.id) ?? Linea(id: l.id, sinoptico: l.sinoptico, nombre: l.nombre, estilo: l.estilo, incidencias: nil, web: nil))) } label: {
                                    FilaLlegada(l: l, accionAviso: { alertas.pedir(parada: p, linea: l) }).foregroundStyle(Color.primary)
                                }
                                .contextMenu {
                                    Button { nav.ir(.dondeVa(parada: id, linea: l.id)) } label: { Label("Ver dónde va", systemImage: "location.viewfinder") }
                                    Button { alertas.pedir(parada: p, linea: l) } label: { Label("Avisarme", systemImage: "bell") }
                                }
                            }
                        }
                    }
                } else {
                    Vacio(titulo: "Sin buses", icono: "moon.zzz", texto: "Ahora mismo no hay buses previstos en esta parada")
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

/// La tarjeta del próximo bus: la línea, su destino, los minutos en grande y el bus acercándose por su línea
struct ProximoBus: View {
    let l: Llegada
    let paradaId: Int
    @EnvironmentObject var nav: Navegacion

    var body: some View {
        Button { if let li = Red.shared.linea(id: l.id) { nav.ir(.linea(li)) } } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 12) {
                    Chapa(texto: l.sinoptico, estilo: l.estilo, grande: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(l.min <= 2 ? "Llegando" : "Próximo bus").font(.subheadline.weight(.semibold))
                        if !l.hora.isEmpty { Text("Pasa a las \(l.hora)").font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Minutos(m: l.min, grande: true)
                }
                Text(l.nombre).font(.title3.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                // el bus en su camino: cuanto menos falta, más cerca de la parada
                GeometryReader { g in
                    let x = max(0, min(1, 1 - Double(l.min) / 20))
                    ZStack(alignment: .leading) {
                        Capsule().fill(l.color.opacity(0.25)).frame(height: 4)
                        Capsule().fill(l.color).frame(width: max(8, (g.size.width - 28) * x), height: 4)
                        Image(systemName: "bus.fill").font(.caption).foregroundStyle(l.tinta)
                            .frame(width: 26, height: 26).background(l.color, in: Circle())
                            .offset(x: (g.size.width - 28) * x)
                        Image(systemName: "mappin.circle.fill").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .animation(.smooth(duration: 0.8), value: l.min)
                }
                .frame(height: 26)
            }
            .padding(20)
            .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
            .overlay(alignment: .leading) { RoundedRectangle(cornerRadius: 2).fill(l.color).frame(width: 4).padding(.vertical, 20) }
            .foregroundStyle(Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
