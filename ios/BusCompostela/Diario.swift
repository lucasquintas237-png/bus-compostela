import SwiftUI

// MARK: - Diario: lo que haces en la app, solo en este iPhone (para "Tu año en bus")
// No se envía a ningún sitio. Se apunta al abrir pantallas y al crear avisos.

struct Evento: Codable, Hashable {
    let t: Date
    let tipo: String          // abre, parada, sigue, linea, andando, ruta, aviso
    var parada: Int? = nil
    var linea: Int? = nil
}

@MainActor final class Diario {
    static let shared = Diario()
    private(set) var eventos: [Evento] = []
    private let url: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("diario.json")
    }()

    private init() {
        if let d = try? Data(contentsOf: url), let e = try? JSONDecoder().decode([Evento].self, from: d) { eventos = e }
    }

    func apuntar(_ tipo: String, parada: Int? = nil, linea: Int? = nil) {
        if Demo.on { return }
        // lo mismo en menos de 10 min cuenta una vez (volver atrás y entrar otra vez no es otra consulta)
        if let u = eventos.last(where: { $0.tipo == tipo && $0.parada == parada && $0.linea == linea }), Date().timeIntervalSince(u.t) < 600 { return }
        eventos.append(Evento(t: Date(), tipo: tipo, parada: parada, linea: linea))
        if eventos.count > 30000 { eventos.removeFirst(eventos.count - 30000) }
        let copia = eventos, url = url
        Task.detached(priority: .background) { if let d = try? JSONEncoder().encode(copia) { try? d.write(to: url, options: .atomic) } }
    }

    func registrar(_ d: Destino) {
        switch d {
        case .parada(let id): apuntar("parada", parada: id)
        case .dondeVa(let p, let l): apuntar("sigue", parada: p, linea: l)
        case .linea(let l): apuntar("linea", linea: l.id)
        case .comoLlegar(let p): apuntar("andando", parada: p)
        case .planificar, .opcion: apuntar("ruta")
        default: break
        }
    }

    func delAnio(_ a: Int) -> [Evento] {
        let cal = Calendar.current
        return eventos.filter { cal.component(.year, from: $0.t) == a }
    }
}

// MARK: - Resumen del año

struct Resumen: Hashable {
    struct Top: Hashable { let titulo: String; let veces: Int }
    struct LineaTop: Hashable { let sinoptico: String; let estilo: String?; let nombre: String; let veces: Int; let pct: Int }

    var anio: Int
    var dias: Int
    var consultas: Int
    var paradasDistintas: Int
    var lineasDistintas: Int
    var topParadas: [Top]
    var topLinea: LineaTop?
    var seguidos: Int
    var avisos: Int
    var rutas: Int
    var horas: [Int]          // 24 valores
    var ejemplo: Bool

    var horaPico: Int { horas.indices.max { horas[$0] < horas[$1] } ?? 8 }

    /// cómo usas el bus, según tu hora punta
    var personaje: (titulo: String, texto: String) {
        switch horaPico {
        case 5..<9: return ("Madrugas", "Antes de las 9 ya sabes cuándo pasa tu bus")
        case 9..<14: return ("Las mañanas son tuyas", "Tu hora punta es a media mañana")
        case 14..<20: return ("Lo tuyo es la tarde", "Cuando más miras el bus es por la tarde")
        default: return ("Te va la noche", "Tu bus se mira cuando la ciudad ya duerme")
        }
    }

    /// el año del resumen: en enero, todavía el anterior
    static var anioActual: Int {
        let c = Calendar.current.dateComponents([.year, .month], from: Date())
        return c.month == 1 ? (c.year ?? 2026) - 1 : (c.year ?? 2026)
    }

    @MainActor static func calcular(_ ev: [Evento], anio: Int) -> Resumen {
        let cal = Calendar.current
        let consultas = ev.filter { ["parada", "sigue", "linea", "andando"].contains($0.tipo) }
        let dias = Set(ev.map { cal.startOfDay(for: $0.t) }).count
        var porParada: [Int: Int] = [:]
        for e in ev where e.parada != nil && e.tipo != "abre" { porParada[e.parada!, default: 0] += 1 }
        let nombre: (Int) -> String = { id in Red.shared.paradas.first { $0.id == id }?.nombre ?? "Parada \(id)" }
        let tops = porParada.sorted { $0.value > $1.value }.prefix(3).map { Top(titulo: nombre($0.key), veces: $0.value) }
        var porLinea: [Int: Int] = [:]
        for e in ev where e.linea != nil { porLinea[e.linea!, default: 0] += 1 }
        let totalLinea = max(1, porLinea.values.reduce(0, +))
        var topLinea: LineaTop?
        if let m = porLinea.max(by: { $0.value < $1.value }), let l = Red.shared.linea(id: m.key) {
            topLinea = LineaTop(sinoptico: l.sinoptico, estilo: l.estilo, nombre: l.nombre, veces: m.value, pct: m.value * 100 / totalLinea)
        }
        var horas = Array(repeating: 0, count: 24)
        for e in consultas { horas[cal.component(.hour, from: e.t)] += 1 }
        return Resumen(anio: anio, dias: dias, consultas: consultas.count, paradasDistintas: porParada.count, lineasDistintas: porLinea.count,
                       topParadas: Array(tops), topLinea: topLinea, seguidos: ev.filter { $0.tipo == "sigue" }.count,
                       avisos: ev.filter { $0.tipo == "aviso" }.count, rutas: ev.filter { $0.tipo == "ruta" }.count, horas: horas, ejemplo: false)
    }

    /// el tuyo, o un ejemplo si todavía hay muy pocos datos
    @MainActor static func delUsuario() -> Resumen {
        let a = anioActual, ev = Diario.shared.delAnio(a)
        let r = calcular(ev, anio: a)
        return r.consultas >= 20 ? r : ejemplo
    }

    @MainActor static var ejemplo: Resumen {
        let l = Red.shared.linea("L6")
        return Resumen(anio: anioActual, dias: 187, consultas: 642, paradasDistintas: 31, lineasDistintas: 9,
                       topParadas: [Top(titulo: "Virxe da Cerca (Praza de abastos 2)", veces: 118), Top(titulo: "Praza de Galicia", veces: 96), Top(titulo: "Hospital Clínico", veces: 41)],
                       topLinea: LineaTop(sinoptico: l?.sinoptico ?? "L6", estilo: l?.estilo ?? "#6d1b63", nombre: l?.nombre ?? "Vilamaior", veces: 274, pct: 43),
                       seguidos: 74, avisos: 23, rutas: 12,
                       horas: [0, 0, 0, 0, 0, 1, 6, 38, 71, 44, 18, 15, 21, 30, 52, 47, 25, 22, 31, 24, 12, 8, 4, 1], ejemplo: true)
    }
}

extension PuntRed {
    /// para el ejemplo y las capturas
    @MainActor static var ejemplo: PuntRed {
        let datos: [(String, Int, Double)] = [("L2", 91, 0.4), ("C1", 88, 0.6), ("L1", 84, 0.9), ("L5", 83, 1.0), ("L6", 81, 1.4), ("L3", 79, 1.2),
                                             ("L10", 76, 1.6), ("C2", 74, 1.9), ("L8", 71, 2.1), ("C4", 64, 2.8)]
        return PuntRed(muestras: 18420, puntual: 80, lineas: datos.map { s, p, r in
            let l = Red.shared.linea(s)
            return PuntBase(lineaId: l?.id ?? 0, sinoptico: s, estilo: l?.estilo ?? "#607d8b", n: 1500, retraso: r, puntual: p, tarde: max(0, 100 - p - 4), pronto: 4)
        })
    }
}
