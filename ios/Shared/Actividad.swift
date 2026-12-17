import Foundation
import ActivityKit

/// Actividad en directo de "Avisarme": la cuenta atrás hasta que llega tu bus y por dónde va,
/// en la pantalla bloqueada y la Dynamic Island
struct LlegadaAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var llega: Date              // hora estimada de llegada a tu parada
        var avisar: Date             // cuándo sonará el aviso
        var minutos: Int
        var desde: Date              // cuando empezó a contar (para la barra que avanza sola)
        var conGPS: Bool             // la posición viene del GPS real del bus
        var quedan: Int              // paradas que le quedan hasta la tuya
        var siguientes: [String]     // nombres de las próximas paradas (como mucho 4)
        var avance: Double           // 0…1: dónde va el bus entre donde estaba al empezar y tu parada
        var actualizado: Date
    }
    var paradaId: Int
    var lineaId: Int
    var parada: String
    var sinoptico: String
    var estilo: String
    var destino: String
}
