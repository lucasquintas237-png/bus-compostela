import Foundation
import ActivityKit

/// Actividad en directo de "Avisarme": la cuenta atrás hasta que llega tu bus, en la pantalla bloqueada y la Dynamic Island
struct LlegadaAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var llega: Date          // hora estimada de llegada a tu parada
        var avisar: Date         // cuándo sonará el aviso
        var minutos: Int
    }
    var paradaId: Int
    var parada: String
    var sinoptico: String
    var estilo: String
    var destino: String
}
