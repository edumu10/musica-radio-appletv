import XCTest

/// Recorre Salón con el mando, como desde el sofá, y guarda capturas.
final class LanzadorTests: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        app.launch()
        // Sin el panel de casa, la app espera un poco antes de mostrar nada.
        XCTAssertTrue(card("Butaca").waitForExistence(timeout: 90), "No sale el lanzador")
        waitFocus("Butaca")
    }

    private func card(_ name: String) -> XCUIElement { app.buttons["tarjeta-" + name] }

    private func waitFocus(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let focused = expectation(for: NSPredicate(format: "hasFocus == true"), evaluatedWith: card(name))
        let result = XCTWaiter().wait(for: [focused], timeout: 15)
        if result != .completed { capture("fallo-foco-" + name) }
        XCTAssertEqual(result, .completed, "El foco no llega a \(name)", file: file, line: line)
    }

    private func press(_ button: XCUIRemote.Button, _ times: Int = 1) {
        for _ in 0..<times {
            remote.press(button)
            Thread.sleep(forTimeInterval: 1)
        }
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Pulsa Menu hasta volver a la tarjeta; más veces de las previstas, o salir de la app, es un fallo.
    private func back(to name: String, max: Int, file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<max {
            press(.menu)
            XCTAssertEqual(app.state, .runningForeground, "Menu ha salido de la app", file: file, line: line)
            if card(name).exists, card(name).isHittable { break }
        }
        waitFocus(name, file: file, line: line)
    }

    func testButacaYVuelta() {
        capture("1-lanzador")
        press(.select)
        XCTAssertTrue(app.tabBars.buttons["Mi lista"].waitForExistence(timeout: 30), "Butaca no se abre")
        Thread.sleep(forTimeInterval: 15)
        capture("2-butaca")
        // Desde el contenido: el primer Menu va a las pestañas y el segundo sale.
        press(.down)
        back(to: "Butaca", max: 3)
        // Se puede volver a entrar.
        press(.select)
        XCTAssertTrue(app.tabBars.buttons["Mi lista"].waitForExistence(timeout: 30))
        back(to: "Butaca", max: 3)
    }

    func testSeccionesYMas() {
        press(.right)
        waitFocus("Música")
        press(.select)
        Thread.sleep(forTimeInterval: 4)
        capture("3-musica")
        XCTAssertEqual(app.tabBars.count, 0, "Música no debe llevar barra de pestañas")
        back(to: "Música", max: 1)
        press(.down)
        press(.right, 3)
        waitFocus("Más")
        press(.select)
        XCTAssertTrue(card("Ajustes").waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        capture("4-mas")
        press(.select)
        Thread.sleep(forTimeInterval: 4)
        capture("5-inicio")
        back(to: "Inicio", max: 1)
        back(to: "Más", max: 1)
        // Al abrir de nuevo, el foco empieza en la última tarjeta usada.
        app.terminate()
        app.launch()
        XCTAssertTrue(card("Más").waitForExistence(timeout: 90))
        waitFocus("Más")
    }

    func testLaRadioSigueSonando() {
        press(.right, 2)
        waitFocus("Radio")
        press(.select)
        let station = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Café del Mar'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 10))
        for _ in 0..<12 where !station.hasFocus { press(.down) }
        XCTAssertTrue(station.hasFocus, "No se llega a la emisora")
        press(.select)
        let stop = app.buttons["⏹ Parar"]
        XCTAssertTrue(stop.waitForExistence(timeout: 15), "No sale la barra de reproducción")
        Thread.sleep(forTimeInterval: 5)
        capture("6-radio")
        back(to: "Radio", max: 1)
        XCTAssertTrue(stop.exists, "La barra no sigue en el lanzador")
        capture("7-lanzador-con-radio")
        // La barra se alcanza con el mando desde las tarjetas.
        press(.down, 2)
        XCTAssertFalse(card("Radio").hasFocus)
        press(.up, 2)
        // Y sigue al pasar por Butaca.
        for _ in 0..<4 where !card("Butaca").hasFocus { press(.left) }
        waitFocus("Butaca")
        press(.select)
        XCTAssertTrue(app.tabBars.buttons["Mi lista"].waitForExistence(timeout: 30))
        back(to: "Butaca", max: 3)
        XCTAssertTrue(stop.exists, "La radio se ha parado al pasar por Butaca")
    }
}
