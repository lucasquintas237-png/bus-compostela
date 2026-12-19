import AppIntents
import SwiftUI
import WidgetKit

// MARK: - Controles del Centro de Control, la pantalla bloqueada y el botón de Acción (iOS 18)

struct ControlCasa: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.buscompostela.ios.control.casa") {
            ControlWidgetButton(action: AbrirDesdeControlIntent("casa")) {
                Label("Volver a casa", systemImage: "house.fill")
            }
        }
        .displayName("Volver a casa")
        .description("El mejor bus para ir a casa desde donde estás")
    }
}

struct ControlTrabajo: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.buscompostela.ios.control.trabajo") {
            ControlWidgetButton(action: AbrirDesdeControlIntent("trabajo")) {
                Label("Ir al trabajo", systemImage: "briefcase.fill")
            }
        }
        .displayName("Ir al trabajo")
        .description("El mejor bus para ir al trabajo desde donde estás")
    }
}

struct ControlCerca: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "app.buscompostela.ios.control.cerca") {
            ControlWidgetButton(action: AbrirDesdeControlIntent("cerca")) {
                Label("Paradas cerca", systemImage: "bus.fill")
            }
        }
        .displayName("Paradas cerca")
        .description("Los próximos buses en las paradas que tienes al lado")
    }
}
