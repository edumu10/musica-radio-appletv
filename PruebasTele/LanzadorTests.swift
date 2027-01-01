import XCTest

/// Recorre Salón con el mando, como desde el sofá, y guarda capturas.
final class LanzadorTests: XCTestCase {
    private let app = XCUIApplication()
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        // Cada prueba empieza en Butaca, sin depender de lo que abrió la anterior.
        app.launchArguments = ["-lastCard", "Butaca"]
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

    /// Sin tarjeta anterior, el foco empieza en FooTube, arriba a la izquierda.
    func testFooTubeYVuelta() {
        app.terminate()
        app.launchArguments = ["-lastCard", "", "-AppleLanguages", "(es)", "-AppleLocale", "es_ES"]
        app.launch()
        XCTAssertTrue(card("FooTube").waitForExistence(timeout: 90))
        waitFocus("FooTube")
        press(.select)
        // En español: los textos de FooTube salen de la app principal.
        XCTAssertTrue(app.tabBars.buttons["Suscripciones"].waitForExistence(timeout: 30), "FooTube no se abre")
        Thread.sleep(forTimeInterval: 3)
        capture("f1-footube")
        back(to: "FooTube", max: 3)
        press(.select)
        XCTAssertTrue(app.tabBars.buttons["Suscripciones"].waitForExistence(timeout: 30))
        press(.up, 2)
        press(.right, 5)
        press(.down)
        let sponsor = app.buttons.containing(NSPredicate(format: "label BEGINSWITH 'Patrocinio'")).firstMatch
        XCTAssertTrue(sponsor.waitForExistence(timeout: 10), "No se llega a los ajustes de FooTube")
        capture("f2-footube-ajustes")
        back(to: "FooTube", max: 3)
    }

    /// Con la radio sonando, un vídeo de FooTube la pausa y play la reanuda. El vídeo
    /// sale de PruebasTele/servidor.py: YouTube no se lo da a las máquinas de GitHub.
    func testUnVideoDeFooTubePausaLaRadio() {
        app.terminate()
        app.launchArguments = ["-lastCard", "Radio", "-play", "aqz-KE-bpKQ",
                               "-salon-video-prueba", "http://127.0.0.1:8123/prueba.mp4"]
        app.launch()
        playRadio()
        press(.left, 3)
        waitFocus("FooTube")
        press(.select)
        let video = app.otherElements["player"]
        let opened = video.waitForExistence(timeout: 30)
        Thread.sleep(forTimeInterval: 1)
        capture("f3-video-de-footube")
        XCTAssertTrue(opened, "No se abre el vídeo de FooTube")
        Thread.sleep(forTimeInterval: 5)
        back(to: "FooTube", max: 6)
        capture("f4-radio-en-pausa")
        XCTAssertTrue(app.buttons["Reproducir"].exists, "La radio no se ha quedado en pausa")
        press(.playPause)
        XCTAssertTrue(app.buttons["Pausar"].waitForExistence(timeout: 10), "Play no reanuda la radio")
    }

    /// Abre Radio desde el lanzador, pone una emisora y vuelve con ella sonando.
    private func playRadio() {
        XCTAssertTrue(card("Radio").waitForExistence(timeout: 90))
        waitFocus("Radio")
        press(.select)
        let station = app.buttons.containing(NSPredicate(format: "label CONTAINS 'Café del Mar'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout: 10))
        for _ in 0..<12 where !station.hasFocus { press(.down) }
        press(.select)
        XCTAssertTrue(app.buttons["Pausar"].waitForExistence(timeout: 15), "La radio no suena")
        back(to: "Radio", max: 1)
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
        app.launchArguments = []
        app.launch()
        XCTAssertTrue(card("Más").waitForExistence(timeout: 90))
        waitFocus("Más")
    }

    /// Un favorito de TV se lleva varios puestos de una vez.
    func testMoverUnFavoritoDeTV() {
        app.terminate()
        let favorites = (1...7).map { "\"c\($0)|Canal \($0)\"" }.joined(separator: ",")
        app.launchArguments = ["-lastCard", "TV", "-iptvListURL", "http://127.0.0.1:8123/tv.m3u",
                               "-iptvFavorites", "(\(favorites))"]
        app.launch()
        XCTAssertTrue(card("TV").waitForExistence(timeout: 90))
        waitFocus("TV")
        press(.select)
        func channel(_ n: Int) -> XCUIElement { app.buttons["Canal \(n)"].firstMatch }
        // Antes de mostrarlos, la app baja también tres listas públicas de internet.
        XCTAssertTrue(channel(1).waitForExistence(timeout: 180), "No salen los canales")
        for _ in 0..<6 where !channel(1).hasFocus { press(.down) }
        XCTAssertTrue(channel(1).hasFocus, "No se llega al primer favorito")
        remote.press(.select, forDuration: 1.5)
        Thread.sleep(forTimeInterval: 2)
        capture("t0-menu")
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "t0-elementos"
        tree.lifetime = .keepAlways
        add(tree)
        XCTAssertTrue(app.descendants(matching: .any)["Mover"].firstMatch.waitForExistence(timeout: 10), "No sale el menú")
        press(.select)
        XCTAssertTrue(app.buttons["Dejar aquí"].waitForExistence(timeout: 10), "Mover no abre la lista")
        press(.down, 3)
        capture("t1-mover")
        press(.select)
        XCTAssertTrue(channel(1).waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        capture("t2-movido")
        XCTAssertGreaterThan(channel(1).frame.minY, channel(4).frame.minY, "No ha bajado tres puestos")
        XCTAssertLessThan(channel(1).frame.minY, channel(5).frame.minY, "Ha bajado de más")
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

    /// Con la radio sonando, un vídeo de Butaca la pausa; al acabar sigue en pausa y play la reanuda.
    /// El vídeo sale de PruebasTele/servidor.py.
    func testUnVideoDeButacaPausaLaRadio() {
        app.terminate()
        let addon = #"[{"base":"http://127.0.0.1:8123","manifest":{"id":"salon.prueba","name":"Prueba","version":"1.0.0","types":["movie"],"resources":["catalog","meta","stream"],"catalogs":[{"type":"movie","id":"prueba","name":"Prueba"}]}}]"#
        let hex = addon.utf8.map { String(format: "%02x", $0) }.joined()
        app.launchArguments = ["-addons", "<\(hex)>", "-subtitles-offered", "YES", "-lastCard", "Radio"]
        app.launch()
        playRadio()
        press(.left, 2)
        waitFocus("Butaca")
        press(.select)
        let film = app.buttons["Película de prueba"].firstMatch
        XCTAssertTrue(film.waitForExistence(timeout: 30), "No sale el catálogo de prueba")
        // El foco baja a la tarjeta que pille más cerca; la película es la primera de la fila.
        press(.down, 3)
        for _ in 0..<5 where !film.hasFocus { press(.left) }
        if !film.hasFocus { capture("fallo-pelicula") }
        XCTAssertTrue(film.hasFocus, "No se llega a la película")
        press(.select)
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reproducir'")).firstMatch
        if !play.waitForExistence(timeout: 20) { capture("fallo-ficha") }
        XCTAssertTrue(play.exists, "No sale Reproducir en la ficha")
        Thread.sleep(forTimeInterval: 2)
        capture("8a-ficha")
        press(.select)
        Thread.sleep(forTimeInterval: 3)
        capture("8b-video-de-butaca")
        // Dura cuatro segundos y se cierra solo.
        Thread.sleep(forTimeInterval: 12)
        capture("9-tras-el-video")
        back(to: "Butaca", max: 6)
        capture("10-radio-en-pausa")
        XCTAssertTrue(app.buttons["Reproducir"].exists, "La radio no se ha quedado en pausa")
        press(.playPause)
        XCTAssertTrue(app.buttons["Pausar"].waitForExistence(timeout: 10), "Play no reanuda la radio")
    }
}
