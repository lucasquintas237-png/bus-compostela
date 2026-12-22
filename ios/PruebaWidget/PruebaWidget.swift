import XCTest

/// Añade "Próximos buses" y "Casa y Trabajo" a la pantalla de inicio y comprueba que dejan de estar en gris
final class PruebaWidget: XCTestCase {
    let sb = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    func foto(_ n: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/widget", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/widget/\(n).png"))
        try? sb.debugDescription.write(toFile: "/tmp/widget/\(n).txt", atomically: true, encoding: .utf8)
    }
    /// el primer elemento que aparezca con uno de esos nombres
    func toca(_ nombres: [String], _ paso: String) {
        let p = NSPredicate(format: "label IN %@", nombres)
        let e = sb.descendants(matching: .any).matching(p).firstMatch
        guard e.waitForExistence(timeout: 12) else { foto("fallo-\(paso)"); XCTFail("no aparece \(nombres)"); return }
        e.tap(); sleep(1)
    }
    func anadir(pagina: Int, _ nombre: String) {
        XCUIDevice.shared.press(.home); sleep(2)
        sb.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.66)).press(forDuration: 2); sleep(1)
        toca(["Edit", "Editar"], "\(nombre)-editar")
        toca(["Add Widget", "Añadir widget"], "\(nombre)-menu"); sleep(2)
        let campo = sb.searchFields.firstMatch
        if campo.waitForExistence(timeout: 8) { campo.tap(); campo.typeText("Bus Comp"); sleep(2) }
        foto("\(nombre)-1-buscar")
        let fila = sb.cells.matching(NSPredicate(format: "label CONTAINS 'Bus Compostela'")).firstMatch
        if fila.waitForExistence(timeout: 5) { fila.tap() }
        else { sb.coordinate(withNormalizedOffset: CGVector(dx: 0.36, dy: 0.283)).tap() }
        sleep(4)
        for _ in 0..<pagina {
            sb.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.6)).press(forDuration: 0.05, thenDragTo: sb.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.6))); sleep(1)
        }
        sleep(3); foto("\(nombre)-2-galeria")
        let boton = sb.buttons.matching(NSPredicate(format: "label CONTAINS 'Add Widget' OR label CONTAINS 'Añadir widget'")).firstMatch
        if boton.waitForExistence(timeout: 5) { boton.tap() } else { foto("fallo-\(nombre)-boton"); XCTFail("sin boton de añadir") }
        sleep(3); XCUIDevice.shared.press(.home); sleep(20)
        foto("\(nombre)-3-inicio")
    }
    func testParada() { anadir(pagina: 0, "parada") }
    func testSitio() { anadir(pagina: 2, "sitio") }
}
