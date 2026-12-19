import SwiftUI
import CoreLocation
import MapKit

// MARK: - Ajustes (los mismos que en Android, salvo los propios de la barra de Android)

enum Tema: String, CaseIterable { case sistema, claro, oscuro
    var nombre: String { ["sistema": "Sistema", "claro": "Claro", "oscuro": "Oscuro"][rawValue]! }
    var esquema: ColorScheme? { self == .claro ? .light : self == .oscuro ? .dark : nil }
}
enum Movimiento: String, CaseIterable { case sistema, normal, reducido
    var nombre: String { ["sistema": "Sistema", "normal": "Normales", "reducido": "Reducidas"][rawValue]! }
}
enum Inicio: String, CaseIterable { case favoritas, cerca, mapa
    var nombre: String { ["favoritas": "Favoritas", "cerca": "Paradas cerca", "mapa": "Mapa"][rawValue]! }
}
enum Idioma: String, CaseIterable { case es, gl, en
    var nombre: String { ["es": "Español", "gl": "Galego", "en": "English"][rawValue]! }
}

@MainActor final class Ajustes: ObservableObject {
    @AppStorage("tema") var tema: Tema = .sistema
    @AppStorage("movimiento") var movimiento: Movimiento = .sistema
    @AppStorage("inicio") var inicio: Inicio = .favoritas
    @AppStorage("idioma") var idioma: Idioma = .es
    @AppStorage("simple") var simple = false
    @AppStorage("refresco") var refresco = 30          // segundos entre actualizaciones de tiempos
    @AppStorage("avisoMin") var avisoMin = 5            // minutos por defecto de "Avisarme"
    @AppStorage("desvios") var desvios = false          // vigilar desvíos de las líneas de tus favoritas
    @AppStorage("verParadas") var verParadas = true     // paradas en el mapa

    func reducirMovimiento(_ sistema: Bool) -> Bool { movimiento == .reducido || simple || (movimiento == .sistema && sistema) }
}

// MARK: - Favoritas (con nombre propio opcional y orden)

struct Favorita: Codable, Identifiable, Hashable { let id: Int; var nombre: String; var alias: String? = nil
    var titulo: String { (alias?.isEmpty == false ? alias : nil) ?? nombre }
}

@MainActor final class Favoritas: ObservableObject {
    @Published var lista: [Favorita] { didSet { guardar() } }
    private let clave = "favoritas2"
    init() {
        if let d = UserDefaults.standard.data(forKey: clave), let l = try? JSONDecoder().decode([Favorita].self, from: d) { lista = l }
        else if let viejos = UserDefaults.standard.array(forKey: "favs") as? [Int] { lista = viejos.map { Favorita(id: $0, nombre: "Parada \($0)") } }
        else { lista = Demo.on ? [Favorita(id: 661, nombre: "Virxe da Cerca (Praza de abastos 2)"), Favorita(id: 409, nombre: "Praza de Galicia")] : [] }
    }
    private func guardar() {
        if let d = try? JSONEncoder().encode(lista) { UserDefaults.standard.set(d, forKey: clave) }
        Compartido.guardarFavoritas(lista)
    }
    func tiene(_ id: Int) -> Bool { lista.contains { $0.id == id } }
    func alternar(_ id: Int, nombre: String) {
        if let i = lista.firstIndex(where: { $0.id == id }) { lista.remove(at: i) } else { lista.append(Favorita(id: id, nombre: nombre)) }
    }
    func renombrar(_ id: Int, _ alias: String) { if let i = lista.firstIndex(where: { $0.id == id }) { lista[i].alias = alias } }
    func actualizarNombre(_ id: Int, _ nombre: String) { if let i = lista.firstIndex(where: { $0.id == id }), lista[i].nombre != nombre { lista[i].nombre = nombre } }
}

/// La cuenta gratuita de Apple no permite grupos de apps: el widget pide sus datos él mismo al Worker
enum Compartido { static func guardarFavoritas(_ l: [Favorita]) { UserDefaults.standard.set(l.map(\.id), forKey: "favIds") } }

// MARK: - Ubicación

@MainActor final class Ubicacion: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var coord: CLLocationCoordinate2D?
    @Published var denegada = false
    private let lm = CLLocationManager()
    override init() {
        super.init()
        if Demo.on { coord = .init(latitude: 42.8783, longitude: -8.5445); return }
        lm.delegate = self
        lm.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if lm.authorizationStatus == .authorizedWhenInUse || lm.authorizationStatus == .authorizedAlways { lm.startUpdatingLocation() }
    }
    func pedir() {
        if Demo.on { return }
        switch lm.authorizationStatus {
        case .notDetermined: lm.requestWhenInUseAuthorization()
        case .denied, .restricted: denegada = true
        default: lm.startUpdatingLocation()
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didUpdateLocations l: [CLLocation]) {
        guard let c = l.last?.coordinate else { return }
        Task { @MainActor in
            if let o = self.coord, CLLocation(latitude: o.latitude, longitude: o.longitude).distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude)) < 15 { return }
            self.coord = c
        }
    }
    nonisolated func locationManager(_ m: CLLocationManager, didFailWithError e: Error) {}
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        Task { @MainActor in
            self.denegada = s == .denied || s == .restricted
            if s == .authorizedWhenInUse || s == .authorizedAlways { m.startUpdatingLocation() }
        }
    }
}

// MARK: - Datos que casi no cambian (paradas y líneas), guardados un día

@MainActor final class Red: ObservableObject {
    static let shared = Red()
    @Published var lineas: [Linea] = []
    @Published var paradas: [ParadaCorta] = []
    private var cargando = false

    func cargar(forzar: Bool = false) async {
        if cargando || (!forzar && !lineas.isEmpty && !paradas.isEmpty) { return }
        cargando = true; defer { cargando = false }
        let f = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let fl = f.appendingPathComponent("lineas.json"), fp = f.appendingPathComponent("paradas2.json")
        let fresco = { (u: URL) -> Bool in
            guard !forzar, let a = try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date else { return false }
            return Date().timeIntervalSince(a) < 86400
        }
        if fresco(fl), let d = try? Data(contentsOf: fl), let l = try? JSONDecoder().decode([Linea].self, from: d) { lineas = l }
        else if let l = try? await API.get("lineas", as: [Linea].self) { lineas = Self.ordenar(l); try? JSONEncoder().encode(lineas).write(to: fl) }
        if fresco(fp), let d = try? Data(contentsOf: fp), let p = try? JSONDecoder().decode([ParadaCorta].self, from: d) { paradas = p }
        else if let p = try? await API.get("paradas", as: [ParadaCorta].self) { paradas = p; try? JSONEncoder().encode(p).write(to: fp) }
    }
    func borrarCache() async {
        let f = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for n in ["lineas.json", "paradas.json", "paradas2.json"] { try? FileManager.default.removeItem(at: f.appendingPathComponent(n)) }
        URLCache.shared.removeAllCachedResponses()
        await cargar(forzar: true)
    }
    func linea(_ sinoptico: String) -> Linea? { lineas.first { $0.sinoptico == sinoptico } }
    func linea(id: Int) -> Linea? { lineas.first { $0.id == id } }

    static func ordenar(_ l: [Linea]) -> [Linea] {
        let rango: (TipoLinea) -> Int = { [.urbana: 0, .circular: 1, .rural: 2, .otra: 3][$0]! }
        let num: (String) -> Int = { Int($0.filter(\.isNumber)) ?? 0 }
        return l.sorted { (rango($0.tipo), num($0.sinoptico), $0.sinoptico) < (rango($1.tipo), num($1.sinoptico), $1.sinoptico) }
    }
}

// MARK: - Navegación entre pestañas y pantallas

enum Pestana: Hashable { case favoritas, cerca, mapa, lineas, avisos, buscar }

enum Destino: Hashable {
    case parada(Int)
    case linea(Linea)
    case dondeVa(parada: Int, linea: Int)
    case comoLlegar(Int)
    case interurbano
    case viajesX(LugarX, LugarX, Date)
    case salidasX(LugarX)
    case ajustes
    case planificar(Lugar?)
    case opcion(Opcion, Lugar, Lugar)
}

@MainActor final class Navegacion: ObservableObject {
    @Published var pestana: Pestana = .favoritas
    @Published var rutas: [Pestana: [Destino]] = [:]
    /// filtro del mapa (una línea) o parada que enseñar en el mapa
    @Published var mapaLinea: Int?
    @Published var mapaParada: Int?

    func ruta(_ p: Pestana) -> Binding<[Destino]> {
        Binding(get: { self.rutas[p] ?? [] }, set: { self.rutas[p] = $0 })
    }
    func ir(_ d: Destino) { rutas[pestana, default: []].append(d) }
    func abrir(_ d: Destino, en p: Pestana) { pestana = p; rutas[p] = [d] }
    func verEnMapa(parada: Int? = nil, linea: Int? = nil) {
        // en modo simple no hay mapa: la parada se abre en su ficha y la línea en la suya
        if UserDefaults.standard.bool(forKey: "simple") {
            if let parada { ir(.parada(parada)) } else if let l = linea.flatMap({ Red.shared.linea(id: $0) }) { ir(.linea(l)) } else { pestana = .buscar }
            return
        }
        mapaParada = parada; mapaLinea = linea; pestana = .mapa; rutas[.mapa] = []
    }

    /// enlaces buscompostela://parada/661, …/linea/5, …/mapa, …/cerca (widget, accesos directos y avisos)
    func abrir(url: URL) {
        guard url.scheme == "buscompostela" else { return }
        let partes = [url.host ?? ""] + url.pathComponents.filter { $0 != "/" }
        switch partes.first {
        case "parada": if let id = partes.dropFirst().first.flatMap({ Int($0) }) { abrir(.parada(id), en: .favoritas) }
        case "mapa": verEnMapa()
        case "cerca": pestana = .buscar; rutas[.buscar] = []
        case "avisos": pestana = .avisos
        case "casa", "trabajo":
            // con el sitio guardado, Cómo ir hasta allí; sin él, Favoritas, donde se añade
            if let s = MiSitio(rawValue: partes[0]), let l = MisSitios.shared[s] { abrir(.planificar(l), en: .favoritas) }
            else { pestana = .favoritas; rutas[.favoritas] = [] }
        case "dondeva":
            let n = partes.dropFirst().compactMap { Int($0) }
            if n.count == 2 { abrir(.dondeVa(parada: n[0], linea: n[1]), en: .favoritas) }
        case "linea":
            if let id = partes.dropFirst().first.flatMap({ Int($0) }), let l = Red.shared.linea(id: id) { abrir(.linea(l), en: .lineas) }
        default: break
        }
    }
}

// Modo de capturas para GitHub Actions: "-pantalla mapa"
enum Demo {
    static let pantalla: String? = {
        let a = ProcessInfo.processInfo.arguments
        if let i = a.firstIndex(of: "-pantalla"), i + 1 < a.count { return a[i + 1] }
        return nil
    }()
    static var on: Bool { pantalla != nil }
}
