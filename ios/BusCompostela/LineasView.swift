import SwiftUI
import MapKit

// MARK: - Líneas: lista agrupada, como el transporte de Apple Maps

struct LineasView: View {
    @EnvironmentObject var red: Red
    @State private var filtro = ""

    var filtradas: [Linea] {
        let t = filtro.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return red.lineas }
        return red.lineas.filter { $0.sinoptico.localizedCaseInsensitiveContains(t) || $0.nombre.localizedCaseInsensitiveContains(t) }
    }

    var body: some View {
        List {
            if filtro.isEmpty {
                Section {
                    NavigationLink(value: Destino.interurbano) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Autobuses interurbanos")
                                Text("Entre concellos de Galicia · Xunta").font(.footnote).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "bus.doubledecker").foregroundStyle(.indigo) }
                    }
                }
            }
            ForEach(TipoLinea.allCases, id: \.self) { tipo in
                let ls = filtradas.filter { $0.tipo == tipo }
                if !ls.isEmpty {
                    Section {
                        ForEach(ls) { l in NavigationLink(value: Destino.linea(l)) { FilaLinea(l: l) } }
                    } header: { Text(tipo.rawValue) } footer: { if filtro.isEmpty && !tipo.detalle.isEmpty { Text(tipo.detalle) } }
                }
            }
        }
        .navigationTitle("Líneas")
        .searchable(text: $filtro, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Filtrar líneas")
        .barraComun()
        .overlay { if red.lineas.isEmpty { ProgressView() } }
        .refreshable { await red.cargar(forzar: true) }
        .task { await red.cargar() }
    }
}

struct FilaLinea: View {
    let l: Linea
    var body: some View {
        HStack(spacing: 12) {
            Chapa(texto: l.sinoptico, estilo: l.estilo)
            VStack(alignment: .leading, spacing: 2) {
                // "Aeroporto - Palacio Congresos - Hórreo ( Estación" → origen y destino, sin paréntesis a medias
                let partes = l.nombre.components(separatedBy: " - ").map { s -> String in
                    var t = s.trimmingCharacters(in: .whitespaces)
                    if t.contains("("), !t.contains(")") { t = t.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: "  ", with: " ") }
                    return t
                }
                Text(partes.first ?? l.nombre).lineLimit(1)
                if partes.count > 1 { Text("→ " + (partes.last ?? "")).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if (l.incidencias ?? 0) > 0 { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Con avisos") }
        }
    }
}

func rectDe(_ cs: [CLLocationCoordinate2D]) -> MKMapRect {
    let r = cs.map { MKMapPoint($0) }.reduce(MKMapRect.null) { $0.union(MKMapRect(origin: $1, size: MKMapSize(width: 1, height: 1))) }
    return r.insetBy(dx: -r.width * 0.12, dy: -r.height * 0.12)
}

// MARK: - Ficha de una línea

struct LineaView: View {
    let linea: Linea
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var ajustes: Ajustes
    @State private var trayectos: [Trayecto] = []
    @State private var sel: Int?
    @State private var paradas: [ParadaCorta] = []
    @State private var ruta: [CLLocationCoordinate2D] = []
    @State private var info: DetalleLinea?
    @State private var incid: [Incidencia] = []
    /// cuándo pasa el próximo bus de esta línea por cada parada, en directo (los mismos datos que la ficha de la parada)
    @State private var directo: [Int: Int] = [:]
    @State private var conDirecto = false
    /// dónde va cada bus de la línea en este recorrido: índice de la parada que acaba de dejar atrás → cuántos buses
    @State private var busesTras: [Int: Int] = [:]

    private struct TiempoMulti: Decodable { let lineaId: Int; let min: Int }

    var body: some View {
        List {
            Section {
                Map(position: .constant(ruta.count > 1 ? .rect(rectDe(ruta)) : .automatic), interactionModes: []) {
                    if ruta.count > 1 {
                        MapPolyline(coordinates: ruta).stroke(Color.black.opacity(Color.claro(linea.estilo) ? 0.45 : 0.18), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                        MapPolyline(coordinates: ruta).stroke(linea.color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    }
                    if let a = ruta.first { Marker("Salida", systemImage: "flag.fill", coordinate: a).tint(linea.color) }
                }
                .frame(height: 220)
                .listRowInsets(EdgeInsets())
                .onTapGesture { nav.verEnMapa(linea: linea.id) }
            } footer: { Text("Toca el mapa para ver los buses de la \(linea.sinoptico) en directo") }

            if !incid.isEmpty {
                Section("Avisos") {
                    ForEach(incid) { i in Label(i.titulo, systemImage: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor) }
                }
            }
            Section {
                ForEach(Array(paradas.enumerated()), id: \.offset) { i, p in
                    NavigationLink(value: Destino.parada(p.id)) {
                        HStack(spacing: 12) {
                            Circle().fill(i == 0 || i == paradas.count - 1 ? linea.color : Color.clear)
                                .stroke(linea.color, lineWidth: 2.5).frame(width: 12, height: 12)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.nombre).lineLimit(2)
                                Text("Parada \(p.id)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if let m = directo[p.id] {
                                Text(m <= 0 ? "Ya" : "\(m) min").font(.subheadline.weight(.semibold)).monospacedDigit()
                                    .foregroundStyle(m <= 2 ? .green : .primary)
                                    .contentTransition(.numericText(value: Double(m)))
                            }
                        }
                    }
                    // el bus, dibujado entre las dos paradas por las que va: así se entiende un "Ya" seguido de "30 min"
                    // (el de "Ya" acaba de pasar y el siguiente viene detrás)
                    if let n = busesTras[i], n > 0 {
                        HStack(spacing: 12) {
                            Image(systemName: "bus.fill").font(.system(size: 11, weight: .bold)).foregroundStyle(linea.tinta)
                                .frame(width: 24, height: 24).background(linea.color, in: Circle())
                                .overlay(Circle().stroke(.white, lineWidth: 1.5))
                                .padding(.leading, -6)
                            Text(n == 1 ? "Un \(linea.sinoptico) va por aquí" : "\(n) buses \(linea.sinoptico) van por aquí")
                                .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .listRowSeparator(.hidden)
                        .accessibilityElement(children: .combine)
                    }
                }
            } header: {
                if trayectos.count > 1 {
                    Picker("Sentido", selection: $sel) { ForEach(trayectos) { Text($0.nombre).tag(Optional($0.id)) } }
                        .pickerStyle(.menu).textCase(nil).padding(.leading, -12)
                } else { Text("\(paradas.count) paradas") }
            } footer: {
                if !paradas.isEmpty {
                    Text(conDirecto ? "Cuándo pasa el próximo \(linea.sinoptico) por cada parada, en directo" : "Sin tiempos en directo ahora mismo")
                }
            }

            if let i = info?.informacion, !i.isEmpty {
                Section("Información") {
                    Text(i.replacingOccurrences(of: "</p>", with: "\n").replacingOccurrences(of: "<br>", with: "\n").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(linea.sinoptico)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Línea \(linea.sinoptico)").font(.headline)
                    Text(linea.nombre).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !ajustes.simple { Button { nav.verEnMapa(linea: linea.id) } label: { Label("Buses en el mapa", systemImage: "map") } }
                    if let w = info?.web ?? linea.web, let u = URL(string: w) { Link(destination: u) { Label("Horarios oficiales", systemImage: "clock") } }
                    ShareLink(item: URL(string: "https://bus-compostela.lucasquintas237.workers.dev/#/linea/\(linea.id)")!) { Label("Compartir", systemImage: "square.and.arrow.up") }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("Más")
            }
        }
        .task {
            trayectos = (try? await API.get("lineas/\(linea.id)/trayectos", as: [Trayecto].self)) ?? []
            if sel == nil { sel = trayectos.first?.id }
            info = try? await API.get("lineas/\(linea.id)?lang=\(ajustes.idioma.rawValue)", as: DetalleLinea.self)
            let inc = (try? await API.get("incidencias?lang=\(ajustes.idioma.rawValue)", as: [Incidencia].self)) ?? []
            incid = inc.filter { $0.lineas.contains { $0.sinoptico == linea.sinoptico } }
        }
        .task(id: sel) {
            guard let t = sel else { return }
            paradas = (try? await API.get("trayectos/\(t)/paradas", as: [ParadaCorta].self)) ?? []
            let r = try? await API.get("trayectos/\(t)/recorrido", as: Recorrido.self)
            ruta = r?.coordinates.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil } ?? []
            // tiempos en directo de toda la línea, y se refrescan cada 30 s mientras la miras
            directo = [:]; busesTras = [:]
            while !Task.isCancelled {
                // los buses de la línea sobre este recorrido (los parados solo si están encima de la calle)
                if let tz = await Trazados.shared.de(linea.id).first(where: { $0.id == t }), let ps = tz.paradas,
                   let vs = try? await API.get("vehiculos", as: [Vehiculo].self) {
                    var b: [Int: Int] = [:]
                    for v in vs where v.lineaId == linea.id {
                        let marcha = (v.velocidad ?? 0) >= 5
                        guard let e = tz.encajar(.init(latitude: v.lat, longitude: v.lon), rumbo: v.rumbo ?? 0, enMarcha: marcha, esperado: nil),
                              marcha || e.d < 25, let k = ps.lastIndex(where: { $0.s <= e.s + 10 }), k < ps.count - 1 else { continue }
                        b[ps[k].i, default: 0] += 1
                    }
                    withAnimation(.smooth) { busesTras = b }
                }
                let ids = paradas.map { String($0.id) }.joined(separator: ",")
                if !ids.isEmpty, let t = try? await API.get("tiempos?paradas=\(ids)", as: [String: [TiempoMulti]].self) {
                    var d: [Int: Int] = [:]
                    for (k, v) in t {
                        if let id = Int(k), let m = v.filter({ $0.lineaId == linea.id }).map(\.min).min() { d[id] = m }
                    }
                    withAnimation(.smooth) { directo = d }
                    conDirecto = !d.isEmpty
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}
