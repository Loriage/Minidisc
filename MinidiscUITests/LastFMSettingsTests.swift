import XCTest

@MainActor
final class LastFMSettingsTests: XCTestCase {
    func testLastFMSetupWithoutServer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let local = app.buttons["onboarding.localFiles"]
        if local.waitForExistence(timeout: 5) {
            local.tap()
            let open = app.buttons["onboarding.openLocalLibrary"]
            XCTAssertTrue(open.waitForExistence(timeout: 5))
            open.tap()
        }
        let home = app.tabBars.buttons["Home"]
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        home.tap()
        app.buttons["Settings"].tap()
        app.buttons["Integrations"].tap()
        app.buttons["Last.fm"].tap()

        let connect = app.buttons["lastfm.connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["About Last.fm"].exists)
        let visit = app.buttons["Visit Last.fm →"]
        XCTAssertTrue(visit.isHittable)
        XCTAssertLessThan(visit.frame.maxY, app.textFields["lastfm.apiKey"].frame.minY)
        XCTAssertFalse(connect.isEnabled)
        let key = app.textFields["lastfm.apiKey"]
        key.tap()
        key.typeText("testkey")
        XCTAssertFalse(connect.isEnabled)
        let secret = app.secureTextFields["lastfm.secret"]
        secret.tap()
        secret.typeText("testsecret")
        XCTAssertTrue(connect.isEnabled)
        XCTAssertFalse(app.switches["Scrobble tracks"].exists)
    }
}
