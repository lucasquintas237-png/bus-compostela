import Foundation
import SwiftUI
import CoreLocation

// MARK: - Acceso a los datos (Worker de Bus Compostela: STELA para Santiago y Xunta para el interurbano)

enum API {
    static let origen = URL(string: "https://bus-compostela.lucasquintas237.workers.dev/")!
    static let santiago = URL(string: "santiago/api/", relativeTo: origen)!
    static let xunta = URL(string: "xunta/api/", relativeTo: origen)!

    enum Fallo: LocalizedError {
        case noExiste, servidor(Int), red
        var errorDescription: String? {
            switch self {
            case .noExiste: return "Esa parada o línea no existe"
            case .servidor(let c): return c == 502 ? "STELA no responde ahora mismo" : "El servidor respondió con un error (\(c))"
            case .red: return "No se pudo conectar. Revisa tu conexión"
            }
        }
    }

    static func get<T: Decodable>(_ path: String, base: URL = santiago, as: T.Type = T.self) async throws -> T {
        guard let url = URL(string: path, relativeTo: base) else { throw Fallo.noExiste }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) }
        catch {
            // una petición cancelada (la pantalla se cerró o se relanzó) no es un fallo de conexión
            if Task.isCancelled || (error as? URLError)?.code == .cancelled { throw CancellationError() }
            throw Fallo.red
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 404 { throw Fallo.noExiste }
        guard code == 200 else { throw Fallo.servidor(code) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? s }

    /// Coordenada redondeada a 3 decimales (unos 100 m) para mandarla al servidor: lo justo para buscar
    /// paradas o una ruta, sin dejar en sus registros dónde estás al metro
    static func aprox(_ x: Double) -> String { String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), x) }

    /// Paradas cerca de un punto: al servidor va la posición aproximada y las distancias se calculan aquí con la exacta
    static func cerca(_ c: CLLocationCoordinate2D) async throws -> [ParadaCorta] {
        let aqui = CLLocation(latitude: c.latitude, longitude: c.longitude)
        return try await get("cerca?lat=\(aprox(c.latitude))&lon=\(aprox(c.longitude))", as: [ParadaCorta].self)
            .map { p in
                ParadaCorta(id: p.id, nombre: p.nombre, coordenadas: p.coordenadas,
                            distancia: aqui.distance(from: CLLocation(latitude: p.coordenadas.latitud, longitude: p.coordenadas.longitud)),
                            lineas: p.lineas, minuto: p.minuto)
            }
            .sorted { ($0.distancia ?? 0) < ($1.distancia ?? 0) }
    }
}

// MARK: - Modelos

struct Coord: Codable, Hashable { let latitud: Double; let longitud: Double
    var cl: CLLocationCoordinate2D { .init(latitude: latitud, longitude: longitud) }
}

struct Linea: Codable, Identifiable, Hashable {
    let id: Int
    let sinoptico: String
    let nombre: String
    let estilo: String?
    let incidencias: Int?
    let web: String?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
    var tinta: Color { Color.sobre(estilo) }
    var tipo: TipoLinea { TipoLinea.de(sinoptico) }
}

enum TipoLinea: String, CaseIterable {
    case urbana = "Urbanas", circular = "Circulares", rural = "Rurales", otra = "Otras"
    static func de(_ s: String) -> TipoLinea {
        if s.range(of: #"^L\d"#, options: .regularExpression) != nil { return .urbana }
        if s.range(of: #"^C\d"#, options: .regularExpression) != nil { return .circular }
        if s.range(of: #"^\d+[A-Z]$"#, options: .regularExpression) != nil { return .rural }
        return .otra
    }
    var detalle: String {
        switch self {
        case .urbana: return "Recorren la ciudad"
        case .circular: return "Dan la vuelta y vuelven al inicio"
        case .rural: return "Conectan con las parroquias"
        case .otra: return ""
        }
    }
}

struct DetalleLinea: Codable { let id: Int; let sinoptico: String; let nombre: String; let estilo: String?; let informacion: String?; let web: String? }

struct Llegada: Codable, Identifiable, Hashable {
    let id: Int
    let sinoptico: String
    let nombre: String
    let estilo: String?
    let proximoPaso: String?
    let minutosProximoPaso: Int?
    let siguientes: [Int]?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
    var tinta: Color { Color.sobre(estilo) }
    var min: Int { minutosProximoPaso ?? 0 }
    var hora: String { String((proximoPaso ?? "").suffix(5)) }
}

struct Parada: Codable, Identifiable, Hashable {
    let id: Int
    let nombre: String
    let coordenadas: Coord
    let lineas: [Llegada]?
    let actualizado: String?
    let desfasado: Bool?
}

struct LineaCorta: Codable, Hashable { let sinoptico: String; let estilo: String? }

struct ParadaCorta: Codable, Identifiable, Hashable {
    let id: Int
    let nombre: String
    let coordenadas: Coord
    let distancia: Double?
    let lineas: [LineaCorta]?
    let minuto: Int?
}

struct Trayecto: Codable, Identifiable, Hashable { let id: Int; let nombre: String }
struct Recorrido: Codable { let coordinates: [[Double]] }

struct Vehiculo: Codable, Hashable {
    let lineaId: Int
    let sinoptico: String
    let estilo: String?
    let lat: Double
    let lon: Double
    let rumbo: Double?
    let velocidad: Double?
    let fecha: String?
    let t: Double?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
}

struct TiempoParada: Codable, Hashable { let lineaId: Int; let min: Int }

struct Incidencia: Codable, Identifiable, Hashable {
    let idTexto: String
    let titulo: String
    let texto: String?
    let desde: String?
    let lineas: [LineaCorta]
    var id: String { idTexto }

    enum K: String, CodingKey { case id, titulo, texto, descripcion, resumen, inicio, desde, fechaInicio, lineas }
    init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        if let n = try? c.decode(Int.self, forKey: .id) { idTexto = String(n) } else { idTexto = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString }
        titulo = (try? c.decode(String.self, forKey: .titulo)) ?? "Aviso del servicio"
        texto = (try? c.decode(String.self, forKey: .texto)) ?? (try? c.decode(String.self, forKey: .descripcion)) ?? (try? c.decode(String.self, forKey: .resumen))
        desde = (try? c.decode(String.self, forKey: .inicio)) ?? (try? c.decode(String.self, forKey: .desde)) ?? (try? c.decode(String.self, forKey: .fechaInicio))
        lineas = (try? c.decode([LineaCorta].self, forKey: .lineas)) ?? []
    }
    func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(idTexto, forKey: .id); try c.encode(titulo, forKey: .titulo)
        try c.encodeIfPresent(texto, forKey: .texto); try c.encode(lineas, forKey: .lineas)
    }
    /// texto sin etiquetas HTML
    var textoPlano: String? { texto.map { $0.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression).replacingOccurrences(of: "&nbsp;", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) } }
}

struct RutaPie: Codable { let distance: Double; let duration: Double; let coordinates: [[Double]] }

// Interurbano (Xunta)
struct LugarX: Codable, Identifiable, Hashable {
    let id: Int
    let tipo: String
    let nombre: String
    let lat: Double?
    let lon: Double?
    var esConcello: Bool { tipo == "municipality" }
    var bonito: String { Texto.lugar(nombre) }
    var concello: String { Texto.concello(nombre) }
}
struct ViajeX: Codable, Identifiable, Hashable {
    let id: Int
    let linea: String
    let codigo: String?
    let operador: String?
    let sale: String
    let llega: String
    let desde: String
    let hasta: String
    let frecuencia: String?
    let temporada: String?
    let demanda: Bool?
    let escolar: Bool?
}
struct SalidasX: Codable { let parada: String; let resultados: [SalidaX] }
struct SalidaX: Codable, Hashable { let hora: String; let linea: String; let operador: String?; let destino: String; let llega: String?; let origen: String?; let frecuencia: String?; let demanda: Bool?; let escolar: Bool? }

// MARK: - Textos

enum Texto {
    /// "Vilamaior - San Marcos - San Lázaro - Os Tilos" → "Os Tilos" (hacia dónde va, como Apple Maps)
    static func destino(_ nombre: String) -> String {
        let partes = nombre.components(separatedBy: " - ").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // STELA corta algunos nombres ("… - Puerto de"): si el último trozo acaba a medias, se usa el anterior
        let cortado = { (s: String) in ["de", "do", "da", "dos", "das", "del", "a", "o"].contains(s.split(separator: " ").last.map { String($0).lowercased() } ?? "") }
        var t = partes.last.map { cortado($0) && partes.count > 1 ? partes[partes.count - 2] : $0 } ?? nombre
        if t.contains("("), !t.contains(")") { t = t.replacingOccurrences(of: "(", with: "").replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespaces) }
        return t.isEmpty ? nombre : t
    }
    static func min(_ m: Int) -> String { m <= 0 ? "Ya" : m >= 60 ? cuando(m) : "\(m) min" }
    /// esperas de una hora o más, como hora: "a las 07:32", o "mañana a las 07:32" (de madrugada STELA da el primero del día)
    static func cuando(_ m: Int) -> String {
        let d = Date().addingTimeInterval(Double(m) * 60)
        let h = d.hora
        return Calendar.current.isDateInToday(d) ? "a las \(h)" : "mañana a las \(h)"
    }
    static func esManana(_ m: Int) -> Bool { !Calendar.current.isDateInToday(Date().addingTimeInterval(Double(m) * 60)) }
    static func distancia(_ d: Double) -> String { d < 1000 ? "\(Int(d.rounded())) m" : String(format: "%.1f km", d / 1000).replacingOccurrences(of: ".", with: ",") }
    /// "PRAZA DE GALICIA (SANTIAGO)" → "Praza de Galicia"
    static func lugar(_ s: String) -> String {
        var t = s.replacingOccurrences(of: #"\s*\([^)]*\)\s*$"#, with: "", options: .regularExpression).lowercased().capitalized
        for w in ["De", "Da", "Do", "Das", "Dos", "E", "A", "O"] { t = t.replacingOccurrences(of: " \(w) ", with: " \(w.lowercased()) ") }
        return t
    }
    static func concello(_ s: String) -> String {
        guard let r = s.range(of: #"\(([^)]*)\)\s*$"#, options: .regularExpression) else { return "" }
        return lugar(String(s[r]).trimmingCharacters(in: CharacterSet(charactersIn: "() ")))
    }
    static func duracion(_ a: String, _ b: String) -> String {
        func m(_ s: String) -> Int { let p = s.split(separator: ":").compactMap { Int($0) }; return p.count == 2 ? p[0] * 60 + p[1] : 0 }
        var d = m(b) - m(a); if d < 0 { d += 1440 }
        return d >= 60 ? "\(d / 60) h" + (d % 60 > 0 ? " \(d % 60) min" : "") : "\(d) min"
    }
}

// MARK: - Colores de las líneas

private func rgb(_ hex: String) -> (Double, Double, Double) {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    let v = UInt64(s, radix: 16) ?? 0x607d8b
    return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
}
extension Color {
    init(hex: String) { let (r, g, b) = rgb(hex); self.init(red: r, green: g, blue: b) }
    /// texto que se lee sobre ese color: blanco o casi negro, el de más contraste
    static func sobre(_ hex: String?) -> Color {
        let (r, g, b) = rgb(hex ?? "#607d8b")
        let lin = { (v: Double) in v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let L = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return 1.05 / (L + 0.05) >= (L + 0.05) / 0.05 ? .white : Color(white: 0.08)
    }
    static let stela = Color(hex: "#c8102e")
    /// colores de línea muy claros (C1, C3, C4, C5…): necesitan borde para verse sobre el mapa
    static func claro(_ hex: String?) -> Bool { Color.sobre(hex) != .white }
    /// el color de la línea aclarado lo justo para leerse sobre negro (la Dynamic Island): los azules y verdes oscuros se pierden
    static func sobreNegro(_ hex: String?) -> Color {
        let (r, g, b) = rgb(hex ?? "#607d8b")
        let lin = { (v: Double) in v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let L = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        let t = L >= 0.18 ? 0 : min(0.6, (0.18 - L) / 0.18 * 0.6)     // cuánto blanco mezclar
        return Color(red: r + (1 - r) * t, green: g + (1 - g) * t, blue: b + (1 - b) * t)
    }
}

extension Date {
    /// "14:05": la app está en español, así que siempre en 24 h aunque el iPhone esté en otro idioma
    var hora: String { Date.fHora.string(from: self) }
    private static let fHora: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "es_ES"); f.dateFormat = "HH:mm"; return f
    }()
}
