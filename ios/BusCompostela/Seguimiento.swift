import SwiftUI
import MapKit

// MARK: - Ver dónde va: el bus que viene a tu parada, con su GPS real

struct Siguiente: Hashable { let p: ParadaEnTrazado; let min: Int }

struct Localizado {
    var parada: Parada
    var eta: Int?
    var linea: Llegada?
    var trazado: Trazado?
    var busS = 0.0, paradaS = 0.0
    var fixT = Date()
    var velocidad = 0.0
    var enCabecera = false
    var otraVuelta = false       // el bus aún está acabando un recorrido que no pasa por tu parada
    var acabaDePasar = false     // la línea ya no sale en la parada porque su bus acaba de pasar
    var siguientes: [Siguiente] = []
    var escapado: (t: Trazado, s: Double, fixT: Date)?   // el bus que acaba de pasar por tu parada, para alcanzarlo más adelante
}

enum Localizar {
    /// De los buses de la línea, el que va por delante de tu parada y cuyos minutos de horario cuadran mejor con los de STELA
    static func bus(parada: Int, linea: Int) async throws -> Localizado {
        // los mismos datos que la pantalla de la parada (antes otra consulta con su propia caché: a veces ya no traía la línea)
        var p0 = try await API.get("paradas/\(parada)", as: Parada.self)
        if p0.lineas?.contains(where: { $0.id == linea }) != true {
            // STELA a veces quita una línea un momento de la lista: se vuelve a preguntar antes de decir nada
            try? await Task.sleep(for: .seconds(3))
            if let p = try? await API.get("paradas/\(parada)", as: Parada.self) { p0 = p }
        }
        var r = Localizado(parada: p0)
        guard let l0 = p0.lineas?.first(where: { $0.id == linea }) else {
            // ¿acaba de pasar? (un bus de la línea a menos de 300 m de la parada)
            let vs = (try? await API.get("vehiculos", as: [Vehiculo].self)) ?? []
            let c = p0.coordenadas.cl
            r.acabaDePasar = vs.contains { $0.lineaId == linea && hypot(($0.lat - c.latitude) * M_LAT, ($0.lon - c.longitude) * M_LON) < 300 }
            r.escapado = await Alcanzar.escapado(parada: parada, linea: linea, vehiculos: vs)
            return r
        }
        r.linea = l0; r.eta = l0.min
        let eta = l0.min
        let trazados = await Trazados.shared.de(linea)
        let vs = ((try? await API.get("vehiculos", as: [Vehiculo].self)) ?? []).filter { $0.lineaId == linea }
        var best: (score: Double, t: Trazado, me: ParadaEnTrazado, v: Vehiculo, s: Double, cab: Bool)?
        for t in trazados {
            guard let ps = t.paradas else { continue }
            let mias = ps.filter { $0.id == parada }
            if mias.isEmpty { continue }
            for v in vs {
                guard let pv = t.encajar(.init(latitude: v.lat, longitude: v.lon), rumbo: v.rumbo ?? 0, enMarcha: (v.velocidad ?? 0) >= 5, esperado: nil),
                      let me = mias.first(where: { $0.s >= pv.s - 40 }) else { continue }
                var est = max(0, Double(me.minuto) - t.minuto(en: pv.s)), cab = false
                if me.s - pv.s < 120 {
                    // está en tu parada: solo vale si es la cabecera (espera para salir)
                    if me.i == 0 && eta > 1 { cab = true; est = Double(eta) } else if eta > 2 { continue }
                }
                let score = abs(est - Double(eta)) + pv.d / 100
                if best == nil || score < best!.score { best = (score, t, me, v, pv.s, cab) }
            }
        }
        guard let b = best, b.score <= max(6, Double(eta) * 0.6) else {
            // ¿está terminando otra vuelta? (va por un recorrido sin tu parada, o ya la pasó, y al acabarlo empieza otro que sí pasa)
            let conParada = trazados.compactMap { t -> (Trazado, ParadaEnTrazado)? in
                guard let me = t.paradas?.first(where: { $0.id == parada }) else { return nil }
                return (t, me)
            }
            var otra: (score: Double, t: Trazado, v: Vehiculo, s: Double)?
            for t in trazados where t.paradas?.isEmpty == false {
                let fin = t.punto(t.len).c, finMin = Double(t.paradas!.last!.minuto)
                let siguientes = conParada.filter { x in
                    let ini = x.0.punto(0).c
                    return hypot((ini.latitude - fin.latitude) * M_LAT, (ini.longitude - fin.longitude) * M_LON) < 400
                }
                if siguientes.isEmpty { continue }
                for v in vs {
                    guard let pv = t.encajar(.init(latitude: v.lat, longitude: v.lon), rumbo: v.rumbo ?? 0, enMarcha: (v.velocidad ?? 0) >= 5, esperado: nil) else { continue }
                    let resto = max(0, finMin - t.minuto(en: pv.s))
                    for x in siguientes {
                        let score = abs(resto + Double(x.1.minuto) + 1 - Double(eta)) + pv.d / 100
                        if otra == nil || score < otra!.score { otra = (score, t, v, pv.s) }
                    }
                }
            }
            guard let o = otra, eta <= 45, o.score <= max(6, Double(eta) * 0.4) else { return r }
            r.trazado = o.t; r.busS = o.s; r.paradaS = o.t.len; r.otraVuelta = true
            r.fixT = min(Date(), Date(timeIntervalSince1970: (o.v.t ?? Date().timeIntervalSince1970 * 1000) / 1000))
            r.velocidad = max(0, (o.v.velocidad ?? 0) / 3.6)
            return r
        }
        r.trazado = b.t; r.busS = b.s; r.paradaS = b.me.s; r.enCabecera = b.cab
        r.fixT = min(Date(), Date(timeIntervalSince1970: (b.v.t ?? Date().timeIntervalSince1970 * 1000) / 1000))
        r.velocidad = b.cab ? 0 : max(0, (b.v.velocidad ?? 0) / 3.6)
        r.siguientes = (b.t.paradas ?? []).filter { $0.i < b.me.i && $0.s > b.s + 15 && $0.id != parada }
            .map { Siguiente(p: $0, min: max(0, eta - (b.me.minuto - $0.minuto))) }
        return r
    }
}

struct DondeVaView: View {
    let paradaId: Int
    let lineaId: Int
    @EnvironmentObject var alertas: Alertas
    @State private var loc: Localizado?
    @State private var error: String?

    var body: some View {
        VStack(spacing: 0) {
            // el mapa lleva su propia animación del bus: así la lista no se repinta cada medio segundo
            MapaSeguimiento(loc: loc)
                .tarjetaMapa()
            List {
                if let l = loc {
                    Section {
                        // el bus en 3D mirando hacia donde va de verdad (rumbo de la calle en su posición); se gira con el dedo
                        if let t = l.trazado, l.linea != nil {
                            let r = t.punto(l.busS).rumbo
                            VStack(alignment: .leading, spacing: 8) {
                                BusGiro(rumbo: r)
                                Text("Va hacia \(BusGiro.haciaDonde(r)) · desliza para girarlo").font(.caption).foregroundStyle(Color.secondary)
                            }
                            .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 10, trailing: 12))
                        } else if l.linea == nil {
                            BusGiro(giraSolo: true).listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 10, trailing: 12))
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                if let li = l.linea { Chapa(texto: li.sinoptico, estilo: li.estilo) }
                                Text(titulo(l)).font(.headline)
                                Spacer()
                                if let e = l.eta { Minutos(m: e) }
                            }
                            Text(subtitulo(l)).font(.subheadline).foregroundStyle(Color.secondary)
                        }
                        if let li = l.linea { FilaAviso(parada: l.parada, linea: li) }
                    } footer: {
                        // "hace 32 s": se actualiza cada 5 s, sin animación (antes se montaban los textos)
                        TimelineView(.periodic(from: .now, by: 5)) { _ in Text(pie(l)) }
                    }
                    SeccionAlcanzar(loc: l)
                    if !l.siguientes.isEmpty {
                        Section("Le quedan hasta tu parada") {
                            ForEach(l.siguientes, id: \.p) { x in
                                HStack { Text(x.p.nombre).lineLimit(1); Spacer(); Text(Texto.min(x.min)).monospacedDigit().foregroundStyle(Color.secondary) }
                            }
                            HStack {
                                Image(systemName: "mappin.circle.fill").foregroundStyle(.white, Color.stela)
                                Text(l.parada.nombre).fontWeight(.semibold).lineLimit(1); Spacer()
                                Text((l.eta ?? 0) <= 0 ? "Ya" : "\(l.eta ?? 0) min").fontWeight(.semibold).monospacedDigit()
                            }
                        }
                    }
                } else if let error {
                    Vacio(titulo: "No se pudo localizar", icono: "location.slash", texto: error)
                } else { Cargando() }
            }
            .transaction { $0.animation = nil }
            .scrollContentBackground(.hidden)
            .frame(height: 450)
        }
        .background(Color(.systemGroupedBackground))
        .tituloDoble(Red.shared.linea(id: lineaId).map { "Dónde va el \($0.sinoptico)" } ?? "Dónde va", loc?.parada.nombre)
        .task {
            while !Task.isCancelled {
                do {
                    let n = try await Localizar.bus(parada: paradaId, linea: lineaId)
                    loc = n; error = nil
                } catch is CancellationError { return }
                catch { if loc == nil { self.error = error.localizedDescription } }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }
    func titulo(_ l: Localizado) -> String {
        let sin = Red.shared.linea(id: lineaId)?.sinoptico ?? "bus"
        guard let li = l.linea else { return l.acabaDePasar || l.escapado != nil ? "El \(sin) acaba de pasar" : "Ahora no hay más \(sin) previstos" }
        if l.enCabecera { return "El \(li.sinoptico) ya está en tu parada" }
        if l.otraVuelta { return "El \(li.sinoptico) está terminando otra vuelta" }
        if l.trazado == nil { return li.min <= 0 ? "Llegando a tu parada" : li.min >= 60 ? "Llega " + Texto.cuando(li.min) : "Llega en \(li.min) min" }
        let n = l.siguientes.count
        return n == 0 ? "Está llegando a tu parada" : "A \(n) parada\(n == 1 ? "" : "s") de la tuya"
    }
    func subtitulo(_ l: Localizado) -> String {
        guard let li = l.linea else {
            if l.escapado != nil { return "Aún puedes alcanzarlo en una de sus próximas paradas" }
            return l.acabaDePasar ? "STELA aún no da la hora del siguiente" : "STELA no da ningún otro bus de esta línea en esta parada por ahora"
        }
        if l.enCabecera { return "Aquí empieza la línea: está parado esperando su hora y sale" + (li.hora.isEmpty ? "" : " a las \(li.hora)") + ", en unos \(li.min) min" }
        if l.otraVuelta { return "Llega a tu parada en \(li.min) min · al acabar esta vuelta empieza la que pasa por aquí" }
        if l.trazado != nil { return "\(Texto.distancia(max(0, l.paradaS - l.busS))) · llega a las \(li.hora)" + (l.siguientes.first.map { " · ahora hacia \($0.p.nombre)" } ?? "") }
        return li.min > 2 ? "Según STELA. Ahora no se puede saber cuál de los buses de la línea es" : "Sal ya hacia la parada"
    }
    func pie(_ l: Localizado) -> String {
        guard l.trazado != nil else { return "Se vuelve a mirar cada 15 s" }
        let hace = max(0, Int(Date().timeIntervalSince(l.fixT)))
        return "GPS real del bus · última posición hace \(hace < 90 ? "\(hace) s" : "\(hace / 60) min") · se actualiza solo"
    }
}

// MARK: - Cómo llegar andando, y si te da tiempo a coger el bus

struct ComoLlegarView: View {
    let paradaId: Int
    @EnvironmentObject var ubi: Ubicacion
    @EnvironmentObject var nav: Navegacion
    @State private var p: Parada?
    @State private var ruta: MKRoute?
    @State private var camara: MapCameraPosition = .automatic
    @State private var error: String?

    var minutosAndando: Int? { ruta.map { Int(($0.expectedTravelTime / 60).rounded(.up)) } }

    var body: some View {
        VStack(spacing: 0) {
            Map(position: $camara) {
                if let r = ruta { MapPolyline(r.polyline).stroke(.blue, style: StrokeStyle(lineWidth: 6, lineCap: .round, dash: [1, 10])) }
                if let p { Marker(p.nombre, systemImage: "signpost.right.fill", coordinate: p.coordenadas.cl).tint(Color.stela) }
                UserAnnotation()
            }
            .tarjetaMapa()
            List {
                if let p {
                    Section {
                        if let m = minutosAndando, let r = ruta {
                            Label("\(m) min andando · \(Texto.distancia(r.distance))", systemImage: "figure.walk").font(.headline)
                            Text("Llegas a la parada a las \(Date().addingTimeInterval(r.expectedTravelTime).hora)").foregroundStyle(Color.secondary)
                        } else if ubi.coord == nil {
                            Button("Usar mi ubicación") { ubi.pedir() }
                        } else if let error { Text(error).foregroundStyle(Color.secondary) }
                        else { HStack { ProgressView(); Text("Calculando la ruta andando…").foregroundStyle(Color.secondary) } }
                        Button { abrirEnMapas(p) } label: { Label("Abrir en Mapas", systemImage: "arrow.up.forward.app") }
                    }
                    Section("¿Te da tiempo?") {
                        if (p.lineas ?? []).isEmpty { Text("Sin buses próximos").foregroundStyle(Color.secondary) }
                        ForEach((p.lineas ?? []).sorted { $0.min < $1.min }) { l in
                            HStack(spacing: 12) {
                                Chapa(texto: l.sinoptico, estilo: l.estilo)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Hacia " + Texto.destino(l.nombre)).lineLimit(1)
                                    if let m = minutosAndando { margen(l.min - m) }
                                }
                                Spacer(minLength: 4)
                                Minutos(m: l.min)
                            }
                        }
                    }
                } else { Cargando() }
            }
            .scrollContentBackground(.hidden)
            .frame(height: 330)
        }
        .background(Color(.systemGroupedBackground))
        .tituloDoble("Cómo llegar", p?.nombre)
        .task {
            p = try? await API.get("paradas/\(paradaId)", as: Parada.self)
            if ubi.coord == nil { ubi.pedir() }
        }
        .task(id: ubi.coord.map { "\(Int($0.latitude * 2000)),\(Int($0.longitude * 2000))" }) { await calcular() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if let n = try? await API.get("paradas/\(paradaId)", as: Parada.self) { withAnimation { p = n } }
            }
        }
    }

    @ViewBuilder func margen(_ sobra: Int) -> some View {
        // icono y texto pegados al borde del destino de encima (un Label aquí se sangra)
        let (texto, icono, color): (String, String, Color) =
            sobra >= 3 ? ("Te da tiempo: sal en \(sobra - 1) min", "checkmark.circle.fill", .green)
            : sobra >= 0 ? ("Justo: sal ya", "exclamationmark.circle.fill", .orange)
            : ("No llegas a este", "xmark.circle", .secondary)
        HStack(spacing: 4) { Image(systemName: icono); Text(texto) }.font(.caption).foregroundStyle(color)
    }

    func calcular() async {
        guard let c = ubi.coord else { return }
        if p == nil { p = try? await API.get("paradas/\(paradaId)", as: Parada.self) }
        guard let p else { return }
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: c))
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: p.coordenadas.cl))
        req.transportType = .walking
        do {
            let r = try await MKDirections(request: req).calculate()
            ruta = r.routes.first
            if let rr = ruta { camara = .rect(rr.polyline.boundingMapRect.insetBy(dx: -rr.polyline.boundingMapRect.width * 0.3, dy: -rr.polyline.boundingMapRect.height * 0.3)) }
            error = nil
        } catch { self.error = "No se pudo calcular la ruta andando" }
    }
    func abrirEnMapas(_ p: Parada) {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: p.coordenadas.cl))
        item.name = p.nombre
        item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
    }
}

/// Mapa de "Ver dónde va": el tramo que le queda al bus (con un borde oscuro para que se vea aunque la línea sea
/// de color claro, como la C1), las paradas que le quedan, tu parada y el bus avanzando por la calle
struct MapaSeguimiento: View {
    let loc: Localizado?
    @State private var s = 0.0
    @State private var camara: MapCameraPosition = .automatic
    @State private var centrado = false
    @State private var trazadoActual: Trazado?

    var body: some View {
        Map(position: $camara) {
            if let l = loc {
                let color = l.linea?.color ?? .stela
                let borde = Color.claro(l.linea?.estilo) ? Color.black.opacity(0.45) : Color.black.opacity(0.18)
                if let t = l.trazado {
                    let tramo = t.tramo(s, l.paradaS)
                    MapPolyline(coordinates: tramo).stroke(borde, style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: tramo).stroke(color, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                    ForEach(l.siguientes, id: \.p) { x in
                        Annotation(x.p.nombre, coordinate: x.p.coord) {
                            Circle().fill(.white).stroke(Color.claro(l.linea?.estilo) ? Color.black.opacity(0.6) : color, lineWidth: 3).frame(width: 11, height: 11)
                        }
                        .annotationTitles(.hidden)
                    }
                    Annotation(l.linea?.sinoptico ?? "", coordinate: t.punto(s).c) {
                        IconoBus(sinoptico: l.linea?.sinoptico ?? "", estilo: l.linea?.estilo, rumbo: t.punto(s).rumbo)
                    }
                    .annotationTitles(.hidden)
                }
                Annotation(l.parada.nombre, coordinate: l.parada.coordenadas.cl) {
                    Image(systemName: "signpost.right.fill").foregroundStyle(.white).padding(8).background(Color.stela, in: Circle()).overlay(Circle().stroke(.white, lineWidth: 2))
                }
            }
            UserAnnotation()
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .onChange(of: loc?.busS) { _, _ in
            guard let l = loc else { return }
            // posición nueva del GPS: si cambió de recorrido o se movió mucho, se recoloca de golpe
            if l.trazado !== trazadoActual || abs(l.busS - s) > 400 { s = l.busS; trazadoActual = l.trazado }
            if !centrado { centrar(l); centrado = true }
        }
        .task {
            // el bus avanza por la calle entre un GPS y otro, sin pasarse de su próxima parada ni de la tuya
            while !Task.isCancelled {
                if let l = loc, let t = l.trazado {
                    if trazadoActual !== t { trazadoActual = t; s = l.busS }
                    if !centrado { centrar(l); centrado = true }
                    let obj = posicionCoherente(t: t, fixS: l.busS, fixT: l.fixT, velocidad: l.velocidad, eta: nil, limite: l.paradaS)
                    if obj > s + 0.5 || s - obj > 250 { s += (obj - s) * 0.5 }
                } else if let l = loc, !centrado { centrar(l); centrado = true }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func centrar(_ l: Localizado) {
        var pts = [l.parada.coordenadas.cl]
        if let t = l.trazado { pts += t.tramo(l.busS, l.paradaS) }
        let la = pts.map(\.latitude), lo = pts.map(\.longitude)
        camara = .region(MKCoordinateRegion(center: .init(latitude: (la.min()! + la.max()!) / 2, longitude: (lo.min()! + lo.max()!) / 2),
                                            span: .init(latitudeDelta: max(0.006, (la.max()! - la.min()!) * 1.5), longitudeDelta: max(0.006, (lo.max()! - lo.min()!) * 1.5))))
    }
}