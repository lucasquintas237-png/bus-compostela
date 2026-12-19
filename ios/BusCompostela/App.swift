import SwiftUI
import BackgroundTasks
import CoreSpotlight

@main
struct BusCompostelaApp: App {
    @UIApplicationDelegateAdaptor(Delegado.self) var delegado
    @StateObject private var ajustes = Ajustes()
    @StateObject private var favs = Favoritas()
    @StateObject private var ubi = Ubicacion()
    @StateObject private var nav = Navegacion()
    @StateObject private var red = Red.shared
    @StateObject private var alertas = Alertas.shared
    @Environment(\.scenePhase) private var fase

    var body: some Scene {
        WindowGroup {
            Group {
                if Demo.pantalla == "isla" { IslaDemo() }
                else if Demo.pantalla == "tarifas" { NavigationStack { TarifasView() } }
                else { Raiz() }
            }
                .environmentObject(ajustes).environmentObject(favs).environmentObject(ubi)
                .environmentObject(nav).environmentObject(red).environmentObject(alertas)
                .preferredColorScheme(ajustes.tema.esquema)
                .dynamicTypeSize(ajustes.simple ? .xLarge ... .accessibility3 : .xSmall ... .accessibility5)
                .onOpenURL { nav.abrir(url: $0) }
                .onContinueUserActivity(CSSearchableItemActionType) { a in if let u = Spotlight.url(a) { nav.abrir(url: u) } }
                .task {
                    await red.cargar()
                    Alertas.shared.nav = nav
                    if let p = Demo.pantalla { Raiz.demo(p, nav: nav, red: red) }
                    else if nav.rutas.isEmpty {
                        nav.pestana = ajustes.inicio == .mapa && !ajustes.simple ? .mapa : ajustes.inicio == .cerca ? .buscar : .favoritas
                    }
                    // controles del Centro de Control: si llegaron antes de que la app estuviera lista, se abren ahora
                    Enlace.abrir = { nav.abrir(url: $0) }
                    if let u = Enlace.pendiente { Enlace.pendiente = nil; nav.abrir(url: u) }
                    if Demo.pantalla == nil { await Spotlight.indexar(red.paradas) }
                }
        }
        .onChange(of: fase) { _, f in
            if f == .background { Segundo.programar(ajustes: ajustes) }
            if f == .active { Task { await alertas.revisar() } }
        }
    }
}

final class Delegado: NSObject, UIApplicationDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions o: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = Alertas.shared
        Segundo.registrar()
        return true
    }
}

struct Raiz: View {
    @EnvironmentObject var nav: Navegacion
    @EnvironmentObject var ubi: Ubicacion
    @ObservedObject private var enBus = EnBus.shared
    @EnvironmentObject var ajustes: Ajustes
    @EnvironmentObject var alertas: Alertas
    @Environment(\.accessibilityReduceMotion) private var rmSistema
    @State private var avisosActivos = 0

    var body: some View {
        TabView(selection: $nav.pestana) {
            Tab("Favoritas", systemImage: "star.fill", value: Pestana.favoritas) { pila(.favoritas) { FavoritasView() } }
            if !ajustes.simple {
                Tab("Mapa", systemImage: "map.fill", value: Pestana.mapa) { MapaView() }
            }
            Tab("Líneas", systemImage: "bus.fill", value: Pestana.lineas) { pila(.lineas) { LineasView() } }
            Tab("Avisos", systemImage: "exclamationmark.bubble.fill", value: Pestana.avisos) { pila(.avisos) { AvisosView(activos: $avisosActivos) } }
                .badge(avisosActivos)
            // la lupa separada de la barra, como en las apps de Apple: buscar paradas por nombre o número y líneas
            Tab("Buscar", systemImage: "magnifyingglass", value: Pestana.buscar, role: .search) { pila(.buscar) { BuscarView() } }
        }
        // color de acento del sistema: el rojo de STELA solo donde importa (en directo, avisos, tu destino)
        // Ajustes › Animaciones (y el modo simple): sin animaciones de verdad, no solo en el texto del ajuste
        .transaction { if ajustes.reducirMovimiento(rmSistema) { $0.disablesAnimations = true; $0.animation = nil } }
        .task {
            // el antiguo diario de "Tu año en bus" (solo estaba en este iPhone): ya no se usa, se borra
            let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            try? FileManager.default.removeItem(at: d.appendingPathComponent("diario.json"))
        }
        .task {
            // número de incidencias en la pestaña Avisos
            if let i = try? await API.get("incidencias?lang=\(ajustes.idioma.rawValue)", as: [Incidencia].self) { avisosActivos = i.count }
        }
        .sheet(item: $alertas.pidiendo) { p in AvisarmeView(pedido: p) }
        // ¿vas montado en un bus? tarjeta encima de las pestañas, como el reproductor de Música
        .overlay(alignment: .bottom) { TarjetaEnBus().padding(.bottom, 74) }
        .animation(.spring(duration: 0.4), value: enBus.viaje?.lineaId)
        .task { await EnBus.shared.vigilar(ubi) }
        .task {
            // con un aviso activo y la app abierta, la actividad en directo se actualiza con el GPS del bus cada 20 s
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if !alertas.activos.isEmpty { await alertas.revisar() }
            }
        }
    }

    func pila<V: View>(_ p: Pestana, @ViewBuilder _ v: () -> V) -> some View {
        NavigationStack(path: nav.ruta(p)) {
            v().navigationDestination(for: Destino.self) { destino($0) }
        }
    }

    @ViewBuilder func destino(_ d: Destino) -> some View { PantallaDestino(d: d) }

    static func demo(_ p: String, nav: Navegacion, red: Red) {
        switch p {
        case "parada": nav.abrir(.parada(661), en: .favoritas)
        case "cerca": nav.pestana = .buscar
        case "mapa": nav.pestana = .mapa
        case "lineas": nav.pestana = .lineas
        case "linea": if let l = red.linea("L5") { nav.abrir(.linea(l), en: .lineas) }
        case "avisos": nav.pestana = .avisos
        case "mapabus", "mapabusparada": nav.pestana = .mapa
        case "buscar": nav.pestana = .buscar
        case "ajustes": nav.abrir(.ajustes, en: .favoritas)
        case "dondeva": nav.abrir(.dondeVa(parada: 409, linea: 5), en: .favoritas)
        case "comollegar": nav.abrir(.comoLlegar(409), en: .favoritas)
        case "interurbano": nav.abrir(.interurbano, en: .lineas)
        case "comoir": nav.abrir(.planificar(Lugar(nombre: "Hospital Clínico", lat: 42.8698, lon: -8.5653)), en: .buscar)
        case "aviso": nav.abrir(.dondeVa(parada: 409, linea: 5), en: .favoritas); Task { await Alertas.shared.demo() }
        default: nav.pestana = .favoritas
        }
    }
}

/// Todas las pantallas a las que se puede ir, en cualquier pestaña (también en la del Mapa)
struct PantallaDestino: View {
    let d: Destino
    var body: some View {
        switch d {
        case .parada(let id): ParadaView(id: id)
        case .linea(let l): LineaView(linea: l)
        case .dondeVa(let p, let l): DondeVaView(paradaId: p, lineaId: l)
        case .comoLlegar(let p): ComoLlegarView(paradaId: p)
        case .interurbano: InterurbanoView()
        case .viajesX(let o, let de, let f): ViajesXView(origen: o, destino: de, fecha: f)
        case .salidasX(let p): SalidasXView(parada: p)
        case .ajustes: AjustesView()
        case .planificar(let x): PlanificarView(destinoInicial: x)
        case .opcion(let op, let o, let x): OpcionView(op: op, origen: o, destino: x)
        }
    }
}

/// Botones comunes de la barra: buscar y ajustes
struct BarraComun: ViewModifier {
    @EnvironmentObject var nav: Navegacion
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { nav.ir(.ajustes) } label: { Image(systemName: "gearshape") }.accessibilityLabel("Ajustes")
            }
        }
    }
}
extension View { func barraComun() -> some View { modifier(BarraComun()) } }
