import CoreSpotlight
import UniformTypeIdentifiers

// MARK: - Spotlight: busca "Praza de Galicia" o "parada 409" desde la pantalla de inicio y abre la parada

enum Spotlight {
    private static let clave = "spotlight.paradas"

    /// indexa las paradas una vez (y de nuevo si cambia su número); tarda poco y no gasta red
    static func indexar(_ paradas: [ParadaCorta]) async {
        guard !paradas.isEmpty, UserDefaults.standard.integer(forKey: clave) != paradas.count else { return }
        let items = paradas.map { p -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: .content)
            a.title = p.nombre
            let ls = (p.lineas ?? []).map(\.sinoptico)
            a.contentDescription = "Parada nº \(p.id)" + (ls.isEmpty ? "" : " · " + ls.joined(separator: ", "))
            a.keywords = ["bus", "parada", "\(p.id)", "parada \(p.id)"] + ls
            a.latitude = NSNumber(value: p.coordenadas.latitud)
            a.longitude = NSNumber(value: p.coordenadas.longitud)
            a.supportsNavigation = true
            return CSSearchableItem(uniqueIdentifier: "parada/\(p.id)", domainIdentifier: "paradas", attributeSet: a)
        }
        let indice = CSSearchableIndex.default()
        do {
            try await indice.deleteSearchableItems(withDomainIdentifiers: ["paradas"])
            try await indice.indexSearchableItems(items)
            UserDefaults.standard.set(paradas.count, forKey: clave)
        } catch {}
    }

    /// al tocar un resultado de Spotlight: el identificador es "parada/409"
    static func url(_ act: NSUserActivity) -> URL? {
        guard let id = act.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        return URL(string: "buscompostela://\(id)")
    }
}
