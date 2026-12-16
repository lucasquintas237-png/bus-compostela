import SwiftUI
import MapKit

// MARK: - Piezas comunes

struct Chapa: View {   // la "chapa" de color con el nombre de la línea
    let texto: String
    let color: Color
    var body: some View {
        Text(texto)
            .font(.subheadline.weight(.heavy))
            .foregroundStyle(.white)
            .frame(minWidth: 40, minHeight: 28)
            .padding(.horizontal, 4)
            .background(color, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct Minutos: View {
    let m: Int?
    var body: some View {
        Text(textoMin(m))
            .font(.title3.weight(.bold).monospacedDigit())
            .foregroundStyle(m ?? 99 <= 2 ? Color.green : Color.primary)
            .contentTransition(.numericText())
    }
}

struct FilaLlegada: View {
    let l: Llegada
    var body: some View {
        HStack(spacing: 12) {
            Chapa(texto: l.sinoptico, color: l.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.nombre).font(.subheadline).lineLimit(1)
                if let s = l.siguientes, !s.isEmpty {
                    Text("Después: " + s.prefix(3).map { "\($0) min" }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Minutos(m: l.minutosProximoPaso)
        }
        .padding(.vertical, 2)
    }
}

// MARK: - Favoritas

struct FavoritasView: View {
    @EnvironmentObject var favs: Favoritas
    @State private var paradas: [Int: Parada] = [:]
    var body: some View {
        List {
            if favs.ids.isEmpty {
                ContentUnavailableView("Sin favoritas", systemImage: "star",
                                       description: Text("Abre una parada y pulsa la estrella."))
            }
            ForEach(favs.ids, id: \.self) { id in
                Section {
                    if let p = paradas[id] {
                        ForEach((p.lineas ?? []).prefix(4)) { FilaLlegada(l: $0) }
                        if (p.lineas ?? []).isEmpty { Text("Sin buses ahora").foregroundStyle(.secondary) }
                    } else {
                        HStack { ProgressView(); Text("Cargando…").foregroundStyle(.secondary) }
                    }
                } header: {
                    NavigationLink(value: id) {
                        HStack {
                            Text(paradas[id]?.nombre ?? "Parada \(id)").font(.headline).foregroundStyle(.primary)
                            Text("\(id)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                    .textCase(nil)
                }
            }
        }
        .navigationTitle("Favoritas")
        .navigationDestination(for: Int.self) { ParadaView(id: $0) }
        .refreshable { await cargar() }
        .task { await cargar() }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(20)); await cargar() } }
    }
    func cargar() async {
        await withTaskGroup(of: (Int, Parada?).self) { g in
            for id in favs.ids { g.addTask { (id, try? await API.get("paradas/\(id)", as: Parada.self)) } }
            for await (id, p) in g { if let p { withAnimation { paradas[id] = p } } }
        }
    }
}

// MARK: - Parada

struct ParadaView: View {
    let id: Int
    @EnvironmentObject var favs: Favoritas
    @State private var p: Parada?
    @State private var error = false
    var body: some View {
        List {
            if let p {
                Section {
                    Map(initialPosition: .camera(.init(centerCoordinate: .init(latitude: p.coordenadas.latitud, longitude: p.coordenadas.longitud), distance: 700))) {
                        Marker(p.nombre, systemImage: "bus.fill", coordinate: .init(latitude: p.coordenadas.latitud, longitude: p.coordenadas.longitud))
                            .tint(Color(hex: "#c8102e"))
                    }
                    .frame(height: 170)
                    .listRowInsets(EdgeInsets())
                    .allowsHitTesting(false)
                }
                Section {
                    ForEach(p.lineas ?? []) { FilaLlegada(l: $0) }
                    if (p.lineas ?? []).isEmpty { Text("No hay buses en camino ahora mismo").foregroundStyle(.secondary) }
                } header: {
                    Text("Próximos buses")
                } footer: {
                    if let a = p.actualizado { Text("Datos de STELA · \(a.suffix(5))") }
                }
            } else if error {
                ContentUnavailableView("No se pudo cargar", systemImage: "wifi.exclamationmark", description: Text("Desliza hacia abajo para reintentar."))
            } else {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        }
        .navigationTitle(p?.nombre ?? "Parada \(id)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button { withAnimation { favs.toggle(id) } } label: {
                Image(systemName: favs.has(id) ? "star.fill" : "star")
            }
        }
        .refreshable { await cargar() }
        .task { await cargar() }
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(20)); await cargar() } }
    }
    func cargar() async {
        do { let n = try await API.get("paradas/\(id)", as: Parada.self); withAnimation { p = n; error = false } }
        catch { if p == nil { self.error = true } }
    }
}

// MARK: - Cerca

struct CercaView: View {
    @EnvironmentObject var ubi: Ubicacion
    @State private var paradas: [ParadaCorta] = []
    @State private var buscar = ""
    @State private var resultados: [ParadaCorta] = []
    var body: some View {
        List {
            if !buscar.isEmpty {
                ForEach(resultados) { fila($0) }
            } else if ubi.coord == nil {
                ContentUnavailableView {
                    Label("¿Dónde estás?", systemImage: "location.circle")
                } description: {
                    Text("Deja que la app vea tu ubicación para enseñarte las paradas cercanas.")
                } actions: {
                    Button("Usar mi ubicación") { ubi.pedir() }.buttonStyle(.borderedProminent)
                }
            } else {
                Section("Paradas cercanas") { ForEach(paradas) { fila($0) } }
            }
        }
        .navigationTitle("Cerca")
        .searchable(text: $buscar, prompt: "Parada o número")
        .navigationDestination(for: Int.self) { ParadaView(id: $0) }
        .task(id: buscar) {
            let t = buscar.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2 else { resultados = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            let q = t.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? t
            resultados = (try? await API.get("paradas/buscar?q=\(q)", as: [ParadaCorta].self)) ?? []
        }
        .task(id: ubi.coord?.latitude) {
            guard let c = ubi.coord else { ubi.pedir(); return }
            paradas = (try? await API.get("cerca?lat=\(c.latitude)&lon=\(c.longitude)", as: [ParadaCorta].self))?.prefix(15).map { $0 } ?? []
        }
    }
    func fila(_ p: ParadaCorta) -> some View {
        NavigationLink(value: p.id) {
            HStack(spacing: 12) {
                Image(systemName: "bus.fill").foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color(hex: "#c8102e"), in: Circle())
                VStack(alignment: .leading) {
                    Text(p.nombre).lineLimit(1)
                    Text("Parada \(p.id)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let d = p.distancia {
                    Text(d < 1000 ? "\(Int(d)) m" : String(format: "%.1f km", d / 1000))
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
    }
}

// MARK: - Líneas

struct LineasView: View {
    @State private var lineas: [Linea] = []
    var body: some View {
        List {
            grupo("Urbanas", lineas.filter { $0.sinoptico.hasPrefix("L") })
            grupo("Circulares", lineas.filter { $0.sinoptico.hasPrefix("C") })
            grupo("Otras", lineas.filter { !$0.sinoptico.hasPrefix("L") && !$0.sinoptico.hasPrefix("C") })
        }
        .navigationTitle("Líneas")
        .navigationDestination(for: Linea.self) { LineaView(linea: $0) }
        .task { lineas = (try? await API.get("lineas", as: [Linea].self)) ?? [] }
        .overlay { if lineas.isEmpty { ProgressView() } }
    }
    @ViewBuilder func grupo(_ t: String, _ ls: [Linea]) -> some View {
        if !ls.isEmpty {
            Section(t) {
                ForEach(ls) { l in
                    NavigationLink(value: l) {
                        HStack(spacing: 12) { Chapa(texto: l.sinoptico, color: l.color); Text(l.nombre).lineLimit(2) }
                    }
                }
            }
        }
    }
}

struct Trayecto: Decodable, Identifiable, Hashable { let id: Int; let nombre: String }
struct ParadaTrayecto: Decodable, Identifiable, Hashable { let id: Int; let nombre: String; let minuto: Int? }
struct Recorrido: Decodable { let coordinates: [[Double]] }

struct LineaView: View {
    let linea: Linea
    @State private var trayectos: [Trayecto] = []
    @State private var sel: Int?
    @State private var paradas: [ParadaTrayecto] = []
    @State private var ruta: [CLLocationCoordinate2D] = []
    var body: some View {
        List {
            Section {
                Map {
                    if ruta.count > 1 { MapPolyline(coordinates: ruta).stroke(linea.color, lineWidth: 5) }
                }
                .frame(height: 220)
                .listRowInsets(EdgeInsets())
            }
            if trayectos.count > 1 {
                Picker("Sentido", selection: $sel) {
                    ForEach(trayectos) { Text($0.nombre).tag(Optional($0.id)) }
                }
            }
            Section("Paradas") {
                ForEach(Array(paradas.enumerated()), id: \.offset) { i, p in
                    NavigationLink(value: p.id) {
                        HStack(spacing: 14) {
                            ZStack {
                                Rectangle().fill(linea.color).frame(width: 4)
                                    .padding(.top, i == 0 ? 22 : -12).padding(.bottom, i == paradas.count - 1 ? 22 : -12)
                                Circle().strokeBorder(linea.color, lineWidth: 3).background(Circle().fill(.background)).frame(width: 14, height: 14)
                            }
                            .frame(width: 20)
                            Text(p.nombre).lineLimit(1)
                            Spacer()
                            if let m = p.minuto { Text("+\(m)′").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        }
                    }
                }
            }
        }
        .navigationTitle(linea.sinoptico)
        .navigationDestination(for: Int.self) { ParadaView(id: $0) }
        .task {
            trayectos = (try? await API.get("lineas/\(linea.id)/trayectos", as: [Trayecto].self)) ?? []
            if sel == nil { sel = trayectos.first?.id }
        }
        .task(id: sel) {
            guard let t = sel else { return }
            paradas = (try? await API.get("trayectos/\(t)/paradas", as: [ParadaTrayecto].self)) ?? []
            let r = try? await API.get("trayectos/\(t)/recorrido", as: Recorrido.self)
            ruta = r?.coordinates.compactMap { $0.count >= 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil } ?? []
        }
    }
}

// MARK: - Mapa con los buses en directo

struct MapaView: View {
    @State private var buses: [Vehiculo] = []
    @State private var filtro: Int?
    @State private var lineas: [Linea] = []
    @State private var camara: MapCameraPosition = .camera(.init(centerCoordinate: .init(latitude: 42.8782, longitude: -8.5448), distance: 9000))
    var body: some View {
        Map(position: $camara) {
            ForEach(Array(buses.enumerated()), id: \.offset) { _, b in
                if filtro == nil || filtro == b.lineaId {
                    Annotation(b.sinoptico, coordinate: b.coord, anchor: .center) {
                        Text(b.sinoptico)
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(b.color, in: Circle())
                            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                            .shadow(radius: 2, y: 1)
                    }
                    .annotationTitles(.hidden)
                }
            }
            UserAnnotation()
        }
        .mapControls { MapUserLocationButton(); MapCompass() }
        .safeAreaInset(edge: .top) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip("Todas", nil, .primary)
                    ForEach(lineas) { chip($0.sinoptico, $0.id, $0.color) }
                }
                .padding(.horizontal)
            }
            .padding(.vertical, 6)
        }
        .overlay(alignment: .bottomLeading) {
            Label("\(buses.filter { filtro == nil || $0.lineaId == filtro }.count) buses en directo", systemImage: "dot.radiowaves.left.and.right")
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding()
        }
        .task { lineas = (try? await API.get("lineas", as: [Linea].self)) ?? [] }
        .task {
            while !Task.isCancelled {
                if let v = try? await API.get("vehiculos", as: [Vehiculo].self) { withAnimation(.linear(duration: 1.5)) { buses = v } }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
    func chip(_ t: String, _ id: Int?, _ c: Color) -> some View {
        Button { withAnimation { filtro = id } } label: {
            HStack(spacing: 6) {
                if id != nil { Circle().fill(c).frame(width: 10, height: 10) }
                Text(t).font(.subheadline.weight(.semibold))
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(filtro == id ? AnyShapeStyle(Color.accentColor.opacity(0.25)) : AnyShapeStyle(.regularMaterial), in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Avisos

struct AvisosView: View {
    @State private var avisos: [Incidencia]?
    var body: some View {
        List {
            if let avisos, avisos.isEmpty {
                ContentUnavailableView("Todo en orden", systemImage: "checkmark.seal",
                                       description: Text("STELA no ha publicado avisos ahora mismo."))
            }
            ForEach(avisos ?? []) { a in
                VStack(alignment: .leading, spacing: 4) {
                    Text(a.titulo).font(.headline)
                    if let t = a.texto { Text(t).font(.subheadline).foregroundStyle(.secondary) }
                }
            }
        }
        .navigationTitle("Avisos")
        .task { avisos = (try? await API.get("incidencias", as: [Incidencia].self)) ?? [] }
        .overlay { if avisos == nil { ProgressView() } }
    }
}
