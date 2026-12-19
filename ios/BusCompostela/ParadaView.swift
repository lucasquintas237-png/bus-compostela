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
    @State private var sinConexion = false
    @State private var punt: [PuntParada] = []
    @State private var hor: [HorLinea] = []

    /// líneas del horario que ahora no tienen tiempo real (las que sí lo tienen ya salen arriba)
    func horSin(_ ls: [Llegada]) -> [HorLinea] {
        hor.filter { h in (lineaFiltro == nil || h.id == lineaFiltro) && !ls.contains { $0.id == h.id } }
    }

    var body: some View {
        List {
            if let p {
                let ls = (p.lineas ?? []).filter { lineaFiltro == nil || $0.id == lineaFiltro }.sorted { $0.min < $1.min }
                Section {
                    // el número ya está en la barra de arriba ("Parada 661"): aquí solo el nombre
                    Text(p.nombre).font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                    .listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                }
                if sinConexion {
                    Label("Sin conexión: tiempos de las \(String((p.actualizado ?? "").suffix(5))). Se vuelve a intentar solo", systemImage: "wifi.slash")
                        .font(.footnote).foregroundStyle(.orange)
                }
                if p.desfasado == true {
                    Label("STELA va lento: tiempos de las \(String((p.actualizado ?? "").suffix(5))), ya descontados", systemImage: "icloud.slash")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let first = ls.first {
                    Section {
                        // el próximo bus, como un widget de iOS: línea, destino y los minutos en grande
                        ProximoBus(l: first, nota: Puntualidad.nota(punt.first { $0.lineaId == first.id }))
                        Button { nav.ir(.dondeVa(parada: id, linea: first.id)) } label: { Label(first.min <= 0 ? "Verlo llegar" : "Ver dónde va", systemImage: "location.viewfinder") }
                        FilaAviso(parada: p, linea: first)
                    }
                    if ls.count > 1 {
                        Section("Después") {
                            ForEach(ls.dropFirst()) { l in
                                Button { nav.ir(.dondeVa(parada: id, linea: l.id)) } label: {
                                    FilaLlegada(l: l, conAviso: alertas.activo(parada: id, linea: l.id) != nil).foregroundStyle(Color.primary)
                                }
                                    .swipeActions(edge: .trailing) {
                                        if let a = alertas.activo(parada: id, linea: l.id) {
                                            Button(role: .destructive) { alertas.quitar(a) } label: { Label("Cancelar aviso", systemImage: "bell.slash") }
                                        } else if l.min > 1 { Button { alertas.pedir(parada: p, linea: l) } label: { Label("Avisarme", systemImage: "bell") }.tint(.orange) }
                                    }
                                    .contextMenu {
                                        Button { nav.ir(.dondeVa(parada: id, linea: l.id)) } label: { Label("Ver dónde va", systemImage: "location.viewfinder") }
                                        if let a = alertas.activo(parada: id, linea: l.id) {
                                            Button(role: .destructive) { alertas.quitar(a) } label: { Label("Cancelar aviso", systemImage: "bell.slash") }
                                        } else if l.min > 1 { Button { alertas.pedir(parada: p, linea: l) } label: { Label("Avisarme", systemImage: "bell") } }
                                        if let li = Red.shared.linea(id: l.id) { Button { nav.ir(.linea(li)) } label: { Label("Ver la línea \(l.sinoptico)", systemImage: "point.topleft.down.to.point.bottomright.curvepath") } }
                                    }
                            }
                        }
                    }
                } else {
                    VacioBus(titulo: horSin(ls).isEmpty ? "Sin buses" : "Sin tiempo real", texto: horSin(ls).isEmpty ? "Ahora mismo no hay buses previstos en esta parada"
                             : "STELA no da tiempos ahora. Abajo tienes las próximas horas del horario")
                }
                HorarioSeccion(lineas: horSin(ls))
                PuntualidadSeccion(lista: punt.filter { x in lineaFiltro == nil || x.lineaId == lineaFiltro })
                Section {
                    if !ajustes.simple { Button { nav.verEnMapa(parada: id) } label: { Label("Ver en el mapa", systemImage: "map") } }
                    Button { nav.ir(.comoLlegar(id)) } label: { Label("Cómo llegar andando", systemImage: "figure.walk") }
                }
                Section { } footer: { EnDirecto(hora: p.actualizado) }
            } else if let error {
                Vacio(titulo: "No se pudo cargar", icono: "wifi.exclamationmark", texto: error)
            } else { Cargando() }
        }
        .listSectionSpacing(.compact)
        .navigationTitle(p?.nombre ?? "Parada \(id)")
        // nombres largos ("Virxe da Cerca (Praza de abastos 2)") no caben en el título grande: va entero arriba de la lista
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .principal) { Text("Parada \(id)").font(.headline) } }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if let p {
                    ShareLink(item: URL(string: "https://bus-compostela.lucasquintas237.workers.dev/#/parada/\(id)")!, subject: Text(p.nombre),
                              message: Text("Próximos buses en \(p.nombre) (parada \(id))"))
                }
                Button {
                    withAnimation { favs.alternar(id, nombre: p?.nombre ?? "Parada \(id)") }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: { Image(systemName: favs.tiene(id) ? "star.fill" : "star").symbolEffect(.bounce, value: favs.tiene(id)) }
                .tint(favs.tiene(id) ? .yellow : nil)
                .accessibilityLabel(favs.tiene(id) ? "Quitar de favoritas" : "Guardar en favoritas")
            }
        }
        .refreshable { await cargar() }
        .task(id: id) { punt = (try? await API.get("puntualidad/\(id)", as: [PuntParada].self)) ?? [] }
        .task(id: id) {
            // el horario cambia poco: se pide al entrar y cada 5 min
            while !Task.isCancelled {
                if let h = try? await API.get("horarios/\(id)", as: HorarioParada.self) { withAnimation { hor = h.lineas } }
                try? await Task.sleep(for: .seconds(300))
            }
        }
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
            withAnimation(.snappy) { p = n; error = nil; sinConexion = false }
            favs.actualizarNombre(id, n.nombre)
        } catch { if p == nil { self.error = error.localizedDescription } else { withAnimation { sinConexion = true } } }
    }
}

/// "Avisarme", o el aviso que ya tienes con su botón de cancelar (lo mismo en Parada y en Ver dónde va)
struct FilaAviso: View {
    let parada: Parada
    let linea: Llegada
    @EnvironmentObject var alertas: Alertas
    var body: some View {
        if let a = alertas.activo(parada: parada.id, linea: linea.id) {
            HStack(spacing: 12) {
                Image(systemName: "bell.badge.fill").foregroundStyle(.orange).symbolRenderingMode(.multicolor)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Aviso activo")
                    Text(a.andando ? "Te dirá cuándo salir hacia la parada" : "Sonará \(a.antes) min antes de que llegue").font(.caption).foregroundStyle(.secondary)
                    let retraso = Int((a.llega.timeIntervalSince(a.llegaInicial ?? a.llega) / 60).rounded())
                    if retraso >= 2 { Text("Va con \(retraso) min de retraso").font(.caption.weight(.semibold)).foregroundStyle(.orange) }
                }
                Spacer(minLength: 4)
                Button("Cancelar", role: .destructive) { withAnimation { alertas.quitar(a) } }
                    .buttonStyle(.bordered).controlSize(.small)
            }
        } else if linea.min > 1 {
            Button { alertas.pedir(parada: parada, linea: linea) } label: { Label("Avisarme cuando llegue", systemImage: "bell") }
        }
    }
}

/// El próximo bus, como un widget de iOS: la línea, su destino y los minutos en grande
struct ProximoBus: View {
    let l: Llegada
    var nota: String? = nil
    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Chapa(texto: l.sinoptico, estilo: l.estilo)
                    Text(l.min <= 2 ? "Llegando" : "Próximo bus").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text("Hacia " + Texto.destino(l.nombre)).font(.headline).lineLimit(2)
                if !l.hora.isEmpty { Text("Pasa a las \(l.hora)").font(.subheadline).foregroundStyle(.secondary) }
                if let nota {
                    HStack(spacing: 4) { Image(systemName: "clock.badge.exclamationmark"); Text(nota) }
                        .font(.caption.weight(.semibold)).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            Minutos(m: l.min, grande: true)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}