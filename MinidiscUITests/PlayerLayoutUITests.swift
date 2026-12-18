import XCTest

/// Full player upright and on a wide screen. Needs MinidiscUITests/Fixtures/lyrics-fixture-server.py on 127.0.0.1:18994
/// and TEST_RUNNER_MINIDISC_SUBSONIC_FIXTURE=http://127.0.0.1:18994.
@MainActor
final class PlayerLayoutUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testPlayerUprightIsOneColumn() throws {
        XCUIDevice.shared.orientation = .portrait
        try openPlayer()
        capture("player-upright")
        let window = app.windows.firstMatch.frame
        XCTAssertLessThan(window.width, window.height, "upright window")
        let cover = app.descendants(matching: .any)["player.artwork"].firstMatch
        let play = playPause()
        XCTAssertTrue(cover.exists)
        XCTAssertLessThanOrEqual(cover.frame.maxY, play.frame.minY, "cover above the controls")
    }

    func testPlayerWideShowsTheQueueBesideThePlayer() throws {
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        try openPlayer()
        capture("player-wide")
        let window = app.windows.firstMatch.frame
        guard window.width > window.height, window.width >= 700, window.height >= 560 else {
            throw XCTSkip("Needs a wide, tall window, such as a foldable iPhone open and sideways.")
        }
        let pane = app.descendants(matching: .any)["player.sidePane"].firstMatch
        let cover = app.descendants(matching: .any)["player.artwork"].firstMatch
        let play = playPause()
        XCTAssertTrue(pane.waitForExistence(timeout: 5), "side pane")
        XCTAssertLessThanOrEqual(play.frame.maxX, pane.frame.minX + 1, "player left of the side pane")
        XCTAssertTrue(pane.staticTexts["Track Two"].firstMatch.exists, "queue in the side pane by default")
        XCTAssertTrue(cover.exists && window.contains(cover.frame), "cover stays")

        app.buttons["Lyrics"].firstMatch.tap()
        XCTAssertTrue(pane.staticTexts["Track One line 0"].firstMatch.waitForExistence(timeout: 10), "lyrics in the side pane")
        XCTAssertTrue(cover.exists && window.contains(cover.frame), "cover stays next to the lyrics")
        capture("player-wide-lyrics")

        app.buttons["Queue"].firstMatch.tap()
        XCTAssertTrue(pane.staticTexts["Track Two"].firstMatch.waitForExistence(timeout: 5), "back to the queue")
    }

    // MARK: - Steps

    private func openPlayer() throws {
        guard let server = ProcessInfo.processInfo.environment["MINIDISC_SUBSONIC_FIXTURE"] else {
            throw XCTSkip("Set TEST_RUNNER_MINIDISC_SUBSONIC_FIXTURE to the fixture server URL.")
        }
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["no_proxy"] = "localhost,127.0.0.1"
        app.launchEnvironment["NO_PROXY"] = "localhost,127.0.0.1"
        app.launch()
        connect(to: server)
        let card = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Fixture Album'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "album card on Home")
        card.tap()
        let song = app.staticTexts["Track One"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout: 10), "album row Track One")
        song.tap()
        let mini = app.descendants(matching: .any)["player.mini.title"].firstMatch
        let close = app.buttons["Close player"].firstMatch
        let end = Date().addingTimeInterval(10)
        while Date() < end, !mini.exists, !close.exists { Thread.sleep(forTimeInterval: 0.25) }
        if !close.exists { mini.tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 10), "full player")
        let pause = playPause()
        if pause.label == "Pause" { pause.tap() }
        sleep(1)
    }

    private func connect(to server: String) {
        let connect = app.buttons["onboarding.connectServer"]
        guard connect.waitForExistence(timeout: 8) else { return }
        connect.tap()
        enter(server, into: app.textFields["https://music.example.com"])
        enter("test", into: app.textFields["Username"])
        enter("fixture-only", into: app.secureTextFields["Password"])
        let save = app.buttons["Connect & Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        if !save.isHittable, app.keyboards.firstMatch.exists {
            app.keyboards.buttons.element(boundBy: app.keyboards.buttons.count - 1).tap()
        }
        save.tap()
        // The welcome step and the system password sheet can come in either order.
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let end = Date().addingTimeInterval(30)
        var settled: Date?
        while Date() < end {
            if app.buttons["Not Now"].exists { app.buttons["Not Now"].tap() }
            else if springboard.buttons["Not Now"].exists { springboard.buttons["Not Now"].tap() }
            else if app.buttons["Start Listening"].exists, app.buttons["Start Listening"].isHittable {
                app.buttons["Start Listening"].tap()
                settled = Date()
            } else if let settled, Date().timeIntervalSince(settled) > 4 { break }
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    // MARK: - Helpers

    /// The player's own Play/Pause button (the album page behind it has a Play button too).
    private func playPause() -> XCUIElement {
        let next = app.buttons["Skip to next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5), "player controls")
        let buttons = app.buttons.matching(NSPredicate(format: "label IN {'Play', 'Pause'}")).allElementsBoundByIndex
        return buttons.first { abs($0.frame.midY - next.frame.midY) < 30 } ?? buttons[0]
    }

    private func enter(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5), "field \(field)")
        field.tap()
        field.typeText(text)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
