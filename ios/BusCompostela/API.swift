import Foundation
import SwiftUI
import CoreLocation

// Datos del Worker (los mismos que usa la app de Android)
enum API {
    static let base = URL(string: "https://bus-compostela.lucasquintas237.workers.dev/santiago/api/")!

    static func get<T: Decodable>(_ path: String, as: T.Type = T.self) async throws -> T {
        let url = URL(string: path, relativeTo: base)!
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

struct Coord: Decodable, Hashable { let latitud: Double; let longitud: Double }

struct Linea: Decodable, Identifiable, Hashable {
    let id: Int
    let sinoptico: String
    let nombre: String
    let estilo: String?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
}

struct Llegada: Decodable, Identifiable, Hashable {
    let id: Int
    let sinoptico: String
    let nombre: String
    let estilo: String?
    let minutosProximoPaso: Int?
    let siguientes: [Int]?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
}

struct Parada: Decodable, Identifiable, Hashable {
    let id: Int
    let nombre: String
    let coordenadas: Coord
    let lineas: [Llegada]?
    let distancia: Double?
    let actualizado: String?
    let desfasado: Bool?
}

struct ParadaCorta: Decodable, Identifiable, Hashable {
    let id: Int
    let nombre: String
    let coordenadas: Coord
    let distancia: Double?
}

struct Vehiculo: Decodable, Hashable {
    let lineaId: Int
    let sinoptico: String
    let estilo: String?
    let lat: Double
    let lon: Double
    let rumbo: Double?
    var color: Color { Color(hex: estilo ?? "#607d8b") }
    var coord: CLLocationCoordinate2D { .init(latitude: lat, longitude: lon) }
}

struct Incidencia: Decodable, Identifiable, Hashable {
    var id: String { titulo + (fecha ?? "") }
    let titulo: String
    let texto: String?
    let fecha: String?
}

private func rgb(_ hex: String) -> (Double, Double, Double) {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    let v = UInt64(s, radix: 16) ?? 0x607d8b
    return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
}
extension Color {
    init(hex: String) { let (r, g, b) = rgb(hex); self.init(red: r, green: g, blue: b) }
    /// Texto que se lee sobre ese color: blanco o casi negro, el de más contraste (como en Android)
    static func sobre(_ hex: String?) -> Color {
        let (r, g, b) = rgb(hex ?? "#607d8b")
        let lin = { (v: Double) in v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let L = 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
        return 1.05 / (L + 0.05) >= (L + 0.05) / 0.05 ? .white : Color(white: 0.08)
    }
}

// Favoritas guardadas en el iPhone
@MainActor final class Favoritas: ObservableObject {
    @Published var ids: [Int] { didSet { UserDefaults.standard.set(ids, forKey: "favs") } }
    init() { ids = UserDefaults.standard.array(forKey: "favs") as? [Int] ?? [661, 409] }
    func toggle(_ id: Int) { if let i = ids.firstIndex(of: id) { ids.remove(at: i) } else { ids.append(id) } }
    func has(_ id: Int) -> Bool { ids.contains(id) }
}

// Ubicación (en las capturas, una fija en Santiago)
@MainActor final class Ubicacion: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var coord: CLLocationCoordinate2D?
    private let lm = CLLocationManager()
    override init() {
        super.init()
        if Demo.on { coord = .init(latitude: 42.8783, longitude: -8.5445); return }
        lm.delegate = self
    }
    func pedir() { if Demo.on { return }; lm.requestWhenInUseAuthorization(); lm.requestLocation() }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        let c = l.last?.coordinate
        Task { @MainActor in self.coord = c }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        if m.authorizationStatus == .authorizedWhenInUse || m.authorizationStatus == .authorizedAlways { m.requestLocation() }
    }
}

// Modo de capturas: "-pantalla mapa" al lanzar desde GitHub Actions
enum Demo {
    static let pantalla: String? = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-pantalla"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()
    static var on: Bool { pantalla != nil }
}

func textoMin(_ m: Int?) -> String {
    guard let m else { return "—" }
    return m <= 0 ? "Ya" : "\(m) min"
}
