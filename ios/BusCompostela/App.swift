import SwiftUI

@main
struct BusCompostelaApp: App {
    @StateObject private var favs = Favoritas()
    @StateObject private var ubi = Ubicacion()
    var body: some Scene {
        WindowGroup {
            Raiz()
                .environmentObject(favs)
                .environmentObject(ubi)
        }
    }
}

enum Pestana: Hashable { case favoritas, cerca, mapa, lineas, avisos }

struct Raiz: View {
    @State private var tab: Pestana = {
        switch Demo.pantalla {
        case "cerca": return .cerca
        case "mapa": return .mapa
        case "lineas", "linea": return .lineas
        case "avisos": return .avisos
        default: return .favoritas
        }
    }()
    @State private var favPath: [Int] = Demo.pantalla == "parada" ? [661] : []
    var body: some View {
        TabView(selection: $tab) {
            NavigationStack(path: $favPath) { FavoritasView() }
                .tabItem { Label("Favoritas", systemImage: "star.fill") }.tag(Pestana.favoritas)
            NavigationStack { CercaView() }
                .tabItem { Label("Cerca", systemImage: "location.fill") }.tag(Pestana.cerca)
            MapaView()
                .tabItem { Label("Mapa", systemImage: "map.fill") }.tag(Pestana.mapa)
            NavigationStack { LineasView() }
                .tabItem { Label("Líneas", systemImage: "bus.fill") }.tag(Pestana.lineas)
            NavigationStack { AvisosView() }
                .tabItem { Label("Avisos", systemImage: "exclamationmark.bubble.fill") }.tag(Pestana.avisos)
        }
        .tint(Color(hex: "#c8102e"))
    }
}
