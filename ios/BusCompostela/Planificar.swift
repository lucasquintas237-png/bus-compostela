import SwiftUI
import MapKit

// MARK: - Ir de A a B en bus: directas o con un transbordo, con el tiempo real de STELA

struct TrayectoRed: Codable, Hashable { let id: Int; let linea: Int; let sinoptico: String; let estilo: String; let nombre: String; let paradas: [[Int]] }

/// Un sitio de origen o destino (tu ubicación, una dirección, un lugar o una parada)
struct Lugar: Hashable, Codable {
    var nombre: String
    var detalle: String = ""
    var lat: Double
    var lon: Double
    var esUbicacion = false
    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

/// Un sitio de Santiago del buscador de direcciones de STELA (calles, plazas, hospitales…), vía /api/lugares
struct SitioSTELA: Decodable, Hashable {
    let nombre: String; let detalle: String; let lat: Double; let lon: Double
    var lugar: Lugar { Lugar(nombre: nombre, detalle: detalle.isEmpty ? "Santiago de Compostela" : detalle, lat: lat, lon: lon) }
    static func buscar(_ t: String) async -> [Lugar] {
        let t = t.trimmingCharacters(in: .whitespaces)
        guard t.count >= 3, Int(t) == nil else { return [] }
        return ((try? await API.get("lugares?q=\(API.q(t))", as: [SitioSTELA].self)) ?? []).map(\.lugar)
    }
}

enum Tramo: Hashable {
    case pie(desde: Lugar, hasta: Lugar, min: Int, metros: Int)
    case bus(tray: TrayectoRed, sube: ParadaCorta, baja: ParadaCorta, paradas: Int, viaje: Int, espera: Int?, pasaEn: Int?)
}

struct Opcion: Identifiable, Hashable {
    let id = UUID()
    var tramos: [Tramo]
    var salirEn: Int          // minutos hasta que tienes que salir
    var total: Int            // minutos de puerta a puerta desde ahora
    var conTiempoReal: Bool
    var buses: [TrayectoRed] { tramos.compactMap { if case .bus(let t, _, _, _, _, _, _) = $0 { return t } else { return nil } } }
    var andando: Int { tramos.reduce(0) { if case .pie(_, _, let m, _) = $1 { return $0 + m } else { return $0 } } }
    var llegada: Date { Date().addingTimeInterval(Double(total) * 60) }
    static func == (a: Opcion, b: Opcion) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }
}

enum Planificador {
    static let velocidad = 75.0      // metros por minuto andando
    static func metros(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        hypot((a.latitude - b.latitude) * M_LAT, (a.longitude - b.longitude) * M_LON)
    }
    /// minutos andando (en línea recta × 1,3, que es lo que suelen alargar las calles)
    static func andar(_ m: Double) -> Int { max(1, Int((m * 1.3 / velocidad).rounded(.up))) }

    private static var redCache: [TrayectoRed]?
    static func red() async throws -> [TrayectoRed] {
        if let r = redCache { return r }
        let r = try await API.get("red", as: [TrayectoRed].self)
        redCache = r
        return r
    }

    @MainActor static func planificar(desde o: Lugar, hasta d: Lugar) async throws -> [Opcion] {
        if Red.shared.paradas.isEmpty { await Red.shared.cargar() }
        let paradas = Dictionary(uniqueKeysWithValues: Red.shared.paradas.map { ($0.id, $0) })
        let red = try await red()
        let total = metros(o.coord, d.coord)
        if total < 350 {
            return [Opcion(tramos: [.pie(desde: o, hasta: d, min: andar(total), metros: Int(total))], salirEn: 0, total: andar(total), conTiempoReal: false)]
        }
        // paradas a las que se puede ir andando (las 14 más cercanas, como mucho a 800 m)
        func cerca(_ c: CLLocationCoordinate2D) -> [(ParadaCorta, Double)] {
            Red.shared.paradas.map { ($0, metros(c, $0.coordenadas.cl)) }.filter { $0.1 < 800 }.sorted { $0.1 < $1.1 }.prefix(14).map { $0 }
        }
        let O = Dictionary(cerca(o.coord).map { ($0.0.id, $0.1) }, uniquingKeysWith: { a, _ in a })
        let D = Dictionary(cerca(d.coord).map { ($0.0.id, $0.1) }, uniquingKeysWith: { a, _ in a })
        guard !O.isEmpty, !D.isEmpty else { throw Fallo.lejos }

        struct Cand { var coste: Double; var tramos: [Tramo]; var clave: String }
        var cands: [Cand] = []
        func viaje(_ t: TrayectoRed, _ i: Int, _ j: Int) -> Int { max(j - i, t.paradas[j][1] - t.paradas[i][1]) }
        func lugar(_ p: ParadaCorta) -> Lugar { Lugar(nombre: p.nombre, detalle: "Parada \(p.id)", lat: p.coordenadas.latitud, lon: p.coordenadas.longitud) }

        // 1) directas
        for t in red {
            let ids = t.paradas.map { $0[0] }
            for (i, so) in ids.enumerated() where O[so] != nil {
                for j in (i + 1)..<ids.count where D[ids[j]] != nil {
                    guard let po = paradas[so], let pd = paradas[ids[j]] else { continue }
                    let a1 = andar(O[so]!), a2 = andar(D[ids[j]]!), v = viaje(t, i, j)
                    cands.append(Cand(coste: Double(a1 + v + a2) + 5, tramos: [
                        .pie(desde: o, hasta: lugar(po), min: a1, metros: Int(O[so]!)),
                        .bus(tray: t, sube: po, baja: pd, paradas: j - i, viaje: v, espera: nil, pasaEn: nil),
                        .pie(desde: lugar(pd), hasta: d, min: a2, metros: Int(D[ids[j]]!))], clave: "\(t.linea)"))
                }
            }
        }
        // 2) con un transbordo (misma parada o a menos de 150 m andando)
        var llegan: [Int: [(TrayectoRed, Int)]] = [:]       // parada → trayectos que desde ella llegan a tu destino
        for t in red {
            let ids = t.paradas.map { $0[0] }
            guard let ultima = ids.lastIndex(where: { D[$0] != nil }) else { continue }
            for k in 0..<ultima { llegan[ids[k], default: []].append((t, k)) }
        }
        let cercanas: (Int) -> [Int] = { id in
            guard let p = paradas[id] else { return [id] }
            return [id] + Red.shared.paradas.filter { $0.id != id && metros($0.coordenadas.cl, p.coordenadas.cl) < 150 }.map(\.id)
        }
        var vecinos: [Int: [Int]] = [:]
        for t1 in red {
            let ids1 = t1.paradas.map { $0[0] }
            for (i, so) in ids1.enumerated() where O[so] != nil {
                for x in (i + 1)..<ids1.count {
                    let px = ids1[x]
                    let vs = vecinos[px] ?? cercanas(px); vecinos[px] = vs
                    for y in vs {
                        for (t2, k) in llegan[y] ?? [] where t2.linea != t1.linea {
                            let ids2 = t2.paradas.map { $0[0] }
                            guard let j = ids2.indices.last(where: { $0 > k && D[ids2[$0]] != nil }),
                                  let po = paradas[so], let pxp = paradas[px], let pyp = paradas[y], let pd = paradas[ids2[j]] else { continue }
                            let a1 = andar(O[so]!), a2 = andar(D[ids2[j]]!), v1 = viaje(t1, i, x), v2 = viaje(t2, k, j)
                            let mt = y == px ? 0 : andar(metros(pxp.coordenadas.cl, pyp.coordenadas.cl))
                            var tr: [Tramo] = [.pie(desde: o, hasta: lugar(po), min: a1, metros: Int(O[so]!)),
                                               .bus(tray: t1, sube: po, baja: pxp, paradas: x - i, viaje: v1, espera: nil, pasaEn: nil)]
                            if mt > 0 { tr.append(.pie(desde: lugar(pxp), hasta: lugar(pyp), min: mt, metros: Int(metros(pxp.coordenadas.cl, pyp.coordenadas.cl)))) }
                            tr += [.bus(tray: t2, sube: pyp, baja: pd, paradas: j - k, viaje: v2, espera: nil, pasaEn: nil),
                                   .pie(desde: lugar(pd), hasta: d, min: a2, metros: Int(D[ids2[j]]!))]
                            cands.append(Cand(coste: Double(a1 + v1 + mt + v2 + a2) + 12, tramos: tr, clave: "\(t1.linea)-\(t2.linea)"))
                        }
                    }
                }
            }
        }
        // la mejor de cada combinación de líneas; las directas primero si no son mucho peores
        var mejor: [String: Cand] = [:]
        for c in cands where (mejor[c.clave]?.coste ?? .infinity) > c.coste { mejor[c.clave] = c }
        var elegidas = mejor.values.sorted { $0.coste < $1.coste }
        if let b = elegidas.first?.coste { elegidas = elegidas.filter { $0.coste <= b * 1.8 + 10 } }
        // 3) tiempo real de STELA para las mejores: el primer bus al que te da tiempo a llegar andando
        var out: [Opcion] = []
        for c in elegidas.prefix(8) { if let op = await conTiempoReal(c.tramos) { out.append(op) } }
        // si se canceló a medias (cambió el sitio o la ubicación), las consultas fallaron: no es que no haya buses
        try Task.checkCancellation()
        NSLog("[planificar] candidatos=%d elegidas=%d con bus=%d", cands.count, elegidas.count, out.count)
        out.sort { ($0.total, $0.buses.count) < ($1.total, $1.buses.count) }
        // fuera las que no aportan nada: otra llega igual o antes con menos buses (p. ej. "L1" y "L1 + L5" a la misma hora)
        var utiles: [Opcion] = []
        for op in out where !utiles.contains(where: { $0.total <= op.total && $0.buses.count < op.buses.count }) { utiles.append(op) }
        out = utiles
        if total < 1500 { out.append(Opcion(tramos: [.pie(desde: o, hasta: d, min: andar(total), metros: Int(total))], salirEn: 0, total: andar(total), conTiempoReal: false)) }
        return Array(out.prefix(6))
    }

    /// tiempo real de STELA: en cada parada, el primer bus al que te da tiempo a llegar
    static func conTiempoReal(_ tramos: [Tramo]) async -> Opcion? {
        var t = 0, real = true, primeraEspera: Int?
        var out: [Tramo] = []
        for tr in tramos {
            switch tr {
            case .pie(_, _, let m, _):
                t += m; out.append(tr)
            case .bus(let tray, let sube, let baja, let n, let v, _, _):
                var pasa: Int?
                if let p = try? await API.get("lineas/\(tray.linea)/parada/\(sube.id)", as: Parada.self),
                   let l = p.lineas?.first(where: { $0.id == tray.linea }) {
                    pasa = ([l.min] + (l.siguientes ?? [])).sorted().first { $0 >= t }
                }
                if pasa == nil {
                    // sin tiempo real (de noche, o líneas que STELA no da): el horario oficial de esa parada;
                    // si ya no pasa ninguno en dos horas, esta opción no vale
                    real = false
                    if let h = try? await API.get("horarios/\(sube.id)", as: HorarioParada.self),
                       let l = h.lineas.first(where: { $0.id == tray.linea }) {
                        pasa = l.pasos.map(\.min).first { $0 >= t }
                    }
                    guard let p = pasa, p <= t + 120 else { return nil }
                }
                let espera = max(0, (pasa ?? t) - t)
                if primeraEspera == nil { primeraEspera = espera }
                t += espera + v
                out.append(.bus(tray: tray, sube: sube, baja: baja, paradas: n, viaje: v, espera: espera, pasaEn: pasa))
            }
        }
        // "sal en X min": lo que te sobra antes de que pase el primer bus
        return Opcion(tramos: out, salirEn: primeraEspera ?? 0, total: t, conTiempoReal: real)
    }
    enum Fallo: LocalizedError {
        case lejos
        var errorDescription: String? { "No hay paradas de STELA andando desde uno de los dos sitios" }
    }
}

// MARK: - Pantalla principal

struct PlanificarView: View {
    var destinoInicial: Lugar?
    @EnvironmentObject var ubi: Ubicacion
    @State private var origen: Lugar?
    @State private var destino: Lugar?
    @State private var eligiendo: Int?          // 0 = origen, 1 = destino
    @State private var opciones: [Opcion]?
    @State private var error: String?
    @State private var cargando = false
    @AppStorage("destinosRecientes") private var recientesData = Data()
    var recientes: [Lugar] { (try? JSONDecoder().decode([Lugar].self, from: recientesData)) ?? [] }

    var origenEfectivo: Lugar? {
        origen ?? ubi.coord.map { Lugar(nombre: "Mi ubicación", lat: $0.latitude, lon: $0.longitude, esUbicacion: true) }
    }

    var body: some View {
        List {
            Section {
                campo(icono: "circle.circle.fill", color: .blue, texto: origenEfectivo?.nombre ?? "Desde…", tenue: origenEfectivo == nil) { eligiendo = 0 }
                    .overlay(alignment: .trailing) {
                        if origen != nil || destino != nil {
                            Button { withAnimation { (origen, destino) = (destino, origen ?? origenEfectivo) } } label: {
                                Image(systemName: "arrow.up.arrow.down").font(.body.weight(.semibold)).frame(width: 36, height: 36)
                                    .background(Color(.tertiarySystemFill), in: Circle())
                            }
                            .buttonStyle(.plain).foregroundStyle(Color.accentColor).accessibilityLabel("Intercambiar")
                        }
                    }
                campo(icono: "mappin.circle.fill", color: .stela, texto: destino?.nombre ?? "¿A dónde vas?", tenue: destino == nil) { eligiendo = 1 }
            }
            if destino == nil && !MisSitios.shared.guardados.isEmpty {
                Section("Tus sitios") { FilasMisSitios { destino = $0 } }
            }
            if destino == nil && !recientes.isEmpty {
                Section("Recientes") {
                    ForEach(recientes, id: \.self) { l in
                        Button { destino = l } label: {
                            Label { VStack(alignment: .leading) { Text(l.nombre).foregroundStyle(Color.primary); if !l.detalle.isEmpty { Text(l.detalle).font(.caption).foregroundStyle(Color.secondary) } } }
                                  icon: { Image(systemName: "clock.arrow.circlepath") }
                        }
                    }
                }
            }
            if cargando { Section { HStack { ProgressView(); Text("Buscando la mejor forma de ir…").foregroundStyle(Color.secondary) } } }
            else if let error { Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(Color.secondary) } }
            else if let opciones {
                Section {
                    ForEach(opciones) { op in NavigationLink(value: Destino.opcion(op, origenEfectivo!, destino!)) { FilaOpcion(op: op) } }
                } header: { Text("Opciones") } footer: {
                    Text("Tiempos de espera con el tiempo real de STELA; el viaje en bus, según su horario. A pie, unos 4,5 km/h")
                }
            }
        }
        .navigationTitle("Cómo ir")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(get: { eligiendo.map { CampoLugar(id: $0) } }, set: { eligiendo = $0?.id })) { c in
            ElegirLugar(titulo: c.id == 0 ? "Desde" : "Hasta", conUbicacion: true) { l in
                if c.id == 0 { origen = l.esUbicacion ? nil : l } else { destino = l; guardarReciente(l) }
                eligiendo = nil
            }
        }
        .onAppear { if destino == nil, let d = destinoInicial { destino = d } ; if ubi.coord == nil { ubi.pedir() } }
        // se recalcula si cambian los sitios, no por cada pequeño movimiento del GPS (unos 100 m)
        .task(id: "\(Int((origenEfectivo?.lat ?? 0) * 1000)),\(Int((origenEfectivo?.lon ?? 0) * 1000))→\(destino?.lat ?? 0),\(destino?.lon ?? 0)") { await buscar() }
        .refreshable { await buscar() }
    }

    struct CampoLugar: Identifiable { let id: Int }

    func campo(icono: String, color: Color, texto: String, tenue: Bool, accion: @escaping () -> Void) -> some View {
        Button(action: accion) {
            HStack(spacing: 12) {
                Image(systemName: icono).foregroundStyle(color).font(.title3)
                Text(texto).foregroundStyle(tenue ? Color.secondary : Color.primary).lineLimit(1)
                Spacer()
            }
        }
    }

    func buscar() async {
        guard let o = origenEfectivo, let d = destino else { opciones = nil; return }
        cargando = true; error = nil
        defer { cargando = false }
        for intento in 0..<2 {
            do {
                let r = try await Planificador.planificar(desde: o, hasta: d)
                if Task.isCancelled { return }
                opciones = r
                if r.isEmpty { error = "No hay ninguna combinación de buses entre estos dos sitios" }
                return
            } catch is CancellationError {
                return                       // se relanzó con otros sitios: sin mensaje de error
            } catch {
                if Task.isCancelled { return }
                if intento == 0 { try? await Task.sleep(for: .seconds(1.5)); continue }
                self.error = error.localizedDescription; opciones = nil
            }
        }
    }
    func guardarReciente(_ l: Lugar) {
        var r = recientes.filter { $0.nombre != l.nombre }
        r.insert(l, at: 0)
        recientesData = (try? JSONEncoder().encode(Array(r.prefix(6)))) ?? Data()
    }
}

/// Una opción, como en Apple Maps: salida y llegada en grande, y una barra con cada tramo
/// (a pie en gris, en bus del color de la línea) de ancho proporcional a su tiempo
struct FilaOpcion: View {
    let op: Opcion
    var salida: Date { Date().addingTimeInterval(Double(max(0, op.salirEn)) * 60) }

    struct Seg: Identifiable { let id: Int; let min: Int; let bus: TrayectoRed? }
    var segs: [Seg] {
        var out: [Seg] = []
        for (i, t) in op.tramos.enumerated() {
            switch t {
            case .pie(_, _, let m, _): out.append(Seg(id: i, min: m, bus: nil))
            case .bus(let tray, _, _, _, let v, let e, _): out.append(Seg(id: i, min: v + (e ?? 0), bus: tray))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(salida.hora) – \(op.llegada.hora)")
                    .font(.headline).monospacedDigit()
                Spacer()
                Text("\(op.total) min").font(.headline).monospacedDigit()
            }
            GeometryReader { g in
                // a pie siempre 32 de ancho (así todas las opciones empiezan y acaban igual); los buses se reparten el resto
                let pie: CGFloat = 32, nPie = CGFloat(segs.filter { $0.bus == nil }.count)
                let totalBus = max(1, segs.reduce(0) { $0 + ($1.bus == nil ? 0 : $1.min) })
                let libre = g.size.width - CGFloat(max(0, segs.count - 1)) * 3 - nPie * pie
                HStack(spacing: 3) {
                    ForEach(segs) { s in
                        let w = s.bus == nil ? (segs.count == 1 ? g.size.width : pie) : max(40, libre * CGFloat(s.min) / CGFloat(totalBus))
                        if let b = s.bus {
                            Text(b.sinoptico).font(.caption.weight(.bold)).foregroundStyle(Color.sobre(b.estilo)).lineLimit(1).minimumScaleFactor(0.7)
                                .frame(width: w, height: 24).background(Color(hex: b.estilo), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else {
                            Image(systemName: "figure.walk").font(.caption2).foregroundStyle(Color.secondary)
                                .frame(width: w, height: 24).background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                    }
                }
            }
            .frame(height: 24)
            HStack(spacing: 4) {
                if op.buses.isEmpty { Text("Mejor andando") }
                else if op.salirEn <= 0 { Text("Sal ya").foregroundStyle(.orange).fontWeight(.semibold) }
                else { Text("Sal en \(op.salirEn) min") }
                Text("· \(op.andando) min a pie")
                if op.buses.count > 1 { Text("· 1 transbordo") }
                Spacer()
                if !op.conTiempoReal && !op.buses.isEmpty { Label("Horario", systemImage: "clock").labelStyle(.iconOnly).foregroundStyle(.tertiary).accessibilityLabel("Sin tiempo real, según horario") }
            }
            .font(.subheadline).foregroundStyle(Color.secondary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
// MARK: - Detalle de una opción: mapa y pasos

struct OpcionView: View {
    let op: Opcion
    let origen: Lugar
    let destino: Lugar
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var alertas: Alertas
    @State private var lineasBus: [Int: [CLLocationCoordinate2D]] = [:]
    @State private var lineasPie: [Int: [CLLocationCoordinate2D]] = [:]
    @State private var camara: MapCameraPosition = .automatic

    var body: some View {
        List {
            Section {
                Map(position: $camara) {
                    ForEach(Array(op.tramos.enumerated()), id: \.offset) { i, t in
                        switch t {
                        case .pie(let a, let b, _, _):
                            MapPolyline(coordinates: lineasPie[i] ?? [a.coord, b.coord]).stroke(.gray, style: StrokeStyle(lineWidth: 4, lineCap: .round, dash: [1, 8]))
                        case .bus(let tray, let s, let b, _, _, _, _):
                            MapPolyline(coordinates: lineasBus[i] ?? [s.coordenadas.cl, b.coordenadas.cl]).stroke(Color.black.opacity(Color.claro(tray.estilo) ? 0.45 : 0.18), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                            MapPolyline(coordinates: lineasBus[i] ?? [s.coordenadas.cl, b.coordenadas.cl]).stroke(Color(hex: tray.estilo), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                            Annotation(s.nombre, coordinate: s.coordenadas.cl) { Chapa(texto: tray.sinoptico, estilo: tray.estilo) }
                        }
                    }
                    Marker(origen.nombre, systemImage: "circle.fill", coordinate: origen.coord).tint(.blue)
                    Marker(destino.nombre, systemImage: "mappin", coordinate: destino.coord).tint(Color.stela)
                }
                .frame(height: 260)
                .listRowInsets(EdgeInsets())
            }
            Section {
                HStack {
                    VStack(alignment: .leading) {
                        Text("\(op.total) min").font(.title2.weight(.bold)).monospacedDigit()
                        Text("Llegas a las \(op.llegada.hora) · \(op.andando) min andando").font(.subheadline).foregroundStyle(Color.secondary)
                    }
                    Spacer()
                    if !op.buses.isEmpty { Text(op.salirEn <= 0 ? "Sal ya" : "Sal en \(op.salirEn) min").font(.headline).foregroundStyle(op.salirEn <= 2 ? .orange : .primary) }
                }
            }
            Section("Pasos") {
                ForEach(Array(op.tramos.enumerated()), id: \.offset) { i, t in paso(t, ultimo: i == op.tramos.count - 1) }
                Label { Text("Llegas a \(destino.nombre)") } icon: { Image(systemName: "flag.checkered").foregroundStyle(Color.stela) }
            }
            if case .bus(let tray, let s, _, _, _, _, _)? = op.tramos.first(where: { if case .bus = $0 { return true } else { return false } }) {
                Section {
                    Button { Task { await avisar(tray, s) } } label: { Label("Avisarme cuando llegue el \(tray.sinoptico)", systemImage: "bell") }
                    Button { nav.ir(.dondeVa(parada: s.id, linea: tray.linea)) } label: { Label("Ver dónde va el \(tray.sinoptico)", systemImage: "location.viewfinder") }
                    Button { abrirEnMapas() } label: { Label("Ruta a pie en Mapas", systemImage: "arrow.up.forward.app") }
                }
            }
        }
        .navigationTitle(destino.nombre)
        .navigationBarTitleDisplayMode(.inline)
        .task { await dibujar() }
    }

    @ViewBuilder func paso(_ t: Tramo, ultimo: Bool) -> some View {
        switch t {
        case .pie(_, let b, let m, let metros):
            Label { VStack(alignment: .leading) { Text("Anda \(m) min hasta \(b.nombre)"); Text(Texto.distancia(Double(metros))).font(.caption).foregroundStyle(Color.secondary) } }
                  icon: { Image(systemName: "figure.walk").foregroundStyle(Color.secondary) }
        case .bus(let tray, let s, let b, let n, let v, let espera, let pasa):
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Coge el \(tray.sinoptico) en \(s.nombre)").fontWeight(.semibold)
                    Text("Hacia \(tray.nombre.components(separatedBy: " - ").last ?? tray.nombre)").font(.caption).foregroundStyle(Color.secondary)
                    if let pasa { Text(pasa <= 0 ? "Está llegando" : "Pasa en \(pasa) min" + ((espera ?? 0) > 0 ? " · esperas \(espera!) min" : "")).font(.caption).foregroundStyle(pasa <= 2 ? .green : .secondary) }
                    else { Text("Sin tiempo real ahora mismo").font(.caption).foregroundStyle(.orange) }
                    Text("Bájate en \(b.nombre) · \(n) parada\(n == 1 ? "" : "s"), unos \(v) min").font(.caption).foregroundStyle(Color.secondary)
                }
            } icon: { Chapa(texto: tray.sinoptico, estilo: tray.estilo).scaleEffect(0.8) }
        }
    }

    func dibujar() async {
        // tramos en bus por su calle (el trazado de STELA entre las dos paradas); a pie, la ruta de Apple Maps
        for (i, t) in op.tramos.enumerated() {
            switch t {
            case .bus(let tray, let s, let b, _, _, _, _):
                let tz = await Trazados.shared.de(tray.linea)
                if let z = tz.first(where: { $0.id == tray.id }), let ps = z.paradas,
                   let a = ps.first(where: { $0.id == s.id }), let c = ps.first(where: { $0.id == b.id && $0.i > a.i }) {
                    lineasBus[i] = z.tramo(a.s, c.s)
                }
            case .pie(let a, let b, _, _):
                let r = MKDirections.Request()
                r.source = MKMapItem(placemark: MKPlacemark(coordinate: a.coord))
                r.destination = MKMapItem(placemark: MKPlacemark(coordinate: b.coord))
                r.transportType = .walking
                if let ruta = try? await MKDirections(request: r).calculate().routes.first {
                    var cs = [CLLocationCoordinate2D](repeating: .init(), count: ruta.polyline.pointCount)
                    ruta.polyline.getCoordinates(&cs, range: NSRange(location: 0, length: cs.count))
                    lineasPie[i] = cs
                }
            }
        }
        let todos = (lineasBus.values.flatMap { $0 } + lineasPie.values.flatMap { $0 } + [origen.coord, destino.coord])
        camara = .rect(rectDe(todos))
    }
    func avisar(_ tray: TrayectoRed, _ s: ParadaCorta) async {
        guard let p = try? await API.get("lineas/\(tray.linea)/parada/\(s.id)", as: Parada.self),
              let l = p.lineas?.first(where: { $0.id == tray.linea }) else { return }
        alertas.pedir(parada: p, linea: l)
    }
    func abrirEnMapas() {
        guard case .bus(_, let s, _, _, _, _, _)? = op.tramos.first(where: { if case .bus = $0 { return true } else { return false } }) else { return }
        let i = MKMapItem(placemark: MKPlacemark(coordinate: s.coordenadas.cl)); i.name = s.nombre
        i.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

// MARK: - Elegir un sitio: búsqueda de Apple Maps (direcciones y lugares) y paradas de STELA

@MainActor final class Autocompletar: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published var resultados: [MKLocalSearchCompletion] = []
    private let c = MKLocalSearchCompleter()
    override init() {
        super.init()
        c.delegate = self
        c.resultTypes = [.address, .pointOfInterest]
        c.region = MKCoordinateRegion(center: .init(latitude: 42.8782, longitude: -8.5448), latitudinalMeters: 25000, longitudinalMeters: 25000)
    }
    func buscar(_ t: String) { if t.count < 2 { resultados = [] } else { c.queryFragment = t } }
    nonisolated func completerDidUpdateResults(_ c: MKLocalSearchCompleter) {
        let r = c.results
        Task { @MainActor in self.resultados = Array(r.prefix(8)) }
    }
    nonisolated func completer(_ c: MKLocalSearchCompleter, didFailWithError e: Error) {}
}

struct ElegirLugar: View {
    let titulo: String
    var conUbicacion = false
    let elegido: (Lugar) -> Void
    @EnvironmentObject var ubi: Ubicacion
    @EnvironmentObject var red: Red
    @Environment(\.dismiss) var cerrar
    @StateObject private var auto = Autocompletar()
    @State private var texto = ""
    @State private var sitios: [Lugar] = []
    /// las sugerencias de Apple que no repiten un sitio de STELA
    var otros: [MKLocalSearchCompletion] {
        let ya = Set(sitios.map { $0.nombre.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) })
        return auto.resultados.filter { !ya.contains($0.title.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)) }
    }

    var paradas: [ParadaCorta] {
        let t = texto.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        guard t.count >= 2 else { return [] }
        let ps = t.split(separator: " ").map(String.init)
        return Array(red.paradas.filter { p in let n = p.nombre.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil); return ps.allSatisfy { n.contains($0) } || String(p.id) == t }.prefix(5))
    }

    var body: some View {
        NavigationStack {
            List {
                if conUbicacion, let c = ubi.coord, texto.isEmpty {
                    Button { elegido(Lugar(nombre: "Mi ubicación", lat: c.latitude, lon: c.longitude, esUbicacion: true)) } label: {
                        Label("Mi ubicación", systemImage: "location.fill")
                    }
                }
                if texto.isEmpty && !MisSitios.shared.guardados.isEmpty && !titulo.hasPrefix("Casa") && !titulo.hasPrefix("Trabajo") {
                    Section("Tus sitios") { FilasMisSitios { elegido($0) } }
                }
                if !sitios.isEmpty {
                    Section("Sitios de Santiago") {
                        ForEach(sitios, id: \.self) { l in
                            Button { elegido(l) } label: {
                                Label { VStack(alignment: .leading) { Text(l.nombre).foregroundStyle(Color.primary); Text(l.detalle).font(.caption).foregroundStyle(Color.secondary) } }
                                      icon: { Image(systemName: "mappin.circle.fill").foregroundStyle(Color.stela) }
                            }
                        }
                    }
                }
                if !paradas.isEmpty {
                    Section("Paradas") {
                        ForEach(paradas) { p in
                            Button { elegido(Lugar(nombre: p.nombre, detalle: "Parada \(p.id)", lat: p.coordenadas.latitud, lon: p.coordenadas.longitud)) } label: { FilaParada(p: p).foregroundStyle(Color.primary) }
                        }
                    }
                }
                if !otros.isEmpty {
                    Section(sitios.isEmpty ? "Lugares y direcciones" : "Más lugares") {
                        ForEach(otros, id: \.self) { r in
                            Button { Task { await elegir(r) } } label: {
                                VStack(alignment: .leading) { Text(r.title).foregroundStyle(Color.primary); if !r.subtitle.isEmpty { Text(r.subtitle).font(.caption).foregroundStyle(Color.secondary) } }
                            }
                        }
                    }
                }
            }
            .searchable(text: $texto, placement: .navigationBarDrawer(displayMode: .always), prompt: "Dirección, lugar o parada")
            .onChange(of: texto) { _, t in auto.buscar(t) }
            .task(id: texto) {
                try? await Task.sleep(for: .milliseconds(250))
                if Task.isCancelled { return }
                let r = await SitioSTELA.buscar(texto)
                if !Task.isCancelled { sitios = r }
            }
            .navigationTitle(titulo).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { cerrar() } } }
        }
    }
    func elegir(_ r: MKLocalSearchCompletion) async {
        guard let item = try? await MKLocalSearch(request: .init(completion: r)).start().mapItems.first else { return }
        let c = item.placemark.coordinate
        elegido(Lugar(nombre: r.title, detalle: r.subtitle, lat: c.latitude, lon: c.longitude))
    }
}
