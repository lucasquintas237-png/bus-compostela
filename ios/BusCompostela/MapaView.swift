import SwiftUI
import MapKit

struct MapaView: View {
    @EnvironmentObject var red: Red
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var ajustes: Ajustes
    @StateObject private var vivos = BusesEnDirecto()
    @State private var camara: MapCameraPosition = .camera(.init(centerCoordinate: .init(latitude: 42.8782, longitude: -8.5448), distance: 9000))
    @State private var region: MKCoordinateRegion?
    @State private var hoja: ParadaCorta?
    @State private var bus: BusVivo?
    @State private var rutas: [[CLLocationCoordinate2D]] = []
    @Environment(\.accessibilityReduceMotion) var rmSistema

    var filtro: Int? { nav.mapaLinea }
    var lineaFiltro: Linea? { filtro.flatMap { red.linea(id: $0) } }

    /// paradas a la vista (solo con zoom suficiente, como mucho 250 para que el mapa vaya fluido)
    var paradasVisibles: [ParadaCorta] {
        guard ajustes.verParadas, let r = region, r.span.latitudeDelta < 0.03 else { return [] }
        let sel = lineaFiltro?.sinoptico
        return Array(red.paradas.filter { p in
            abs(p.coordenadas.latitud - r.center.latitude) < r.span.latitudeDelta * 0.6 &&
            abs(p.coordenadas.longitud - r.center.longitude) < r.span.longitudeDelta * 0.6 &&
            (sel == nil || (p.lineas ?? []).contains { $0.sinoptico == sel })
        }.prefix(250))
    }

    var body: some View {
        // la misma navegación que el resto de la app: los botones de las pantallas abiertas desde el mapa funcionan
        NavigationStack(path: nav.ruta(.mapa)) {
            Map(position: $camara) {
                ForEach(rutas.indices, id: \.self) { i in
                    MapPolyline(coordinates: rutas[i]).stroke(Color.black.opacity(Color.claro(lineaFiltro?.estilo) ? 0.4 : 0.15), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: rutas[i]).stroke((lineaFiltro?.color ?? .gray).opacity(i == 0 ? 0.9 : 0.5), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                }
                ForEach(paradasVisibles) { p in
                    Annotation(p.nombre, coordinate: p.coordenadas.cl, anchor: .center) {
                        Circle().fill(Color.stela).stroke(.white, lineWidth: 2).frame(width: 12, height: 12)
                            .padding(10).contentShape(Rectangle())
                            .onTapGesture { hoja = p }
                    }
                    .annotationTitles(.hidden)
                }
                ForEach(vivos.buses.filter { filtro == nil || $0.lineaId == filtro }) { b in
                    Annotation(b.sinoptico, coordinate: b.coord, anchor: .center) {
                        IconoBus(sinoptico: b.sinoptico, estilo: b.estilo, rumbo: b.rumbo, conRumbo: b.trazado != nil,
                                 pequeno: (region?.span.latitudeDelta ?? 0.08) > 0.035)
                            .onTapGesture { bus = b }
                    }
                    .annotationTitles(.hidden)
                }
                UserAnnotation()
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll, showsTraffic: false))
            .mapControls { MapUserLocationButton(); MapCompass(); MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { region = $0.region }
            .overlay(alignment: .topLeading) { filtroMenu.padding(.leading, 16).padding(.top, 8) }
            .overlay(alignment: .top) {
                // las paradas solo se dibujan de cerca (para que el mapa vaya fluido): decirlo en vez de que parezca que faltan
                if ajustes.verParadas, let r = region, r.span.latitudeDelta >= 0.03 {
                    Label("Acerca el mapa para ver las paradas", systemImage: "plus.magnifyingglass")
                        .font(.footnote.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 7)
                        .vidrio(Capsule()).padding(.top, 60)
                        .transition(.opacity).allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottomLeading) {
                Label("\(vivos.buses.filter { filtro == nil || $0.lineaId == filtro }.count) buses en directo", systemImage: "dot.radiowaves.left.and.right")
                    .font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
                    .vidrio(Capsule()).padding()
            }
            .sheet(item: $hoja) { p in
                HojaParada(p: p) { d in hoja = nil; nav.rutas[.mapa, default: []].append(d) }
                    .presentationDetents([.fraction(0.42), .large]).presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.42)))
            }
            .alert(item: $bus) { b in
                Alert(title: Text("\(b.sinoptico) · \(Int((b.raw.velocidad ?? 0).rounded())) km/h"),
                      message: Text("Su GPS llegó hace \(max(0, Int(Date().timeIntervalSince(b.fixT)))) s. Entre un GPS y otro, el bus avanza por su calle sin pasarse de la próxima parada"))
            }
            .navigationDestination(for: Destino.self) { PantallaDestino(d: $0) }
            .toolbar(.hidden, for: .navigationBar)
        }
        .task { await red.cargar(); vivos.empezar() }
        .onDisappear { vivos.parar() }
        .task(id: filtro) { await dibujarLinea() }
        .task(id: nav.mapaParada) {
            guard let id = nav.mapaParada else { return }
            if red.paradas.isEmpty { await red.cargar() }
            if let p = red.paradas.first(where: { $0.id == id }) {
                withAnimation { camara = .camera(.init(centerCoordinate: p.coordenadas.cl, distance: 1200)) }
                hoja = p
            }
            nav.mapaParada = nil
        }
    }

    /// filtro de líneas como menú nativo de iOS (antes, fila de chips de Android)
    var filtroMenu: some View {
        Menu {
            Button { withAnimation { nav.mapaLinea = nil } } label: { Label("Todas las líneas", systemImage: filtro == nil ? "checkmark" : "bus") }
            ForEach(TipoLinea.allCases, id: \.self) { tipo in
                let ls = red.lineas.filter { $0.tipo == tipo }
                if !ls.isEmpty {
                    Section(tipo.rawValue) {
                        ForEach(ls) { l in
                            Button { withAnimation { nav.mapaLinea = l.id } } label: {
                                if filtro == l.id { Label("\(l.sinoptico) · \(l.nombre)", systemImage: "checkmark") } else { Text("\(l.sinoptico) · \(l.nombre)") }
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                if let l = lineaFiltro { Chapa(texto: l.sinoptico, estilo: l.estilo) } else { Image(systemName: "line.3.horizontal.decrease").font(.body.weight(.semibold)) }
                Text(lineaFiltro == nil ? "Todas las líneas" : "Solo esta línea").font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).frame(height: 44)
            .vidrio(Capsule())
            .foregroundStyle(Color.primary)
        }
        .accessibilityLabel("Filtrar líneas")
    }
    func dibujarLinea() async {
        guard let f = filtro else { rutas = []; return }
        let ts = await Trazados.shared.de(f)
        rutas = ts.map(\.coordenadas)
        let todas = rutas.flatMap { $0 }
        if !todas.isEmpty {
            let la = todas.map(\.latitude), lo = todas.map(\.longitude)
            let r = MKCoordinateRegion(center: .init(latitude: (la.min()! + la.max()!) / 2, longitude: (lo.min()! + lo.max()!) / 2),
                                       span: .init(latitudeDelta: (la.max()! - la.min()!) * 1.3, longitudeDelta: (lo.max()! - lo.min()!) * 1.3))
            withAnimation { camara = .region(r) }
        }
    }
}

struct IconoBus: View {
    let sinoptico: String
    let estilo: String?
    let rumbo: Double
    var conRumbo = true
    var pequeno = false          // con el mapa alejado: más pequeños para que no se monten unos encima de otros en el centro
    var body: some View {
        let d: CGFloat = pequeno ? 22 : 30
        ZStack {
            if conRumbo {
                Image(systemName: "triangle.fill").font(.system(size: pequeno ? 7 : 9)).foregroundStyle(Color(hex: estilo ?? "#607d8b"))
                    .offset(y: -(d / 2 + 4)).rotationEffect(.degrees(rumbo))
            }
            Text(sinoptico).font(.system(size: pequeno ? 9 : 11, weight: .bold)).foregroundStyle(Color.sobre(estilo))
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: d, height: d).background(Color(hex: estilo ?? "#607d8b"), in: Circle())
                .overlay(Circle().stroke(.white, lineWidth: pequeno ? 1.5 : 2))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
        .frame(width: 44, height: 44)
        .animation(.smooth(duration: 0.25), value: pequeno)
        .accessibilityLabel("Bus \(sinoptico)")
    }
}

/// Hoja de una parada en el mapa: sus tiempos y los atajos
struct HojaParada: View {
    let p: ParadaCorta
    let ir: (Destino) -> Void
    @EnvironmentObject var favs: Favoritas
    @EnvironmentObject var alertas: Alertas
    @State private var datos: Parada?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Button { ir(.parada(p.id)) } label: { Label("Abrir", systemImage: "list.bullet").frame(maxWidth: .infinity) }
                        Button { ir(.comoLlegar(p.id)) } label: { Label("Cómo llegar", systemImage: "figure.walk").frame(maxWidth: .infinity) }
                    }
                    .buttonStyle(.bordered).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
                Section {
                    if let d = datos {
                        let ls = (d.lineas ?? []).sorted { $0.min < $1.min }
                        ForEach(ls) { l in
                            Button { ir(.dondeVa(parada: p.id, linea: l.id)) } label: {
                                FilaLlegada(l: l, conAviso: alertas.activo(parada: d.id, linea: l.id) != nil).foregroundStyle(Color.primary)
                            }
                            .swipeActions(edge: .trailing) {
                                if let a = alertas.activo(parada: d.id, linea: l.id) {
                                    Button(role: .destructive) { alertas.quitar(a) } label: { Label("Cancelar aviso", systemImage: "bell.slash") }
                                } else if l.min > 1 { Button { alertas.pedir(parada: d, linea: l) } label: { Label("Avisarme", systemImage: "bell") }.tint(.orange) }
                            }
                        }
                        if ls.isEmpty { Text("Sin buses próximos").foregroundStyle(.secondary) }
                    } else { Cargando() }
                } footer: { if datos != nil { Text("Toca un bus para ver dónde va; desliza a la izquierda para que te avise") } }
            }
            .navigationTitle(p.nombre).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button { favs.alternar(p.id, nombre: p.nombre) } label: { Image(systemName: favs.tiene(p.id) ? "star.fill" : "star") }
                    .tint(favs.tiene(p.id) ? .yellow : nil)
            }
        }
        .task {
            while !Task.isCancelled {
                if let d = try? await API.get("paradas/\(p.id)", as: Parada.self) { withAnimation { datos = d } }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
}

extension BusVivo: Equatable { static func == (a: BusVivo, b: BusVivo) -> Bool { a.id == b.id } }
