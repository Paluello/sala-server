import XCTest

/// Not a test: it uses the app in demo mode as a person would, while the simulator records, and keeps a picture of every step.
/// The pictures and the clips are the ones on sala.paluello.me.
@MainActor
final class Riprese: XCTestCase {
    let out = "/tmp/riprese"
    let start = Date()

    private func launch(_ arguments: String...) -> XCUIApplication {
        let app = XCUIApplication(bundleIdentifier: "me.paluello.sala")
        app.launchArguments = ["-SalaDemo", "YES"] + arguments
        app.launch()
        return app
    }

    private func shot(_ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
        mark(name)
    }

    private func mark(_ name: String) {
        let line = "\(Date().timeIntervalSince1970) \(name)\n"
        let file = "\(out)/tempi.txt"
        if !FileManager.default.fileExists(atPath: file) { FileManager.default.createFile(atPath: file, contents: nil) }
        if let handle = FileHandle(forWritingAtPath: file) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); handle.closeFile() }
    }

    private func wait(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    private func press(_ app: XCUIApplication, _ label: String) {
        mark("tocca \(label)")
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        guard button.waitForExistence(timeout: 8) else { return mark("NON TROVATO \(label)") }
        if button.isHittable { button.tap() } else { button.coordinate(withNormalizedOffset: .init(dx: 0.5, dy: 0.5)).tap() }
    }

    private func point(_ app: XCUIApplication, _ x: Double, _ y: Double) {
        mark("tocca \(x) \(y)")
        app.coordinate(withNormalizedOffset: .init(dx: x, dy: y)).tap()
    }

    func testSala() {
        XCUIDevice.shared.orientation = .landscapeLeft
        wait(2)
        let app = launch("-SalaDemoRoute", "home")
        mark("avvio")
        wait(9)
        shot("home-fari")
        press(app, "Continua a guardare")
        wait(4)
        shot("parete-sinistra")
        point(app, 0.245, 0.45)
        wait(5)
        shot("home-cenere")
        press(app, "Aggiunti di recente")
        wait(4)
        shot("parete-destra")
        point(app, 0.5, 0.45)
        wait(5)
        shot("home-altro")
        press(app, "Continua a guardare")
        wait(3)
        press(app, "Torna allo schermo")
        wait(4)
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Guarda' OR label BEGINSWITH 'Riprendi'")).firstMatch
        mark("tocca guarda")
        if play.exists { play.tap() }
        wait(7)
        shot("player-altro")
        press(app, "In sala")
        wait(5)
        shot("in-sala-altro")
        press(app, "A tutto schermo")
        wait(5)
        mark("fine")
    }

    func testPannelli() {
        // The simulator only turns while an app is in front.
        _ = launch("-SalaDemoRoute", "player")
        wait(6)
        XCUIDevice.shared.orientation = .landscapeLeft
        wait(4)
        for panel in ["audio", "subtitles", "quality", "speed"] {
            _ = launch("-SalaDemoRoute", "player", "-SalaDemoPanel", panel)
            wait(8)
            shot("player-\(panel)")
        }
        _ = launch("-SalaDemoRoute", "player")
        wait(8)
        shot("player")
        _ = launch("-SalaDemoRoute", "player", "-SalaDemoItem", "s01-2-5", "-SalaDemoPanel", "episodes")
        wait(8)
        shot("player-episodi")
    }

    func testRittoEpisodi() {
        _ = launch("-SalaDemoRoute", "player", "-SalaDemoItem", "s01-2-5", "-SalaDemoNext", "YES")
        wait(10)
        shot("ritto-episodio-successivo")
        _ = launch("-SalaDemoRoute", "player", "-SalaDemoItem", "s01-2-5", "-SalaDemoPanel", "episodes")
        wait(10)
        shot("ritto-player-episodi")
    }

    func testRitto() {
        XCUIDevice.shared.orientation = .portrait
        wait(2)
        _ = launch("-SalaDemoRoute", "home")
        wait(9)
        shot("ritto-home")
        for wall in ["left", "right"] {
            _ = launch("-SalaDemoWall", wall)
            wait(9)
            shot("ritto-parete-\(wall)")
        }
        for panel in ["audio", "subtitles"] {
            _ = launch("-SalaDemoRoute", "player", "-SalaDemoPanel", panel)
            wait(8)
            shot("ritto-player-\(panel)")
        }
        _ = launch("-SalaDemoRoute", "player")
        wait(8)
        shot("ritto-player")
        _ = launch("-SalaDemoRoute", "player", "-SalaDemoAround", "YES")
        wait(8)
        shot("ritto-in-sala")
        for route in ["movie", "show", "requests", "all"] {
            _ = launch("-SalaDemoRoute", route)
            wait(8)
            shot("ritto-\(route)")
        }
        _ = launch("-SalaDemoRoute", "player", "-SalaDemoItem", "s01-2-5", "-SalaDemoNext", "YES")
        wait(8)
        shot("ritto-episodio-successivo")
        _ = launch("-SalaDemoRoute", "player", "-SalaDemoItem", "s01-2-5", "-SalaDemoPanel", "episodes")
        wait(8)
        shot("ritto-player-episodi")
    }

    func testTelefono() {
        let app = launch("-SalaDemoRoute", "home")
        mark("avvio telefono")
        wait(7)
        shot("tel-home-1")
        for n in 2...5 {
            let from = app.coordinate(withNormalizedOffset: .init(dx: 0.85, dy: 0.22))
            from.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .init(dx: 0.12, dy: 0.22)))
            wait(3)
            shot("tel-home-\(n)")
        }
        press(app, "Scheda")
        wait(3)
        shot("tel-scheda-altro")
        press(app, "Scarica")
        wait(2.5)
        shot("tel-scarica")
    }

    func testScaricati() {
        let app = launch("-SalaDemoRoute", "settings")
        wait(5)
        let row = app.staticTexts["Film scaricati"].firstMatch
        if row.waitForExistence(timeout: 5) { row.tap() }
        wait(3)
        shot("tel-scaricati")
        _ = launch("-SalaDemoRoute", "movie")
        wait(6)
        shot("tel-scheda-scaricato")
    }
}
