import SwiftUI
import MapKit
import simd

/* Buses en directo con coherencia, igual que en Android:
   - cada GPS se encaja en el trazado de su línea, en el sentido de su rumbo y cerca de donde debía ir;
   - entre dos GPS el bus avanza por la calle a su velocidad, corregida con los minutos de STELA para su próxima parada;
   - nunca pasa de su próxima parada sin que un GPS nuevo lo confirme, y si su GPS dice que está parado no se mueve. */

let M_LAT = 110540.0
let M_LON = 111320.0 * cos(42.88 * .pi / 180)

final class Trazado: Identifiable {
    let id: Int          // id del trayecto
    let xy: [SIMD2<Double>]
    let cum: [Double]
    let len: Double
    var paradas: [ParadaEnTrazado]?
    init(id: Int, coords: [[Double]]) {
        self.id = id
        xy = coords.compactMap { $0.count >= 2 ? SIMD2($0[1] * M_LON, $0[0] * M_LAT) : nil }
        var c = [0.0]
        for i in 1..<max(1, xy.count) { c.append(c[i - 1] + simd_distance(xy[i], xy[i - 1])) }
        cum = c; len = c.last ?? 0
    }
    var coordenadas: [CLLocationCoordinate2D] { xy.map { .init(latitude: $0.y / M_LAT, longitude: $0.x / M_LON) } }

    /// punto más cercano (s = metros desde el inicio, d = separación)
    func proyectar(_ c: CLLocationCoordinate2D) -> (s: Double, d: Double) {
        let p = SIMD2(c.longitude * M_LON, c.latitude * M_LAT)
        var best = (s: 0.0, d: Double.infinity)
        for i in 1..<xy.count {
            let a = xy[i - 1], ab = xy[i] - a, l2 = simd_length_squared(ab)
            let k = l2 > 0 ? max(0, min(1, simd_dot(p - a, ab) / l2)) : 0
            let d = simd_distance(p, a + k * ab)
            if d < best.d { best = (cum[i - 1] + k * (cum[i] - cum[i - 1]), d) }
        }
        return best
    }
    /// mejor encaje de un GPS: en el sentido del rumbo y, si ya lo seguíamos, cerca de donde debía ir
    func encajar(_ c: CLLocationCoordinate2D, rumbo: Double, enMarcha: Bool, esperado: Double?) -> (s: Double, d: Double, score: Double)? {
        let p = SIMD2(c.longitude * M_LON, c.latitude * M_LAT)
        var best: (s: Double, d: Double, score: Double)?
        for i in 1..<xy.count {
            let a = xy[i - 1], ab = xy[i] - a, l2 = simd_length_squared(ab)
            let k = l2 > 0 ? max(0, min(1, simd_dot(p - a, ab) / l2)) : 0
            let d = simd_distance(p, a + k * ab)
            if d > 60 { continue }
            let s = cum[i - 1] + k * (cum[i] - cum[i - 1])
            var score = d
            if enMarcha && l2 > 4 {
                let ad = angulo(atan2(ab.x, ab.y) * 180 / .pi, rumbo)
                if ad > 110 { continue }
                if ad > 60 { score += 40 }
            }
            if let e = esperado { score += min(400, abs(s - e) * 0.25) }
            if best == nil || score < best!.score { best = (s, d, score) }
        }
        return best
    }
    func punto(_ s0: Double) -> (c: CLLocationCoordinate2D, rumbo: Double) {
        let s = max(0, min(len, s0))
        var i = 1
        while i < cum.count - 1 && cum[i] < s { i += 1 }
        let a = xy[i - 1], b = xy[i], seg = cum[i] - cum[i - 1], k = seg > 0 ? (s - cum[i - 1]) / seg : 0
        let p = a + k * (b - a)
        return (.init(latitude: p.y / M_LAT, longitude: p.x / M_LON), (atan2(b.x - a.x, b.y - a.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360))
    }
    func tramo(_ s0: Double, _ s1: Double) -> [CLLocationCoordinate2D] {
        var r = [punto(s0).c]
        for i in 0..<cum.count where cum[i] > s0 && cum[i] < s1 { r.append(.init(latitude: xy[i].y / M_LAT, longitude: xy[i].x / M_LON)) }
        r.append(punto(s1).c)
        return r
    }
    /// minuto de horario en un punto (interpolando entre paradas)
    func minuto(en s: Double) -> Double {
        guard let ps = paradas, let f = ps.first else { return 0 }
        if s <= f.s { return Double(f.minuto) }
        for i in 1..<ps.count {
            let a = ps[i - 1], b = ps[i]
            if s <= b.s && b.s > a.s { return Double(a.minuto) + Double(b.minuto - a.minuto) * (s - a.s) / (b.s - a.s) }
        }
        return Double(ps.last!.minuto)
    }
}

struct ParadaEnTrazado: Hashable { let id: Int; let nombre: String; let coord: CLLocationCoordinate2D; let minuto: Int; let s: Double; let i: Int
    static func == (a: Self, b: Self) -> Bool { a.id == b.id && a.i == b.i }
    func hash(into h: inout Hasher) { h.combine(id); h.combine(i) }
}

func angulo(_ a: Double, _ b: Double) -> Double { let d = abs(((a - b).truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)); return d > 180 ? 360 - d : d }

/// Trazados y paradas de cada línea (se piden una vez)
actor Trazados {
    static let shared = Trazados()
    private var cache: [Int: [Trazado]] = [:]
    private var enCurso: [Int: Task<[Trazado], Never>] = [:]
    /// los que ya están descargados (sin esperar); si no, empieza a descargarlos
    func listos(_ linea: Int) -> [Trazado]? {
        if let c = cache[linea] { return c }
        if enCurso[linea] == nil { enCurso[linea] = Task { await Self.descargar(linea) } ; Task { _ = await de(linea) } }
        return nil
    }
    func de(_ linea: Int) async -> [Trazado] {
        if let c = cache[linea] { return c }
        let t = enCurso[linea] ?? Task { await Self.descargar(linea) }
        enCurso[linea] = t
        let out = await t.value
        cache[linea] = out; enCurso[linea] = nil
        return out
    }
    /// todos los trayectos de la línea a la vez
    private static func descargar(_ linea: Int) async -> [Trazado] {
        guard let ts = try? await API.get("lineas/\(linea)/trayectos", as: [Trayecto].self) else { return [] }
        return await withTaskGroup(of: Trazado?.self) { g in
            for t in ts {
                g.addTask {
                    guard let r = try? await API.get("trayectos/\(t.id)/recorrido", as: Recorrido.self), r.coordinates.count > 1 else { return nil }
                    let tz = Trazado(id: t.id, coords: r.coordinates)
                    if let ps = try? await API.get("trayectos/\(t.id)/paradas", as: [ParadaCorta].self) { tz.paradas = situar(ps, en: tz) }
                    return tz
                }
            }
            var out: [Trazado] = []
            for await x in g { if let x { out.append(x) } }
            return out.sorted { $0.id < $1.id }
        }
    }
    /// cada parada, después de la anterior (en las circulares la primera y la última son la misma)
    static func situar(_ ps: [ParadaCorta], en t: Trazado) -> [ParadaEnTrazado] {
        var prev = 0.0
        return ps.enumerated().map { i, p in
            let c = p.coordenadas.cl, pt = SIMD2(c.longitude * M_LON, c.latitude * M_LAT)
            var best: (d: Double, s: Double)?
            for j in 1..<t.xy.count where t.cum[j] >= prev - 30 {
                let a = t.xy[j - 1], ab = t.xy[j] - a, l2 = simd_length_squared(ab)
                let k = l2 > 0 ? max(0, min(1, simd_dot(pt - a, ab) / l2)) : 0
                let d = simd_distance(pt, a + k * ab)
                if best == nil || d < best!.d { best = (d, t.cum[j - 1] + k * (t.cum[j] - t.cum[j - 1])) }
            }
            let s = (best?.d ?? 999) < 150 ? best!.s : t.proyectar(c).s
            prev = max(prev, s)
            return ParadaEnTrazado(id: p.id, nombre: p.nombre, coord: c, minuto: p.minuto ?? 0, s: s, i: i)
        }
    }
}

/// Dónde debería ir un bus ahora (lo usan el mapa y "Ver dónde va")
func posicionCoherente(t: Trazado, fixS: Double, fixT: Date, velocidad: Double, eta: (min: Int, t: Date, parada: Int)?, limite: Double? = nil) -> Double {
    let ahora = Date(), edad = min(40, max(0, ahora.timeIntervalSince(fixT)))
    let next = t.paradas?.first { $0.s > fixS + 15 }
    var v = velocidad < 1 ? 0 : velocidad
    if v > 0, let n = next, let e = eta, e.parada == n.id {
        let falta = Double(e.min) * 60 - ahora.timeIntervalSince(e.t), dist = n.s - fixS
        if falta > 20 && dist > 0 { v = (v + min(20, dist / falta)) / 2 }
    }
    let tope = min(next.map { $0.s - 3 } ?? t.len, limite ?? .infinity)
    return max(fixS, min(tope, fixS + min(300, v * 0.85 * edad)))
}

// MARK: - Buses del mapa

struct BusVivo: Identifiable {
    let id = UUID()
    let lineaId: Int
    let sinoptico: String
    let estilo: String?
    var trazado: Trazado?
    var fixS = 0.0
    var fixT = Date()
    var velocidad = 0.0
    var s = 0.0
    var coord: CLLocationCoordinate2D
    var rumbo = 0.0
    var raw: Vehiculo
    var fallos = 0
    var eta: (min: Int, t: Date, parada: Int)?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
}

@MainActor final class BusesEnDirecto: ObservableObject {
    @Published private(set) var buses: [BusVivo] = []
    private var tareas: [Task<Void, Never>] = []
    private var ultimaEta = Date.distantPast

    func empezar() {
        guard tareas.isEmpty else { return }
        tareas.append(Task { [weak self] in
            while !Task.isCancelled { await self?.consultar(); try? await Task.sleep(for: .seconds(5)) }
        })
        tareas.append(Task { [weak self] in
            // 2 veces por segundo: suficiente para que el bus se deslice y sin repintar el mapa entero a cada momento
            while !Task.isCancelled { self?.avanzar(); try? await Task.sleep(for: .milliseconds(500)) }
        })
    }
    func parar() { tareas.forEach { $0.cancel() }; tareas = [] }

    private func colocar(_ b: inout BusVivo, _ v: Vehiculo) async {
        let fixT = Date(timeIntervalSince1970: (v.t ?? Date().timeIntervalSince1970 * 1000) / 1000)
        // sin esperar: si el recorrido de la línea aún no ha llegado, el bus sale en su GPS y se encaja en la siguiente consulta
        let trazados = await Trazados.shared.listos(v.lineaId) ?? []
        let enMarcha = (v.velocidad ?? 0) >= 5, c = CLLocationCoordinate2D(latitude: v.lat, longitude: v.lon)
        let esperado: Double? = b.trazado.map { _ in b.fixS + b.velocidad * min(90, max(0, fixT.timeIntervalSince(b.fixT))) }
        var best: (t: Trazado, s: Double, score: Double)?
        for t in trazados {
            guard let p = t.encajar(c, rumbo: v.rumbo ?? 0, enMarcha: enMarcha, esperado: b.trazado === t ? esperado : nil) else { continue }
            let score = p.score + (b.trazado != nil && b.trazado !== t ? 30 : 0)
            if best == nil || score < best!.score { best = (t, p.s, score) }
        }
        if let best {
            if b.trazado !== best.t || best.s < b.s - 250 || best.s > b.s + 800 { b.s = best.s }
            if b.trazado !== best.t { b.eta = nil }
            b.trazado = best.t; b.fixS = best.s
        } else { b.trazado = nil; b.coord = c; b.rumbo = v.rumbo ?? 0 }
        b.fixT = min(Date(), fixT); b.velocidad = max(0, (v.velocidad ?? 0) / 3.6); b.raw = v
    }

    private func consultar() async {
        guard let vs = try? await API.get("vehiculos", as: [Vehiculo].self) else { return }
        // sin identificador: 1) misma posición y hora que ya teníamos; 2) por parejas de la misma línea, de menor a mayor distancia
        var libres = Set(buses.indices), pareja: [Int: Int] = [:]
        for (vi, v) in vs.enumerated() {
            if let bi = libres.first(where: { buses[$0].lineaId == v.lineaId && buses[$0].raw.fecha == v.fecha && buses[$0].raw.lat == v.lat && buses[$0].raw.lon == v.lon }) { pareja[vi] = bi; libres.remove(bi) }
        }
        var pares: [(Double, Int, Int)] = []
        for (vi, v) in vs.enumerated() where pareja[vi] == nil {
            for bi in libres where buses[bi].lineaId == v.lineaId {
                let d = hypot((buses[bi].coord.latitude - v.lat) * M_LAT, (buses[bi].coord.longitude - v.lon) * M_LON)
                if d < 1500 { pares.append((d, vi, bi)) }
            }
        }
        for (_, vi, bi) in pares.sorted(by: { $0.0 < $1.0 }) where pareja[vi] == nil && libres.contains(bi) { pareja[vi] = bi; libres.remove(bi) }
        var nuevos = buses
        for (vi, v) in vs.enumerated() {
            if let bi = pareja[vi] {
                nuevos[bi].fallos = 0
                if nuevos[bi].raw != v || nuevos[bi].trazado == nil { var b = nuevos[bi]; await colocar(&b, v); nuevos[bi] = b }
            } else {
                var b = BusVivo(lineaId: v.lineaId, sinoptico: v.sinoptico, estilo: v.estilo, coord: .init(latitude: v.lat, longitude: v.lon), raw: v)
                await colocar(&b, v)
                if let t = b.trazado { b.coord = t.punto(b.s).c }
                nuevos.append(b)
            }
        }
        for bi in libres { nuevos[bi].fallos += 1 }
        buses = nuevos.filter { $0.fallos < 6 }
        if Date().timeIntervalSince(ultimaEta) > 15 { ultimaEta = Date(); await minutos() }
    }

    /// minutos de STELA para la próxima parada de cada bus, todos en una petición
    private func minutos() async {
        var quiere: [UUID: Int] = [:]
        for b in buses { if let t = b.trazado, let n = t.paradas?.first(where: { $0.s > b.fixS + 15 }) { quiere[b.id] = n.id } }
        guard !quiere.isEmpty else { return }
        let ids = Set(quiere.values).map(String.init).joined(separator: ",")
        guard let r = try? await API.get("tiempos?paradas=\(ids)", as: [String: [TiempoParada]].self) else { return }
        let t = Date()
        for i in buses.indices {
            guard let p = quiere[buses[i].id] else { continue }
            let ms = (r[String(p)] ?? []).filter { $0.lineaId == buses[i].lineaId }.map(\.min)
            buses[i].eta = ms.min().map { ($0, t, p) }
        }
    }

    private func avanzar() {
        for i in buses.indices {
            guard let t = buses[i].trazado else { continue }
            let objetivo = posicionCoherente(t: t, fixS: buses[i].fixS, fixT: buses[i].fixT, velocidad: buses[i].velocidad, eta: buses[i].eta)
            // si se adelantó un poco, espera quieto al GPS nuevo en vez de ir hacia atrás
            if objetivo > buses[i].s || buses[i].s - objetivo > 250 { buses[i].s += (objetivo - buses[i].s) * 0.5 }
            let p = t.punto(buses[i].s)
            buses[i].coord = p.c
            if abs(objetivo - buses[i].s) > 0.3 || buses[i].velocidad > 0 { buses[i].rumbo = p.rumbo }
        }
    }
}
