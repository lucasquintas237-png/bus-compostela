import SwiftUI

/// Billetes, bonos y dónde recargar, copiado de bus.stela.gal/es/tarifas-bus (19/12/2026).
/// La recarga online la hace STELA en su web (bonobus.stela.gal): aquí solo se abre, la app no cobra ni guarda nada.
struct TarifasView: View {
    struct Precio: Identifiable { let nombre: String; let precio: String; var nota: String? = nil; var id: String { nombre } }
    static let precios: [Precio] = [
        Precio(nombre: "Billete ordinario", precio: "1,00 €"),
        Precio(nombre: "Billete escolar", precio: "0,55 €", nota: "Menores de 18 años"),
        Precio(nombre: "Bono ordinario", precio: "0,36 €", nota: "Por viaje, con la tarjeta monedero"),
        Precio(nombre: "Bono juvenil", precio: "0,20 €", nota: "De 15 a 17 años, por viaje"),
        Precio(nombre: "Bono infantil", precio: "Gratis", nota: "De 4 a 14 años"),
        Precio(nombre: "Bono mensual", precio: "15,60 €", nota: "Viajes ilimitados durante 30 días"),
    ]
    static let puntos: [(String, String)] = [
        ("Oficina de Stela Mobilidade", "Rúa do Hórreo, 71-73"),
        ("Kiosko Evangelina", "Rúa de Santiago de Chile, 3"),
        ("Estanco 25", "Rúa da República de El Salvador, 9"),
        ("Estanco Loterías Camiño Francés", "Av. do Camiño Francés, 4"),
        ("Cafetería Veggie Sue", "Rúa das Casas Reais, 24"),
        ("Estanco Paz Nogueira", "Rúa do Castiñeiriño, 20"),
        ("Cinderella Bazar", "Rúa da Choupana"),
        ("Lambonadas", "Rúa da Fonte de Santo Antonio, 1"),
        ("Estanco Doña Inés", "Rúa de Sánchez Freire, 90"),
        ("Estanco Pombo Seoane", "Rúa do Cruceiro da Coruña, 102"),
        ("Tienda Monbus Obradoiro", "Rúa de Diego Bernal, s/n"),
        ("Oficinas Tralusa / TUSSA", "Rúa da Pena Corveira, 14"),
        ("Taquilla Monbus", "Estación Intermodal, Rúa de Clara Campoamor"),
        ("Taquilla Monbus", "Aeropuerto Rosalía de Castro"),
        ("Oficina del Peregrino", "Rúa das Carretas, 29"),
    ]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section {
                Link(destination: URL(string: "https://bonobus.stela.gal/es/acceder")!) {
                    HStack(spacing: 12) {
                        Image(systemName: "creditcard.fill").font(.title2).foregroundStyle(Color.accentColor).frame(width: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Recargar el bono online").font(.headline).foregroundStyle(.primary)
                            Text("En la web oficial de STELA. De 5 € a 50 € por recarga").font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("También se recarga en el propio bus (ordinario, juvenil y mensual) y en los puntos de venta de abajo")
            }

            Section("Precios") {
                ForEach(Self.precios) { p in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.nombre)
                            if let n = p.nota { Text(n).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer(minLength: 8)
                        Text(p.precio).font(.body.weight(.semibold)).monospacedDigit()
                    }
                }
            }

            Section {
                Label("Transbordo gratis durante 60 min con el bono ordinario y el juvenil", systemImage: "arrow.triangle.swap")
                Label("El mensual cuenta 30 días desde que lo validas por primera vez", systemImage: "calendar")
                Label("El bono infantil se pide en la oficina de Rúa do Hórreo o en los puntos de venta", systemImage: "figure.and.child.holdinghands")
            } header: { Text("Bueno saber") }
            .font(.subheadline)

            Section("Dónde comprar o recargar") {
                ForEach(Array(Self.puntos.enumerated()), id: \.offset) { _, x in
                    Link(destination: URL(string: "https://maps.apple.com/?q=" + "\(x.0), \(x.1), Santiago de Compostela".addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!)!) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(x.0).foregroundStyle(.primary)
                                Text(x.1).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "map").foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section {
                Link(destination: URL(string: "tel:900100209")!) { Label("900 100 209", systemImage: "phone") }
                Link(destination: URL(string: "https://bus.stela.gal/es/tarifas-bus/")!) { Label("Ver en bus.stela.gal", systemImage: "safari") }
            } header: { Text("Atención de STELA") } footer: {
                Text("Lunes a viernes de 8:00 a 20:00 y sábados de 10:00 a 14:00. Precios de la web de STELA en diciembre de 2026")
            }
        }
        .navigationTitle("Billetes y bonos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !Demo.on { ToolbarItem(placement: .confirmationAction) { Button("Hecho") { dismiss() } } } }
    }
}
