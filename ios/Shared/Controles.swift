import AppIntents
import Foundation

// Botones del Centro de Control (y del botón de Acción): abren la app en Casa, Trabajo o Paradas cerca.
// El intent está en la app y en el widget a la vez, como pide iOS para que un control pueda abrir la app.

enum Enlace {
    /// lo pone la app al arrancar; si el control llega antes, el enlace espera en `pendiente`
    @MainActor static var abrir: ((URL) -> Void)?
    @MainActor static var pendiente: URL?
    @MainActor static func ir(_ ruta: String) {
        guard let u = URL(string: "buscompostela://\(ruta)") else { return }
        if let abrir { abrir(u) } else { pendiente = u }
    }
}

struct AbrirDesdeControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Abrir Bus Compostela"
    static let openAppWhenRun = true
    static let isDiscoverable = false
    @Parameter(title: "Destino") var destino: String
    init() { destino = "favoritas" }
    init(_ d: String) { destino = d }
    @MainActor func perform() async throws -> some IntentResult {
        Enlace.ir(destino)
        return .result()
    }
}
