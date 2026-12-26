import Foundation
import ActivityKit
import AppIntents
import UserNotifications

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
        var retraso: Int = 0         // minutos más tarde de lo previsto al crear el aviso
        // opcionales: así se siguen leyendo las actividades que empezó una versión anterior de la app
        var otraVuelta: Bool?        // el bus aún está acabando un recorrido que no pasa por tu parada
        var enCabecera: Bool?        // está parado en tu parada (la primera de la línea) esperando su hora

        /// Está llegando de verdad. Que no le queden paradas no basta: también pasa si está acabando otra vuelta,
        /// si espera en la cabecera o si viene directo desde lejos
        var llegando: Bool {
            minutos <= 0 || (conGPS && quedan == 0 && minutos <= 2 && otraVuelta != true && enCabecera != true)
        }
    }
    var avisoId: String
    var paradaId: Int
    var lineaId: Int
    var parada: String
    var sinoptico: String
    var estilo: String
    var destino: String
}

/// "Cancelar aviso" desde la Dynamic Island o la pantalla bloqueada (sin abrir la app):
/// quita la notificación pendiente, cierra la actividad y avisa a la app si está abierta
struct CancelarAvisoIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Cancelar aviso"
    static let isDiscoverable = false
    @Parameter(title: "Aviso") var avisoId: String

    init() {}
    init(avisoId: String) { self.avisoId = avisoId }

    func perform() async throws -> some IntentResult {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [avisoId])
        // la lista guardada de avisos activos (la app la vuelve a leer al recibir el aviso de abajo)
        let d = UserDefaults.standard
        var quitados = d.stringArray(forKey: "avisosCancelados") ?? []
        quitados.append(avisoId)
        d.set(quitados, forKey: "avisosCancelados")
        for act in Activity<LlegadaAttributes>.activities where act.attributes.avisoId == avisoId {
            await act.end(nil, dismissalPolicy: .immediate)
        }
        await MainActor.run { NotificationCenter.default.post(name: .avisoCancelado, object: avisoId) }
        return .result()
    }
}

extension Notification.Name { static let avisoCancelado = Notification.Name("avisoCancelado") }
