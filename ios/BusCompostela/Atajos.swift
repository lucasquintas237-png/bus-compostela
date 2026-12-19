import AppIntents
import SwiftUI

// Accesos directos (Siri, Atajos y el botón de acción), como los de mantener pulsado el icono en Android

struct AbrirParadaIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir una parada"
    static let description = IntentDescription("Abre Bus Compostela en los próximos buses de una parada")
    static let openAppWhenRun = true
    @Parameter(title: "Número de parada") var parada: Int
    @MainActor func perform() async throws -> some IntentResult {
        Alertas.shared.nav?.abrir(url: URL(string: "buscompostela://parada/\(parada)")!)
        return .result()
    }
}

struct AbrirMapaIntent: AppIntent {
    static let title: LocalizedStringResource = "Ver los buses en el mapa"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        Alertas.shared.nav?.verEnMapa()
        return .result()
    }
}

struct AbrirCercaIntent: AppIntent {
    static let title: LocalizedStringResource = "Paradas cerca de mí"
    static let openAppWhenRun = true
    @MainActor func perform() async throws -> some IntentResult {
        Alertas.shared.nav?.abrir(url: URL(string: "buscompostela://cerca")!)
        return .result()
    }
}

/// Pregunta a Siri sin abrir la app: "¿Cuándo pasa el bus por la parada 409?"
struct ProximosBusesIntent: AppIntent {
    static let title: LocalizedStringResource = "Próximos buses en una parada"
    @Parameter(title: "Número de parada") var parada: Int
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let p = try await API.get("paradas/\(parada)", as: Parada.self)
        let ls = (p.lineas ?? []).sorted { $0.min < $1.min }.prefix(3)
        if ls.isEmpty { return .result(dialog: "Ahora no hay buses previstos en \(p.nombre)") }
        let t = ls.map { "el \($0.sinoptico) \($0.min <= 0 ? "está llegando" : "en \($0.min) minutos")" }.joined(separator: ", ")
        return .result(dialog: "En \(p.nombre): \(t)")
    }
}

struct Atajos: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: VolverACasaIntent(), phrases: ["Volver a casa con \(.applicationName)", "Bus a casa en \(.applicationName)"],
                    shortTitle: "Volver a casa", systemImageName: "house.fill")
        AppShortcut(intent: IrAlTrabajoIntent(), phrases: ["Ir al trabajo con \(.applicationName)", "Bus al trabajo en \(.applicationName)"],
                    shortTitle: "Ir al trabajo", systemImageName: "briefcase.fill")
        AppShortcut(intent: AbrirMapaIntent(), phrases: ["Buses en el mapa en \(.applicationName)", "Mapa de \(.applicationName)"],
                    shortTitle: "Mapa", systemImageName: "map")
        AppShortcut(intent: AbrirCercaIntent(), phrases: ["Paradas cerca de mí en \(.applicationName)"],
                    shortTitle: "Cerca de mí", systemImageName: "location")
        AppShortcut(intent: ProximosBusesIntent(), phrases: ["Próximos buses en \(.applicationName)", "¿Cuándo pasa el bus? \(.applicationName)"],
                    shortTitle: "Próximos buses", systemImageName: "bus")
    }
}
