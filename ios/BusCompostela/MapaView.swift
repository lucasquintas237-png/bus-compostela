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
    @State private var rutas: [[CLLocationCoordinate2D]] = []
    /// bus elegido: se queda solo en el mapa con su recorrido y sus próximas paradas; con la X vuelven todos
    @State private var selId: UUID?
    @State private var camaraAntes: MapCameraPosition?
    @Namespace private var mapa
    @EnvironmentObject var ubi: Ubicacion
    @State private var paradaDelBus: Int?      // parada tocada con un bus elegido (su índice en el recorrido): el tiempo de ESE bus
    var sel: BusVivo? { selId.flatMap { id in vivos.buses.first { $0.id == id } } }
    var visibles: [BusVivo] {
        if let id = selId { return vivos.buses.filter { $0.id == id } }
        return vivos.buses.filter { filtro == nil || $0.lineaId == filtro }
    }
    @Environment(\.accessibilityReduceMotion) var rmSistema

    var filtro: Int? { nav.mapaLinea }
    var lineaFiltro: Linea? { filtro.flatMap { red.linea(id: $0) } }

    /// paradas a la vista (solo con zoom suficiente, como mucho 250 para que el mapa vaya fluido)
    var paradasVisibles: [ParadaCorta] {
        guard selId == nil, ajustes.verParadas, let r = region, r.span.latitudeDelta < 0.03 else { return [] }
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
            Map(position: $camara, scope: mapa) {
                // el bus elegido: lo que ya recorrió en gris, lo que le queda en su color y sus próximas paradas
                if let b = sel, let t = b.trazado {
                    MapPolyline(coordinates: t.tramo(0, b.s)).stroke(Color.gray.opacity(0.4), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: t.tramo(b.s, t.len)).stroke(Color.black.opacity(Color.claro(b.estilo) ? 0.45 : 0.18), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: t.tramo(b.s, t.len)).stroke(b.color, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    ForEach(proximas(b)) { x in
                        Annotation(x.p.nombre, coordinate: x.p.coord, anchor: .center) {
                            Group {
                                if paradaDelBus == x.id {
                                    Image(systemName: "mappin.circle.fill").font(.system(size: 28)).foregroundStyle(.white, Color.stela)
                                        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                                } else {
                                    Circle().fill(.white).stroke(b.color, lineWidth: 3).frame(width: 12, height: 12)
                                }
                            }
                            .padding(8).contentShape(Rectangle())
                            .onTapGesture { withAnimation(.smooth) { paradaDelBus = x.id } }
                        }
                        .annotationTitles(paradaDelBus == x.id ? .visible : .hidden)
                    }
                }
                ForEach(selId == nil ? Array(rutas.indices) : [], id: \.self) { i in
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
                ForEach(visibles) { b in
                    Annotation(b.sinoptico, coordinate: b.coord, anchor: .center) {
                        IconoBus(sinoptico: b.sinoptico, estilo: b.estilo, rumbo: b.rumbo, conRumbo: b.trazado != nil,
                                 pequeno: selId == nil && (region?.span.latitudeDelta ?? 0.08) > 0.035)
                            .scaleEffect(selId == b.id ? 1.25 : 1)
                            .onTapGesture { seleccionar(b) }
                    }
                    .annotationTitles(.hidden)
                }
                UserAnnotation()
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll, showsTraffic: false))
            .mapControls { MapScaleView() }
            .onMapCameraChange(frequency: .onEnd) { region = $0.region }
            .overlay(alignment: .topLeading) { if selId == nil { filtroMenu.padding(.leading, 16).padding(.top, 8) } }
            // ubicación y brújula a la misma altura que el filtro (los del sistema iban más abajo y más pequeños)
            .overlay(alignment: .topTrailing) {
                VStack(spacing: 8) {
                    Button {
                        if ubi.coord == nil { ubi.pedir() }
                        withAnimation(.smooth) { camara = .userLocation(fallback: camara) }
                    } label: {
                        Image(systemName: camara.followsUserLocation ? "location.fill" : "location").font(.body.weight(.semibold))
                            .foregroundStyle(Color.accentColor).frame(width: 44, height: 44).vidrio(Circle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Mi ubicación")
                    MapCompass(scope: mapa)
                }
                .padding(.trailing, 16).padding(.top, 8)
            }
            .overlay(alignment: .bottom) {
                if let b = sel {
                    TarjetaBus(b: b, proximas: proximas(b), elegida: $paradaDelBus, cerrar: cerrar) { id in nav.rutas[.mapa, default: []].append(.parada(id)) }
                        .padding(.horizontal, 12).padding(.bottom, 8)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    HStack {
                        Label(visibles.count == 1 ? "1 bus en directo" : "\(visibles.count) buses en directo", systemImage: "dot.radiowaves.left.and.right")
                            .font(.footnote.weight(.semibold)).padding(.horizontal, 12).padding(.vertical, 8)
                            .vidrio(Capsule())
                        Spacer()
                    }
                    .padding()
                }
            }
            .animation(.smooth(duration: 0.3), value: selId)
            // si el bus elegido deja de enviar su GPS (acaba el servicio), vuelven todos
            .onChange(of: vivos.buses.map(\.id)) { _, ids in if let s = selId, !ids.contains(s) { cerrar() } }
            .sheet(item: $hoja) { p in
                HojaParada(p: p) { d in hoja = nil; nav.rutas[.mapa, default: []].append(d) }
                    .presentationDetents([.fraction(0.42), .large]).presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.42)))
            }
            .navigationDestination(for: Destino.self) { PantallaDestino(d: $0) }
            .toolbar(.hidden, for: .navigationBar)
        }
        .task {
            await red.cargar(); vivos.empezar()
            // captura de demostración: un bus elegido
            if Demo.pantalla == "mapabus" || Demo.pantalla == "mapabusparada" {
                for _ in 0..<20 {
                    try? await Task.sleep(for: .seconds(1))
                    let conRuta = vivos.buses.filter { $0.trazado != nil && proximas($0).count >= 4 }
                    if let b = conRuta.first(where: { $0.sinoptico == "L5" }) ?? conRuta.first {
                        seleccionar(b)
                        if Demo.pantalla == "mapabusparada" { paradaDelBus = proximas(b)[3].id }
                        break
                    }
                }
            }
        }
        .mapScope(mapa)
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
    // MARK: bus elegido

    func seleccionar(_ b: BusVivo) {
        hoja = nil
        paradaDelBus = nil
        if selId == nil { camaraAntes = camara }
        selId = b.id
        // encuadre: el bus y sus próximas paradas enteras, en la mitad de arriba (la de abajo la tapa la tarjeta)
        let cs = [b.coord] + proximas(b).prefix(10).map(\.p.coord)
        let la = cs.map(\.latitude), lo = cs.map(\.longitude)
        let alto = max(0.005, la.max()! - la.min()!), ancho = max(0.005, lo.max()! - lo.min()!)
        // en pantalla el mapa útil es ~0.5 del alto: se dobla el alto y se baja el centro para que todo quede arriba
        // (MapKit agranda la otra dimensión lo que haga falta para la forma de la pantalla)
        // pantalla de móvil: ancho/alto ≈ 0,46; en Santiago un grado de longitud mide 0,73 de uno de latitud
        let dLon = ancho * 1.4, dLat = max(alto * 1.35 * 2.1, dLon * 0.73 / 0.46)
        let centro = CLLocationCoordinate2D(latitude: (la.min()! + la.max()!) / 2 - dLat * 0.25, longitude: (lo.min()! + lo.max()!) / 2)
        withAnimation(.smooth(duration: 0.6)) { camara = .region(MKCoordinateRegion(center: centro, span: .init(latitudeDelta: dLat, longitudeDelta: dLon))) }
    }
    func cerrar() {
        paradaDelBus = nil
        selId = nil
        if let c = camaraAntes { withAnimation(.smooth(duration: 0.6)) { camara = c } }
        camaraAntes = nil
    }
    /// las paradas que le quedan al bus, con sus minutos: los del horario entre paradas,
    /// corregidos con el tiempo real de STELA para su próxima parada cuando lo hay
    func proximas(_ b: BusVivo) -> [ProximaParada] {
        guard let t = b.trazado, let ps = t.paradas else { return [] }
        let resto = ps.filter { $0.s > b.s + 15 }
        let ahora = t.minuto(en: b.s)
        var ajuste = 0.0
        if let e = b.eta, let pe = resto.first(where: { $0.id == e.parada }) {
            let real = Double(e.min) - Date().timeIntervalSince(e.t) / 60
            ajuste = real - (Double(pe.minuto) - ahora)
        }
        return resto.map { ProximaParada(p: $0, min: max(0, Int((Double($0.minuto) - ahora + ajuste).rounded()))) }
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

struct ProximaParada: Identifiable { let p: ParadaEnTrazado; let min: Int; var id: Int { p.i } }

/// Tarjeta del bus elegido en el mapa: hacia dónde va, su GPS y las paradas que le quedan con sus minutos
struct TarjetaBus: View {
    let b: BusVivo
    let proximas: [ProximaParada]
    @Binding var elegida: Int?
    let cerrar: () -> Void
    let abrir: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Chapa(texto: b.sinoptico, estilo: b.estilo, grande: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(proximas.last.map { "Hacia \(Texto.destino($0.p.nombre))" } ?? "Bus \(b.sinoptico)")
                        .font(.headline).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 5)) { _ in
                        Text(estado).font(.footnote).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button(action: cerrar) {
                    Image(systemName: "xmark").font(.system(size: 14, weight: .bold)).frame(width: 34, height: 34)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel("Cerrar y ver todos los buses")
            }
            if let k = elegida, let n = proximas.firstIndex(where: { $0.id == k }) {
                detalle(proximas[n], paradas: n + 1)
            } else if proximas.isEmpty {
                Text(b.trazado == nil ? "Aún no se sabe por qué recorrido va" : b.trazado?.paradas == nil ? "Cargando sus paradas…" : "Llegando al final del recorrido")
                    .font(.subheadline).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(proximas.prefix(12).enumerated()), id: \.element.id) { i, x in
                            Button { withAnimation(.smooth) { elegida = x.id } } label: { fila(x, i: i, ultima: i == min(proximas.count, 12) - 1) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 230)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(16)
        .vidrio(RoundedRectangle(cornerRadius: 28, style: .continuous))
    }

    var estado: String {
        let hace = max(0, Int(Date().timeIntervalSince(b.fixT)))
        let v = Int((b.raw.velocidad ?? 0).rounded())
        return (v >= 3 ? "\(v) km/h" : "Parado") + " · GPS hace " + (hace < 60 ? "\(hace) s" : "\(hace / 60) min")
    }

    /// la parada tocada: cuándo llega ESTE bus (no el próximo de la línea, que puede ser otro)
    func detalle(_ x: ProximaParada, paradas n: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Este \(b.sinoptico) llega a").font(.subheadline).foregroundStyle(.secondary)
                    Text(x.p.nombre).font(.title3.weight(.semibold)).lineLimit(2)
                    Text("Parada \(x.p.id) · a \(n) parada\(n == 1 ? "" : "s")" + (x.min > 0 ? " · a las \(Date().addingTimeInterval(Double(x.min) * 60).hora)" : ""))
                        .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer(minLength: 8)
                if x.min <= 0 {
                    Text("Ya").font(.system(size: 34, weight: .semibold, design: .rounded)).foregroundStyle(.green)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(x.min)").font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                            .contentTransition(.numericText(value: Double(x.min)))
                        Text("min").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .foregroundStyle(x.min <= 2 ? Color.green : Color.primary)
                }
            }
            HStack(spacing: 8) {
                Button { withAnimation(.smooth) { elegida = nil } } label: {
                    Label("Sus paradas", systemImage: "list.bullet").lineLimit(1).frame(maxWidth: .infinity)
                }
                Button { abrir(x.p.id) } label: {
                    Label("Ver la parada", systemImage: "signpost.right").lineLimit(1).frame(maxWidth: .infinity)
                }
                .accessibilityHint("Todos los buses que pasan por esta parada")
            }
            .buttonStyle(.bordered).controlSize(.large).font(.subheadline.weight(.medium))
        }
    }

    /// una parada como estación de una línea de metro: el trazo del color de la línea a la izquierda
    func fila(_ x: ProximaParada, i: Int, ultima: Bool) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(b.color).frame(width: 4)
                    .padding(.top, i == 0 ? 20 : 0).padding(.bottom, ultima ? 20 : 0)
                Circle().fill(i == 0 ? b.color : .white).stroke(b.color, lineWidth: 3).frame(width: 12, height: 12)
            }
            .frame(width: 16)
            Text(x.p.nombre).font(i == 0 ? .subheadline.weight(.semibold) : .subheadline).lineLimit(1)
            Spacer(minLength: 8)
            Text(Texto.min(x.min)).font(.subheadline.weight(i == 0 ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(x.min <= 2 ? Color.green : (i == 0 ? Color.primary : Color.secondary))
                .contentTransition(.numericText(value: Double(x.min)))
            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .frame(height: 40)
        .contentShape(Rectangle())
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
                        Button { ir(.parada(p.id)) } label: { Label("Ver la parada", systemImage: "signpost.right").lineLimit(1).frame(maxWidth: .infinity) }
                        Button { ir(.comoLlegar(p.id)) } label: { Label("Cómo llegar", systemImage: "figure.walk").lineLimit(1).frame(maxWidth: .infinity) }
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
            .tituloDoble(p.nombre, "Parada \(p.id)")
            .toolbar {
                Button { favs.alternar(p.id, nombre: p.nombre) } label: { Image(systemName: favs.tiene(p.id) ? "star.fill" : "star") }
                    .tint(favs.tiene(p.id) ? Color.stela : nil)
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
