import XCTest

/// Synced lyrics follow the playing line. Needs MinidiscUITests/Fixtures/lyrics-fixture-server.py on
/// 127.0.0.1:18994 and TEST_RUNNER_MINIDISC_LYRICS_FIXTURE=http://127.0.0.1:18994.
@MainActor
final class LyricsFollowUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    func testLyricsFollowThePlayingLine() throws {
        try openLyrics()
        rewind("Track One")
        XCTAssertTrue(followsToTheEnd("Track One"), "late lines scroll into view")
    }

    func testLyricsFollowAfterSkippingToTheNextSong() throws {
        try openLyrics()
        let next = app.buttons["Skip to next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        next.tap()
        let nextLine = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Track Two line '")).firstMatch
        XCTAssertTrue(nextLine.waitForExistence(timeout: 10), "lyrics of the next song")
        rewind("Track Two")
        XCTAssertTrue(followsToTheEnd("Track Two"), "late lines of the next song scroll into view")
    }

    // MARK: - Steps

    private func openLyrics() throws {
        guard let server = ProcessInfo.processInfo.environment["MINIDISC_LYRICS_FIXTURE"] else {
            throw XCTSkip("Set TEST_RUNNER_MINIDISC_LYRICS_FIXTURE to the lyrics fixture server URL.")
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
        openFullPlayer()
        let lyrics = app.buttons["Lyrics"].firstMatch
        XCTAssertTrue(lyrics.waitForExistence(timeout: 10), "Lyrics button")
        lyrics.tap()
        let anyLine = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Track One line '")).firstMatch
        XCTAssertTrue(anyLine.waitForExistence(timeout: 10), "synced lyrics loaded")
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

    /// Pauses and seeks to the first line (a tap on a synced line seeks there).
    private func rewind(_ song: String) {
        let pause = playPause()
        if pause.label == "Pause" { pause.tap() }
        let first = app.staticTexts["\(song) line 0"]
        for _ in 0..<8 where !onScreen(first) {
            let midY = app.windows.firstMatch.frame.midY
            let line = lines(song).filter { onScreen($0) }.min { abs($0.frame.midY - midY) < abs($1.frame.midY - midY) }
            guard let line else { break }
            let from = line.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 300)))
            sleep(1)
        }
        XCTAssertTrue(onScreen(first), "\(song): line 0 on screen")
        first.tap()
        sleep(4) // past the auto-follow pause the drag started
    }

    /// Plays and waits for one of lines 8-14 to come fully on screen; without follow they stay below the fold.
    private func followsToTheEnd(_ song: String) -> Bool {
        let play = playPause()
        XCTAssertEqual(play.label, "Play")
        play.tap()
        let late = (8...14).map { app.staticTexts["\(song) line \($0)"] }
        let window = app.windows.firstMatch.frame
        let end = Date().addingTimeInterval(12)
        let position = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Playback position'")).firstMatch
        var seen = false, shot = false
        while Date() < end, !(seen && shot) {
            // Same moment on every build: 4 s in, line 10 is playing.
            if !shot, let value = position.value as? String, value >= "0:04" {
                capture("lyrics-\(song.replacingOccurrences(of: " ", with: "-"))-at-0-04")
                shot = true
            }
            seen = seen || late.contains { line in
                guard line.exists else { return false }
                let f = line.frame
                return f.minY >= window.minY + 20 && f.maxY <= window.maxY - 20
                    && f.minX >= window.minX - 1 && f.maxX <= window.maxX + 1
            }
            if !seen { Thread.sleep(forTimeInterval: 0.2) }
        }
        let pause = playPause()
        if pause.label == "Pause" { pause.tap() }
        capture("lyrics-\(song.replacingOccurrences(of: " ", with: "-"))-\(seen ? "followed" : "stuck")")
        return seen
    }

    // MARK: - Helpers

    /// Opens the full player from the mini player, unless it opened on its own.
    private func openFullPlayer() {
        let mini = app.descendants(matching: .any)["player.mini.title"].firstMatch
        let close = app.buttons["Close player"].firstMatch
        let end = Date().addingTimeInterval(10)
        while Date() < end, !mini.exists, !close.exists { Thread.sleep(forTimeInterval: 0.25) }
        if !close.exists { mini.tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 10), "full player")
    }

    /// The player's own Play/Pause button (the album page behind it has a Play button too).
    private func playPause() -> XCUIElement {
        let next = app.buttons["Skip to next"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 5), "player controls")
        let buttons = app.buttons.matching(NSPredicate(format: "label IN {'Play', 'Pause'}")).allElementsBoundByIndex
        return buttons.first { abs($0.frame.midY - next.frame.midY) < 30 } ?? buttons[0]
    }

    private func lines(_ song: String) -> [XCUIElement] {
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "\(song) line ")).allElementsBoundByIndex
    }

    private func onScreen(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let f = element.frame, w = app.windows.firstMatch.frame
        return f.minX >= w.minX - 1 && f.maxX <= w.maxX + 1 && f.minY >= w.minY && f.maxY <= w.maxY && element.isHittable
    }

    private func enter(_ text: String, into field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 5), "field \(field)")
        field.tap()
        field.typeText(text)
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
