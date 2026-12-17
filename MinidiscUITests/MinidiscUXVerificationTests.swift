import XCTest
#if compiler(>=6.4) && canImport(AppIntentsTesting) && !DISABLE_APP_INTENTS_TESTING
import AppIntentsTesting
#endif

@MainActor
final class MinidiscUXVerificationTests: XCTestCase {
    private let app = XCUIApplication()
    private let firstTitle = "Matin tranquille"
    private let secondTitle = "Une très longue promenade au bord de la mer pour vérifier la lisibilité"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    #if compiler(>=6.4) && canImport(AppIntentsTesting) && !DISABLE_APP_INTENTS_TESTING
    @available(iOS 27.0, *)
    func testFixtureMusicShortcutsColdStart() async throws {
        try await launchFixtureApp()
        let definitions = IntentDefinitions(bundleIdentifier: "com.nohitdev.minidisc")
        app.terminate()

        let songs = try await definitions.entities["MinidiscMusicEntity"].entities(matching: firstTitle)
        let song = try XCTUnwrap(songs.first)
        let title: String = try song.title
        XCTAssertEqual(title, firstTitle)
        let songID = try XCTUnwrap(song.identifier.instanceIdentifier)
        let restored = try await definitions.entities["MinidiscMusicEntity"].entities(identifiers: [songID])
        XCTAssertEqual(restored.count, 1)

        let siriMatches = try await definitions.entities["SiriSongEntity"].entities(matching: firstTitle)
        XCTAssertEqual(siriMatches.count, 1)
        XCTAssertEqual(try siriMatches[0].title, firstTitle)

        try await definitions.intents["PlayMinidiscMusicIntent"].makeIntent(music: song, shuffle: false).run()
        app.activate()
        try require(app.buttons["Pause"].firstMatch, timeout: 10)
        XCTAssertEqual(try miniPlayerTitle().label, firstTitle)
        try await definitions.intents["PauseMinidiscIntent"].makeIntent().run()
        try require(app.buttons["Lecture"].firstMatch)
        try await definitions.intents["ResumeMinidiscIntent"].makeIntent().run()
        try require(app.buttons["Pause"].firstMatch)
        XCTAssertEqual(try miniPlayerTitle().label, firstTitle)
        try await definitions.intents["PauseMinidiscIntent"].makeIntent().run()
        captureHierarchy("shortcuts-cold-start-and-resume")
    }

    @available(iOS 27.0, *)
    func testFixtureDiscoverWeeklyShortcut() async throws {
        try await launchFixtureApp(queueCatalog: true)
        _ = try await fixturePlaylistMutation("createPlaylist", parameters: [
            URLQueryItem(name: "name", value: "Discover Weekly"), URLQueryItem(name: "songId", value: "ux-song-1")
        ])
        let definitions = IntentDefinitions(bundleIdentifier: "com.nohitdev.minidisc")
        let playlists = try await definitions.entities["SiriPlaylistEntity"].entities(matching: "Discover Weekly")
        XCTAssertEqual(playlists.count, 1)
        XCTAssertEqual(try playlists[0].title, "Discover Weekly")
        let music = try await definitions.entities["MinidiscMusicEntity"].entities(matching: "Discover Weekly")
        let playlist = try XCTUnwrap(music.first)
        XCTAssertEqual(try playlist.title, "Discover Weekly")
        try await definitions.intents["PlayMinidiscMusicIntent"].makeIntent(music: playlist, shuffle: false).run()
        try require(app.buttons["Pause"].firstMatch)
        XCTAssertEqual(try miniPlayerTitle().label, firstTitle)
        try await definitions.intents["PauseMinidiscIntent"].makeIntent().run()
        captureHierarchy("discover-weekly-shortcut-playing")
    }
    #endif

    func testFixtureOpusPlaybackSettings() async throws {
        try await launchFixtureApp()
        try tap(app.buttons["Réglages"], named: "opus-settings")
        try tap(app.buttons["Lecture"], named: "opus-playback-settings")
        let wifi = app.buttons["settings.stream.wifi-quality"]
        let cellular = app.buttons["settings.stream.cellular-quality"]
        try tap(wifi.staticTexts.firstMatch, named: "wifi-quality-options")
        try require(app.buttons["Opus 128 kbps"].firstMatch)
        try require(app.buttons["Opus 192 kbps"].firstMatch)
        try tap(app.buttons["Original"].firstMatch, named: "wifi-original")
        try tap(cellular.staticTexts.firstMatch, named: "cellular-quality-options")
        try require(app.buttons["Opus 128 kbps"].firstMatch)
        try require(app.buttons["Opus 192 kbps"].firstMatch)
        capturePlayerScreenshot("Opus-playback-options")
        try tap(app.buttons["Opus 192 kbps"].firstMatch, named: "cellular-opus-192")
        XCTAssertTrue(wifi.staticTexts["Original"].exists)
        XCTAssertTrue(cellular.staticTexts["Opus 192 kbps"].exists)
        app.terminate()
        app.launch()
        try require(app.tabBars.buttons["Accueil"], timeout: 10)
        try tap(app.buttons["Réglages"], named: "opus-settings-relaunch")
        try tap(app.buttons["Lecture"], named: "opus-playback-relaunch")
        try require(cellular)
        XCTAssertTrue(wifi.staticTexts["Original"].exists)
        XCTAssertTrue(cellular.staticTexts["Opus 192 kbps"].exists)
        capturePlayerScreenshot("Opus-playback-settings")
        try tap(cellular.staticTexts.firstMatch, named: "restore-cellular-quality")
        try tap(app.buttons["Original"].firstMatch, named: "cellular-original")
    }

    func testFixtureMoodPlaylistSettings() async throws {
        try await launchFixtureApp()
        try tap(app.buttons["Réglages"], named: "mood-settings")
        try tap(app.buttons["Application"], named: "application-settings")
        // SwiftUI exposes the row and its nested UISwitch separately. Tap the control.
        let toggle = app.switches["mood-automatic-generation"].firstMatch.switches.firstMatch
        let regenerate = app.buttons["mood-regenerate-playlists"]
        try require(toggle)
        if toggle.value as? String == "1" {
            try tap(toggle, named: "disable-mood-generation")
        }
        XCTAssertEqual(toggle.value as? String, "0")
        XCTAssertTrue(regenerate.isEnabled, "Manual regeneration remains available when automatic generation is off")
        capturePlayerScreenshot("Mood-settings-disabled")
        app.terminate()
        app.launch()
        try require(app.tabBars.buttons["Accueil"], timeout: 10)
        try tap(app.buttons["Réglages"], named: "mood-settings-after-relaunch")
        try tap(app.buttons["Application"], named: "application-settings-after-relaunch")
        try require(toggle)
        XCTAssertEqual(toggle.value as? String, "0", "Preference survives an app restart")
        try tap(regenerate, named: "regenerate-mood-playlists-manually")
        // Untagged fixture tracks must report no matches rather than successful empty generation.
        let result = app.staticTexts["Impossible de régénérer les playlists d’ambiance. Vérifiez votre connexion et vos sources musicales, puis réessayez."]
        try require(result, timeout: 30)
        XCTAssertEqual(toggle.value as? String, "0", "Manual regeneration must not re-enable automatic generation")
        XCTAssertTrue(regenerate.isEnabled)
        capturePlayerScreenshot("Mood-settings-no-matching-tracks")
        try tap(toggle, named: "reenable-mood-generation")
        XCTAssertEqual(toggle.value as? String, "1")
    }

    func testFixtureOfflineFavoritesSettings() async throws {
        try await launchFixtureApp(homeCatalog: true)
        try tap(app.buttons["Réglages"], named: "favorites-settings")
        try tap(app.buttons["Stockage"], named: "favorites-storage")
        let row = app.switches["offline-favorites-toggle"].firstMatch
        try require(row)
        let toggle = row.switches.firstMatch.exists ? row.switches.firstMatch : row
        func revealToggle() {
            for _ in 0..<5 {
                if toggle.isHittable && toggle.frame.maxY < app.frame.maxY - 160 { break }
                app.swipeUp(velocity: .slow)
            }
        }
        revealToggle()
        if toggle.value as? String == "0" { try tap(toggle, named: "enable-offline-favorites") }
        XCTAssertEqual(toggle.value as? String, "1")
        captureHierarchy("offline-favorites-enabled")
        try tap(toggle, named: "disable-offline-favorites")
        XCTAssertEqual(toggle.value as? String, "0")
        app.terminate()
        app.launch()
        try require(app.tabBars.buttons["Accueil"], timeout: 10)
        try tap(app.buttons["Réglages"], named: "favorites-settings-relaunch")
        try tap(app.buttons["Stockage"], named: "favorites-storage-relaunch")
        revealToggle()
        try require(row)
        XCTAssertEqual(toggle.value as? String, "0")
        try tap(toggle, named: "restore-offline-favorites")
        XCTAssertEqual(toggle.value as? String, "1")
        capturePlayerScreenshot("Offline-favorites-before-count-check")
        let usage = app.descendants(matching: .any).matching(identifier: "offline-favorites-usage").firstMatch
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "3 pistes"), object: usage)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 20), .completed)
        captureHierarchy("offline-favorites-restored")
        capturePlayerScreenshot("Offline-favorites-storage")
    }

    func testFixtureArtworkQuality() async throws {
        try await launchFixtureApp()
        let quality = app.buttons["settings.artwork-quality"]
        func openQualitySettings() throws {
            try tap(app.buttons["Réglages"], named: "artwork-settings")
            try tap(app.buttons["Stockage"], named: "artwork-storage")
            for _ in 0..<8 {
                if quality.exists && quality.isHittable && quality.frame.maxY < app.frame.maxY - 100 { break }
                app.swipeUp(velocity: .slow)
            }
            try require(quality)
        }
        try openQualitySettings()
        XCTAssertTrue(quality.label.contains("Qualité des pochettes"))
        XCTAssertFalse(quality.label.contains("hors ligne"))
        try tap(quality, named: "artwork-quality-picker")
        capturePlayerScreenshot("Artwork-quality-options")
        try tap(app.buttons["Résolution d’origine"].firstMatch, named: "artwork-quality-original")
        XCTAssertTrue(quality.label.contains("Résolution d’origine") || quality.value as? String == "Résolution d’origine")
        capturePlayerScreenshot("Artwork-quality-storage")
        app.terminate()
        app.launch()
        try require(app.tabBars.buttons["Accueil"], timeout: 10)
        try openQualitySettings()
        XCTAssertTrue(quality.label.contains("Résolution d’origine") || quality.value as? String == "Résolution d’origine")
        try tap(quality, named: "artwork-quality-restore")
        try tap(app.buttons["Standard (600 px)"].firstMatch, named: "artwork-quality-standard")
    }

    func testPlaybackDiagnosticsSummary() throws {
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR", "-minidisc.localMusicEnabled", "YES"]
        app.launch()
        try tap(app.buttons["Réglages"], named: "diagnostics-settings")
        try tap(app.buttons["Application"], named: "diagnostics-application")
        try tap(app.buttons["Diagnostic de lecture"], named: "diagnostics-open")
        try require(app.staticTexts["Incidents récents"])
        try tap(app.buttons["Actualiser"], named: "diagnostics-refresh")
        let export = app.buttons["Partager le diagnostic"]
        try require(export)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "CURRENT CONTEXT")).firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "diagnostics-summary"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        try tap(app.buttons["Rapport texte"], named: "diagnostics-show-text")
        let report = app.textViews["diagnostics.report.text"]
        try require(report)
        let text = try XCTUnwrap(report.value as? String)
        XCTAssertTrue(text.contains("=== CURRENT CONTEXT ==="))
        XCTAssertTrue(text.contains("=== TIMELINE"))
        try require(app.buttons["Rechercher"])
        try require(export)
        let reportScreenshot = XCTAttachment(screenshot: app.screenshot())
        reportScreenshot.name = "diagnostics-report"
        reportScreenshot.lifetime = .keepAlways
        add(reportScreenshot)
        try tap(app.buttons["Copier le rapport"], named: "diagnostics-copy")
        try require(app.buttons["Rapport copié"])
        try tap(app.buttons["Rechercher"], named: "diagnostics-search")
        try require(app.searchFields.firstMatch)
        app.searchFields.firstMatch.typeText("TIMELINE")
        try tap(app.buttons["Résumé"], named: "diagnostics-show-summary")
        try require(app.staticTexts["Incidents récents"])
        XCTAssertFalse(report.exists)
        if !export.isHittable { app.swipeUp() }
        try tap(export, named: "diagnostics-share")
        try require(app.otherElements["ActivityListView"].firstMatch)
    }

    func testFixtureSiriSettings() async throws {
        try await launchFixtureApp()
        try tap(app.buttons["Réglages"], named: "siri-settings")
        try tap(app.buttons["Application"], named: "siri-application-settings")
        let authorization = app.buttons["siri-authorization"]
        try require(authorization)
        XCTAssertTrue(authorization.isEnabled)
        XCTAssertTrue(authorization.label.contains("Activer Siri") || authorization.label.contains("Gérer l’accès à Siri") || authorization.label.contains("Ouvrir les réglages"))
        try require(app.staticTexts["Autorisez Siri à rechercher dans votre bibliothèque Minidisc et à contrôler la lecture musicale."])
        captureHierarchy("siri-authorization-settings")
    }

    func testFixtureMoodRecoveryAndDeletion() async throws {
        try await launchFixtureApp()
        try tap(app.buttons["Réglages"], named: "mood-recovery-settings")
        try tap(app.buttons["Application"], named: "mood-recovery-application")
        let toggle = app.switches["mood-automatic-generation"].firstMatch.switches.firstMatch
        try require(toggle)
        if toggle.value as? String == "1" { try tap(toggle, named: "mood-recovery-disable-generation") }
        try tapBack(named: "mood-settings-back")
        try tap(app.buttons["Fermer"], named: "mood-settings-close")

        let oldResponse = try await fixturePlaylistMutation("createPlaylist", parameters: [
            URLQueryItem(name: "name", value: "Minidisc · Night"), URLQueryItem(name: "songId", value: "ux-song-1")
        ])
        let oldID = try XCTUnwrap(oldResponse)
        let wrappedResponse = try await fixturePlaylistMutation("createPlaylist", parameters: [
            URLQueryItem(name: "name", value: "Minidisc Wrapped 2025"), URLQueryItem(name: "songId", value: "ux-song-2")
        ])
        let wrappedID = try XCTUnwrap(wrappedResponse)
        try tapTab("Découvrir")
        let night = app.buttons["mood-card-night"]
        try require(night, timeout: 20)
        try scrollCardToTop(night, named: "mood-night-card-visible")
        try tap(night, named: "mood-open-recovered-night")
        try require(app.buttons["playlist.song.menu.ux-song-1"], timeout: 10)
        capturePlayerScreenshot("Mood-recovered-server-playlist")
        try tapBack(named: "mood-night-back")
        try tapTab("Accueil")

        _ = try await fixturePlaylistMutation("deletePlaylist", parameters: [URLQueryItem(name: "id", value: oldID)])
        let replacementResponse = try await fixturePlaylistMutation("createPlaylist", parameters: [
            URLQueryItem(name: "name", value: "Minidisc · Night"), URLQueryItem(name: "songId", value: "ux-song-2")
        ])
        let replacementID = try XCTUnwrap(replacementResponse)
        try tapTab("Découvrir")
        try require(night, timeout: 20)
        // Pull to refresh must repair the cached reference even while generation is off.
        captureHierarchy("mood-before-refresh-stale-reference")
        app.scrollViews.firstMatch.swipeDown()
        captureHierarchy("mood-after-refresh-stale-reference")
        try scrollCardToTop(night, named: "mood-replaced-card-visible")
        try tap(night, named: "mood-open-replaced-night")
        try require(app.buttons["playlist.song.menu.ux-song-2"], timeout: 10)
        capturePlayerScreenshot("Mood-repaired-stale-reference")
        try tapBack(named: "mood-replaced-night-back")
        try tapTab("Accueil")
        try tap(app.buttons["Réglages"], named: "mood-delete-settings")
        try tap(app.buttons["Application"], named: "mood-delete-application")
        let delete = app.buttons["mood-delete-playlists"]
        try tap(delete, named: "mood-delete-prompt")
        try require(app.alerts.firstMatch)
        capturePlayerScreenshot("Mood-delete-confirmation")
        try tap(app.alerts.buttons["Annuler"], named: "mood-cancel-delete")
        var mutations = try await fixtureMutations()
        XCTAssertEqual(mutations.filter { $0.endpoint == "deletePlaylist" }.map(\.playlistId), [oldID])
        try tap(delete, named: "mood-delete-prompt-again")
        try tap(app.alerts.buttons["Supprimer"], named: "mood-confirm-delete")
        try require(app.staticTexts["Les playlists d’ambiance ont été supprimées. La génération automatique est désactivée."], timeout: 15)
        XCTAssertEqual(toggle.value as? String, "0")
        mutations = try await fixtureMutations()
        XCTAssertEqual(Set(mutations.filter { $0.endpoint == "deletePlaylist" }.map(\.playlistId)), [oldID, replacementID])
        XCTAssertFalse(mutations.contains { $0.endpoint == "deletePlaylist" && $0.playlistId == wrappedID })
        capturePlayerScreenshot("Mood-deletion-completed")
        try tapBack(named: "mood-delete-settings-back")
        try tap(app.buttons["Fermer"], named: "mood-delete-settings-close")
        try tapTab("Découvrir")
        XCTAssertTrue(night.waitForNonExistence(timeout: 10))
    }

    /// Mutates only the disposable localhost fixture, never a configured user server.
    private func fixturePlaylistMutation(_ endpoint: String, parameters: [URLQueryItem]) async throws -> String? {
        var components = URLComponents(string: "http://127.0.0.1:18992/rest/\(endpoint).view")!
        components.queryItems = parameters
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                                                    "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: components.url!)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Minidisc-UX-Fixture"), "1")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let result = try XCTUnwrap(json["subsonic-response"] as? [String: Any])
        XCTAssertEqual(result["status"] as? String, "ok")
        return (result["playlist"] as? [String: Any])?["id"] as? String
    }

    func testFixtureLidarrArtistShortcut() async throws {
        try await openFixtureLidarrArtist()
        try tap(app.buttons["artist.add-to-lidarr"], named: "lidarr-direct-add")
        let confirm = app.buttons["lidarr.confirm-add"]
        try require(confirm, timeout: 10)
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: confirm)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 10), .completed)
        XCTAssertFalse(app.searchFields.firstMatch.exists)
        var journal = try await lidarrFixtureJournal()
        XCTAssertEqual((journal["additions"] as? [[String: Any]])?.count, 0)
        XCTAssertEqual(journal["queries"] as? [String], ["lidarr:b071f9fa-14b0-4217-8e97-eb41da73f598"])
        captureHierarchy("lidarr-direct-confirmation")
        try tap(confirm, named: "lidarr-confirm-add")
        try require(app.buttons["artist.add-to-lidarr"], timeout: 10)
        journal = try await lidarrFixtureJournal()
        let additions = try XCTUnwrap(journal["additions"] as? [[String: Any]])
        XCTAssertEqual(additions.count, 1)
        XCTAssertEqual(additions.first?["foreignArtistId"] as? String, "b071f9fa-14b0-4217-8e97-eb41da73f598")
        XCTAssertEqual(additions.first?["rootFolderPath"] as? String, "/fixture/music")

        try await setFixtureState(["lidarr_already_added": true, "reset_lidarr": true])
        try tap(app.buttons["artist.add-to-lidarr"], named: "lidarr-existing")
        try tap(app.buttons["lidarr.shortcut.open-existing"], named: "lidarr-open-existing")
        try require(app.navigationBars["Lidarr Fixture Artist"])
        XCTAssertFalse(confirm.exists)
        journal = try await lidarrFixtureJournal()
        XCTAssertEqual((journal["additions"] as? [[String: Any]])?.count, 0)
        captureHierarchy("lidarr-existing-detail")
        try tapBack(named: "lidarr-existing-back")
        try tapBack(named: "lidarr-shortcut-back")

        try await setFixtureState(["lidarr_already_added": false, "lidarr_missing": true, "reset_lidarr": true])
        try tap(app.buttons["artist.add-to-lidarr"], named: "lidarr-missing")
        try tap(app.buttons["lidarr.shortcut.search"], named: "lidarr-manual-fallback")
        try require(app.searchFields.firstMatch)
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Lidarr Fixture Artist")
        try tap(app.staticTexts["Lidarr Fixture Artist"].firstMatch, named: "lidarr-search-result")
        try require(confirm)
        journal = try await lidarrFixtureJournal()
        XCTAssertEqual(journal["queries"] as? [String], ["lidarr:b071f9fa-14b0-4217-8e97-eb41da73f598", "Lidarr Fixture Artist"])
        XCTAssertEqual((journal["additions"] as? [[String: Any]])?.count, 0)
        captureHierarchy("lidarr-manual-confirmation")
    }

    func testFixtureLidarrArtistTags() async throws {
        try await openFixtureLidarrArtist()
        try await setFixtureState(["lidarr_tags_fail": true])
        try tap(app.buttons["artist.add-to-lidarr"], named: "lidarr-tags-failure")
        try require(app.buttons["lidarr.options.retry"], timeout: 10)
        let confirm = app.buttons["lidarr.confirm-add"]
        XCTAssertFalse(confirm.isEnabled)
        var journal = try await lidarrFixtureJournal()
        XCTAssertEqual((journal["additions"] as? [[String: Any]])?.count, 0)

        try await setFixtureState(["lidarr_tags_fail": false])
        try tap(app.buttons["lidarr.options.retry"], named: "lidarr-tags-retry")
        try tap(app.buttons["lidarr.tags"], named: "lidarr-tags-picker")
        let lossless = app.buttons["lidarr.tag.7"]
        let alternate = app.buttons["lidarr.tag.42"]
        try require(lossless)
        XCTAssertFalse(lossless.isSelected)
        XCTAssertFalse(alternate.isSelected)
        try tap(lossless, named: "lidarr-select-lossless")
        try tap(alternate, named: "lidarr-select-client")
        XCTAssertTrue(lossless.isSelected)
        XCTAssertTrue(alternate.isSelected)
        try tap(lossless, named: "lidarr-deselect-lossless")
        XCTAssertFalse(lossless.isSelected)
        XCTAssertTrue(alternate.isSelected)
        try tap(lossless, named: "lidarr-reselect-lossless")
        captureHierarchy("lidarr-tags-selected")
        try tap(app.navigationBars["Tags"].buttons.firstMatch, named: "lidarr-tags-back")
        try require(confirm)
        XCTAssertTrue(app.buttons["lidarr.tags"].label.contains("alternate-client"))
        XCTAssertTrue(app.buttons["lidarr.tags"].label.contains("lossless"))
        journal = try await lidarrFixtureJournal()
        XCTAssertEqual(journal["queries"] as? [String], ["lidarr:b071f9fa-14b0-4217-8e97-eb41da73f598"])
        try tap(confirm, named: "lidarr-add-with-tags")
        try require(app.buttons["artist.add-to-lidarr"], timeout: 10)
        journal = try await lidarrFixtureJournal()
        var additions = try XCTUnwrap(journal["additions"] as? [[String: Any]])
        XCTAssertEqual(additions.count, 1)
        XCTAssertEqual(additions.first?["tags"] as? [Int], [7, 42])
        XCTAssertEqual(additions.first?["searchForMissingAlbums"] as? Bool, true)

        try await setFixtureState(["lidarr_tags_empty": true, "reset_lidarr": true])
        try tap(app.buttons["artist.add-to-lidarr"], named: "lidarr-empty-tags")
        try tap(app.buttons["lidarr.tags"], named: "lidarr-empty-tags-picker")
        try require(app.staticTexts["Aucun tag n’est configuré dans Lidarr."])
        try tap(app.navigationBars["Tags"].buttons.firstMatch, named: "lidarr-empty-tags-back")
        try tap(confirm, named: "lidarr-add-without-tags")
        try require(app.buttons["artist.add-to-lidarr"], timeout: 10)
        journal = try await lidarrFixtureJournal()
        additions = try XCTUnwrap(journal["additions"] as? [[String: Any]])
        XCTAssertEqual(additions.count, 1)
        XCTAssertEqual(additions.first?["tags"] as? [Int], [])

        try await setFixtureState(["lidarr_tags_empty": false, "lidarr_missing": true, "reset_lidarr": true])
        try tap(app.buttons["artist.add-to-lidarr"], named: "lidarr-tags-manual-search")
        try tap(app.buttons["lidarr.shortcut.search"], named: "lidarr-tags-search")
        try tap(app.staticTexts["Lidarr Fixture Artist"].firstMatch, named: "lidarr-tags-search-result")
        try tap(app.buttons["lidarr.tags"], named: "lidarr-tags-from-search")
        XCTAssertFalse(lossless.isSelected)
        XCTAssertFalse(alternate.isSelected)
        try tap(alternate, named: "lidarr-single-tag")
        try tap(app.navigationBars["Tags"].buttons.firstMatch, named: "lidarr-search-tags-back")
        try tap(confirm, named: "lidarr-search-add-with-tag")
        try require(app.buttons["artist.add-to-lidarr"], timeout: 10)
        journal = try await lidarrFixtureJournal()
        additions = try XCTUnwrap(journal["additions"] as? [[String: Any]])
        XCTAssertEqual(additions.count, 1)
        XCTAssertEqual(additions.first?["tags"] as? [Int], [42])
        captureHierarchy("lidarr-tags-verified")
    }

    private func openFixtureLidarrArtist() async throws {
        try await launchFixtureApp()
        try await setFixtureState(["lidarr_catalog": true, "reset_lidarr": true])
        try tap(app.buttons["Réglages"], named: "lidarr-settings")
        try tap(app.buttons["Intégrations"], named: "lidarr-integrations")
        try tap(app.collectionViews.buttons["Lidarr"].firstMatch, named: "lidarr-connection")
        let address = app.textFields["lidarr.settings.url"]
        try require(address)
        if (address.value as? String ?? "").isEmpty || address.value as? String == "http://nas.local:8686" {
            try enter("http://127.0.0.1:18992", into: address)
            try enter("fixture-only", into: app.secureTextFields["lidarr.settings.api-key"])
            app.swipeUp()
            try tap(app.buttons["lidarr.settings.connect"], named: "lidarr-connect")
            try require(app.staticTexts["Connecté."], timeout: 10)
        } else {
            XCTAssertEqual(address.value as? String, "http://127.0.0.1:18992")
        }
        try tapBack(named: "lidarr-back-integrations")
        try tapBack(named: "lidarr-back-settings")
        try tap(app.buttons["Fermer"], named: "lidarr-close-settings")
        try openBrowse("Artistes")
        try tap(app.buttons["browse.artist.ux-artist"], named: "lidarr-source-artist")
        let similar = app.staticTexts["Lidarr Fixture Artist"].firstMatch
        for _ in 0..<8 {
            if similar.exists && similar.isHittable { break }
            app.swipeUp()
        }
        try tap(similar, named: "lidarr-outside-library")
    }

    private func lidarrFixtureJournal() async throws -> [String: Any] {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18992/__lidarr"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: url)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Minidisc-UX-Fixture"), "1")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func launchFixtureApp(searchCatalog: Bool = false, queueCatalog: Bool = false, homeCatalog: Bool = false, browseCatalog: Bool = false, playlistArtworkCatalog: Bool = false, contentSize: String? = nil) async throws {
        try await requireLocalFixture()
        try await setFixtureState([
            "search_catalog": searchCatalog, "queue_catalog": queueCatalog, "home_catalog": homeCatalog,
            "browse_catalog": browseCatalog, "playlist_artwork_catalog": playlistArtworkCatalog,
            "reset_playlists": true, "reset_requests": true, "removed": false,
            "fail_stream": false, "slow_stream": false,
            "lidarr_catalog": false, "lidarr_missing": false, "lidarr_already_added": false,
            "lidarr_tags_fail": false, "lidarr_tags_empty": false
        ])
        app.launchArguments = ["-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"]
        if let contentSize { app.launchArguments += ["-UIPreferredContentSizeCategoryName", contentSize] }
        app.launchEnvironment["no_proxy"] = "localhost,127.0.0.1"
        app.launchEnvironment["NO_PROXY"] = "localhost,127.0.0.1"
        app.launch()
        captureHierarchy("onboarding-before")
        if app.buttons["onboarding.connectServer"].exists {
            try tap(app.buttons["onboarding.connectServer"], named: "server-form")
            try enter("http://127.0.0.1:18992", into: app.textFields["https://music.example.com"])
            try enter("test", into: app.textFields["Nom d'utilisateur"])
            try enter("fixture-only", into: app.secureTextFields["Mot de passe"])
            let connect = app.buttons["Se connecter et enregistrer"]
            try require(connect)
            if app.keyboards.firstMatch.exists {
                // Coordinate taps must not hit a keyboard covering the form button.
                let form = app.collectionViews.containing(.button, identifier: "Se connecter et enregistrer").firstMatch
                try require(form)
                captureHierarchy("before-connect-form-scroll")
                let top = app.navigationBars["Ajouter un serveur"].frame.maxY
                let bottom = min(form.frame.maxY, app.keyboards.firstMatch.frame.minY - 44)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let start = origin.withOffset(CGVector(dx: form.frame.midX, dy: bottom - 24))
                let end = origin.withOffset(CGVector(dx: form.frame.midX, dy: top + 40))
                start.press(forDuration: 0.05, thenDragTo: end)
                captureHierarchy("connect-form-scrolled")
            }
            guard connect.isHittable,
                  !app.keyboards.firstMatch.exists || connect.frame.maxY < app.keyboards.firstMatch.frame.minY else {
                throw NSError(domain: "MinidiscUXVerification", code: 4,
                              userInfo: [NSLocalizedDescriptionKey: "Connect button is still covered after scrolling the form."])
            }
            try tap(connect, named: "connect")
        }
        if app.buttons["Commencer à écouter"].waitForExistence(timeout: 3) {
            // The system password sheet arrives with the completion transition.
            // Check after that transition so the button is not tapped through it.
            if app.buttons["Plus tard"].waitForExistence(timeout: 2) {
                try tap(app.buttons["Plus tard"], named: "dismiss-password-save")
            }
            try tap(app.buttons["Commencer à écouter"], named: "welcome-complete")
        }
        try require(app.tabBars.buttons["Accueil"], timeout: 10)
        if !app.tabBars.buttons["Accueil"].isSelected { try tapTab("Accueil") }
        // Only fixture-owned content is touched by subsequent steps.
        try require(app.staticTexts["Escapade temporaire"].firstMatch, timeout: 10)
        captureHierarchy("home-fixture-confirmed")
        if searchCatalog || queueCatalog || homeCatalog {
            // Catalog profiles change between probes. Refresh through the app so a previous
            // complete browse index cannot make Search or Discover use another fixture profile.
            try openBrowse("Titres")
            try pullToRefreshCatalog(named: "fixture-songs")
            try require(app.staticTexts["Aurore"].firstMatch, timeout: 10)
            try tapBack(named: "fixture-songs-back")
            if searchCatalog {
                // Each search category has its own persistent index.
                for (title, identifier, name) in [
                    ("Albums", "browse.album.ux-search-album", "fixture-albums"),
                    ("Artistes", "browse.artist.ux-search-artist", "fixture-artists")
                ] {
                    try openBrowse(title)
                    try refreshBrowseCatalog(identifierPrefix: identifier, named: name)
                    try tapBack(named: name + "-back")
                }
            }
            try tapTab("Accueil")
        }
    }

    func testFixtureDownloadAndPlayback() async throws {
        try await launchFixtureApp()
        try await setFixtureState(["slow_stream": false, "removed": false, "fail_stream": false])
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "playlist")
        try require(app.staticTexts["Matin tranquille"].firstMatch, timeout: 10)
        if app.buttons["Retirer le téléchargement"].exists {
            try tap(app.buttons["Retirer le téléchargement"], named: "remove-fixture-download")
            try tap(app.alerts.buttons["Retirer"], named: "confirm-remove-fixture-download")
        }
        try playPlaylistFromBeginning()
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        XCTAssertEqual(try miniPlayerTitle().label, firstTitle)
        try tap(app.buttons["Pause"].firstMatch, named: "pause")
        XCTAssertFalse(app.buttons["Pause"].exists)
        try tap(app.buttons["Passer au suivant"], named: "next-paused")
        try require(app.buttons["Pause"].firstMatch, timeout: 5)
        XCTAssertEqual(try miniPlayerTitle().label, secondTitle)
        XCTAssertFalse(app.staticTexts["Reconnexion…"].exists)
        captureHierarchy("next-starts-track-without-reconnection")
        try tap(app.buttons["Pause"].firstMatch, named: "pause-before-download")
        try await setFixtureState(["slow_stream": true])
        try tap(app.buttons["Télécharger la playlist"], named: "download-started")
        try tapTab("Bibliothèque")
        try require(app.navigationBars["Bibliothèque"], timeout: 4)
        try tap(app.buttons["Téléchargements"], named: "transfers")
        try require(app.progressIndicators["Progression du téléchargement"].firstMatch, timeout: 8)
        captureHierarchy("download-byte-progress-confirmed")
        try await Task.sleep(for: .seconds(2))
        XCTAssertTrue(app.buttons["Annuler le téléchargement"].firstMatch.waitForNonExistence(timeout: 25))
        captureHierarchy("download-completed")
        // The downloaded file must keep playing even when the fixture rejects streams.
        try await setFixtureState(["slow_stream": false, "fail_stream": true])
        try tapTab("Accueil")
        try require(app.staticTexts["Matin tranquille"].firstMatch, timeout: 5)
        try require(app.buttons["Retirer le téléchargement"], timeout: 5)
        try playPlaylistFromBeginning()
        try require(app.buttons["Pause"].firstMatch, timeout: 5)
        captureHierarchy("downloaded-playback-confirmed")
        try await Task.sleep(for: .seconds(2))
        let miniTitle = try miniPlayerTitle()
        captureHierarchy("before-full-player")
        miniTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try require(app.buttons["File d'attente"], timeout: 5)
        let position = app.descendants(matching: .any).matching(identifier: "Position de lecture").firstMatch
        try require(position)
        let before = try playbackSeconds(position)
        try await Task.sleep(for: .seconds(2))
        XCTAssertGreaterThan(try playbackSeconds(position), before, "The local audio playhead must advance.")
        captureHierarchy("downloaded-playhead-advances")
        try tap(app.buttons["Pause"].firstMatch, named: "full-player-pause")
        let paused = try playbackSeconds(position)
        try await Task.sleep(for: .seconds(2))
        XCTAssertLessThanOrEqual(abs(try playbackSeconds(position) - paused), 1)
        XCTAssertFalse(app.buttons["Pause"].exists)
        try tap(app.buttons["File d'attente"], named: "queue")
        try require(app.staticTexts[secondTitle].firstMatch, timeout: 5)
        XCTAssertFalse(app.staticTexts["À suivre"].exists)
        XCTAssertFalse(app.staticTexts["Up Next"].exists)
        XCTAssertFalse(app.staticTexts["Horizons de test"].exists)
        captureHierarchy("full-player-confirmed")
        try await Task.sleep(for: .seconds(3))
        try await setFixtureState(["fail_stream": false])
    }

    func testFixtureQueuePresentation() async throws {
        try await launchFixtureApp()
        try await setFixtureState(["slow_stream": false, "removed": false, "fail_stream": false])
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "playlist")
        try require(app.staticTexts[firstTitle].firstMatch)
        try playPlaylistFromBeginning()
        try require(app.buttons["Pause"].firstMatch)
        XCTAssertEqual(try miniPlayerTitle().label, firstTitle)
        let miniTitle = try miniPlayerTitle()
        captureHierarchy("before-full-player")
        miniTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try require(app.buttons["File d'attente"])
        let playerScreenshot = XCTAttachment(screenshot: app.screenshot())
        playerScreenshot.name = "Player-four-artwork-colors"
        playerScreenshot.lifetime = .keepAlways
        add(playerScreenshot)
        try tap(app.buttons["File d'attente"], named: "queue")
        try require(app.staticTexts[secondTitle].firstMatch)
        XCTAssertFalse(app.staticTexts["Horizons de test"].exists)
        XCTAssertFalse(app.staticTexts["À suivre"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "up next")).firstMatch.exists)
        captureHierarchy("queue-without-heading-or-footer")
        try await Task.sleep(for: .seconds(3))
    }

    func testFixturePlayerDismissalHandoff() async throws {
        try await launchFixtureApp()
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "handoff-playlist")
        try require(app.staticTexts[firstTitle].firstMatch)
        try playPlaylistFromBeginning()
        try tap(app.buttons["Pause"].firstMatch, named: "handoff-pause")

        let miniTitle = app.staticTexts["player.mini.title"].firstMatch
        let close = app.buttons["Fermer le lecteur"].firstMatch
        try requireHittable(miniTitle)
        let before = try nativeMiniPlayerBounds()
        print("PLAYER_HANDOFF_NATIVE_BEFORE epoch=\(Date().timeIntervalSince1970) frame=\(before)")
        capturePlayerScreenshot("Handoff-native-accessory-before")
        try tap(miniTitle, named: "handoff-open-player")
        try requireHittable(close)
        try requireHittable(app.buttons["File d'attente"])
        capturePlayerScreenshot("Handoff-expanded-before-dismissal")

        captureHierarchy("handoff-before-close-timing")
        print("PLAYER_HANDOFF_CLOSE_REQUEST epoch=\(Date().timeIntervalSince1970)")
        close.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        print("PLAYER_HANDOFF_CLOSE_TAP_RETURNED epoch=\(Date().timeIntervalSince1970)")
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        try requireHittable(miniTitle)
        let after = try nativeMiniPlayerBounds()
        print("PLAYER_HANDOFF_NATIVE_AFTER epoch=\(Date().timeIntervalSince1970) frame=\(after)")
        XCTAssertEqual(after.minX, before.minX, accuracy: 1)
        XCTAssertEqual(after.minY, before.minY, accuracy: 1)
        XCTAssertEqual(after.width, before.width, accuracy: 1)
        XCTAssertEqual(after.height, before.height, accuracy: 1)
        XCTAssertEqual(miniTitle.label, firstTitle)
        capturePlayerScreenshot("Handoff-native-accessory-after")
    }

    private func nativeMiniPlayerBounds() throws -> CGRect {
        let accessory = searchElement("player.accessory")
        try requireHittable(accessory)
        return accessory.frame
    }

    func testFixturePlayerContainerLifecycle() async throws {
        try await launchFixtureApp(queueCatalog: true)
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "container-playlist")
        try require(app.staticTexts[firstTitle].firstMatch)
        try playPlaylistFromBeginning()
        try tap(app.buttons["Pause"].firstMatch, named: "container-pause-before-opening")

        let miniTitle = app.staticTexts["player.mini.title"].firstMatch
        let close = app.buttons["Fermer le lecteur"].firstMatch
        try requireHittable(miniTitle)
        XCTAssertEqual(miniTitle.label, firstTitle)
        try tap(miniTitle, named: "container-open-first-time")
        try requireHittable(close)
        try requireHittable(app.buttons["File d'attente"])
        capturePlayerScreenshot("Container-expanded-original-Minidisc-layout")

        let position = searchElement("Position de lecture")
        try requireHittable(position)
        captureHierarchy("container-before-horizontal-seek")
        position.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.1,
                   thenDragTo: position.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.5)))
        let sought = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            ((try? playbackSeconds(position)) ?? 0) >= 30
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [sought], timeout: 5), .completed,
                       "Dragging the scrubber must seek without dismissing the player.")
        try requireHittable(close)
        captureHierarchy("container-seek-preserves-presentation")

        try tap(close, named: "container-close-button")
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        try requireHittable(miniTitle)
        XCTAssertEqual(miniTitle.label, firstTitle)
        try requireHittable(app.tabBars.buttons["Accueil"])
        capturePlayerScreenshot("Container-accessory-restored-after-button")

        try tap(miniTitle, named: "container-reopen")
        try requireHittable(close)
        let artwork = searchElement("player.artwork")
        try requireHittable(artwork)
        captureHierarchy("container-before-short-vertical-drag")
        let smallStart = artwork.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        smallStart.press(forDuration: 0.1,
                         thenDragTo: smallStart.withOffset(CGVector(dx: 0, dy: 120)),
                         withVelocity: .slow, thenHoldForDuration: 3.0)
        try requireHittable(close)
        captureHierarchy("container-short-drag-restores-player")

        captureHierarchy("container-before-horizontal-artwork-swipe")
        artwork.swipeLeft()
        let nextTrack = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            app.staticTexts.matching(identifier: secondTitle).allElementsBoundByIndex.contains { $0.isHittable }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [nextTrack], timeout: 5), .completed,
                       "A horizontal artwork swipe must change track without dismissing the player.")
        try requireHittable(close)
        if app.buttons["Pause"].firstMatch.exists {
            try tap(app.buttons["Pause"].firstMatch, named: "container-pause-after-swipe")
        }

        try tap(app.buttons["File d'attente"], named: "container-show-queue")
        let queueTrack = searchElement("queue.track.ux-search-song-prefix.0")
        try requireHittable(queueTrack)
        capturePlayerScreenshot("Container-queue-preserves-Minidisc-controls")
        captureHierarchy("container-before-queue-scroll")
        queueTrack.swipeUp()
        try requireHittable(close)
        try tap(close, named: "container-close-directly-from-queue")
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        try requireHittable(miniTitle)
        XCTAssertEqual(miniTitle.label, secondTitle)
        capturePlayerScreenshot("Container-accessory-restored-directly-from-queue")
        try tap(miniTitle, named: "container-reopen-after-queue")
        try requireHittable(close)
        try requireHittable(artwork)
        capturePlayerScreenshot("Container-artwork-restored-after-queue-dismissal")

        captureHierarchy("container-before-dismissal-drag")
        let dragStart = artwork.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2))
        let dragEnd = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        dragStart.press(forDuration: 0.1, thenDragTo: dragEnd,
                        withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(close.waitForNonExistence(timeout: 5),
                      "A large downward artwork drag must detach the expanded player.")
        try requireHittable(miniTitle)
        XCTAssertEqual(miniTitle.label, secondTitle)
        try requireHittable(app.tabBars.buttons["Accueil"])
        capturePlayerScreenshot("Container-accessory-restored-after-drag")

        try tap(miniTitle, named: "container-reopen-after-drag")
        try requireHittable(close)
        try requireHittable(position)
        try tap(close, named: "container-final-close")
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        try requireHittable(miniTitle)
    }

    func testFixturePlayerAfterFocusedSearch() async throws {
        try await launchFixtureApp()
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "search-player-playlist")
        try require(app.staticTexts[firstTitle].firstMatch)
        try playPlaylistFromBeginning()
        try tap(app.buttons["Pause"].firstMatch, named: "search-player-pause")
        try tapTab("Recherche")
        try tap(app.searchFields.firstMatch, named: "search-player-focus-search")
        try require(app.keyboards.firstMatch)
        capturePlayerScreenshot("Container-search-keyboard-before-opening")
        // The native search keyboard covers the bottom accessory until search is dismissed.
        XCTAssertFalse(app.staticTexts["player.mini.title"].firstMatch.isHittable)
        try tap(app.buttons["Fermer"].firstMatch, named: "search-player-dismiss-search")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        try tap(app.staticTexts["player.mini.title"].firstMatch, named: "search-player-open")
        let close = app.buttons["Fermer le lecteur"].firstMatch
        try requireHittable(close)
        capturePlayerScreenshot("Container-opened-after-focused-search")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "The search keyboard must remain dismissed while the player is open.")
        try requireHittable(app.buttons["File d'attente"])
        try tap(close, named: "search-player-close")
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        try requireHittable(app.staticTexts["player.mini.title"].firstMatch)
    }

    private func requireHittable(_ element: XCUIElement, timeout: TimeInterval = 5) throws {
        try require(element, timeout: timeout)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
        guard XCTWaiter.wait(for: [ready], timeout: timeout) == .completed else {
            captureHierarchy("element-not-hittable")
            throw NSError(domain: "MinidiscUXVerification", code: 8,
                          userInfo: [NSLocalizedDescriptionKey: "UI element did not become hittable: \(element.description)"])
        }
    }

    private func capturePlayerScreenshot(_ name: String) {
        captureHierarchy(name)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testFixtureQueueRemovalUndo() async throws {
        let expected = try await openEditableFixtureQueue()
        for id in expected { try require(searchElement(id)) }
        XCTAssertEqual(orderedQueueIdentifiers(), expected)
        let position = searchElement("Position de lecture")
        try require(position)
        let before = try playbackSeconds(position)
        captureHierarchy("queue-edit-original-order")
        try await Task.sleep(for: .seconds(2))

        let removed = queueCell(expected[1])
        captureHierarchy("queue-edit-before-swipe")
        removed.swipeLeft()
        try tap(app.buttons["Retirer de la file d'attente"], named: "queue-edit-remove")
        XCTAssertFalse(removed.exists)
        XCTAssertEqual(orderedQueueIdentifiers(), [expected[0], expected[2]])
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists)
        captureHierarchy("queue-edit-removed")

        let undo = try XCTUnwrap(app.buttons.matching(identifier: "toast.undoQueue").allElementsBoundByIndex.last { $0.isHittable })
        try tap(undo, named: "queue-edit-undo")
        try require(searchElement(expected[1]))
        XCTAssertEqual(orderedQueueIdentifiers(), expected, "Undo must restore the exact position between its neighbours.")
        XCTAssertTrue(app.staticTexts.matching(identifier: firstTitle).allElementsBoundByIndex.contains { $0.isHittable })
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists)
        XCTAssertGreaterThan(try playbackSeconds(position), before, "Editing future tracks must keep the current audio advancing.")
        captureHierarchy("queue-edit-restored-order-and-playback")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Pause"].firstMatch, named: "queue-undo-finished")
    }

    func testFixtureQueueReorderAndSave() async throws {
        let expected = try await openEditableFixtureQueue()
        let sourceHandle = queueCell(expected[2]).images["Réorganiser"]
        let targetHandle = queueCell(expected[1]).images["Réorganiser"]
        try require(sourceHandle)
        try require(targetHandle)
        captureHierarchy("queue-edit-before-native-reorder")
        sourceHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.6, thenDragTo: targetHandle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        captureHierarchy("queue-edit-after-native-reorder")
        let reordered = [expected[0], expected[2], expected[1]]
        guard orderedQueueIdentifiers() == reordered else {
            throw NSError(domain: "MinidiscUXVerification", code: 6,
                          userInfo: [NSLocalizedDescriptionKey: "Native drag did not produce the expected queue order."])
        }
        XCTAssertTrue(app.buttons["Pause"].firstMatch.exists)
        captureHierarchy("queue-edit-native-reorder-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Pause"].firstMatch, named: "queue-edit-finished")

        let menu = try XCTUnwrap(app.buttons.matching(identifier: "Plus d'options").allElementsBoundByIndex.first {
            $0.frame.width >= 44 && $0.isHittable
        })
        try tap(menu, named: "queue-save-menu")
        try tap(app.buttons["queue.savePlaylist"], named: "queue-save-direct-name-form")
        let name = app.textFields["playlist.new.name"]
        try enter("File UX", into: name)
        XCTAssertEqual(name.value as? String, "File UX")
        captureHierarchy("queue-save-four-tracks-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["playlist.new.save"], named: "queue-save-playlist")
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        let mutations = try await fixtureMutations()
        let creation = try XCTUnwrap(mutations.first { $0.endpoint == "createPlaylist" })
        let addition = try XCTUnwrap(mutations.last { $0.endpoint == "updatePlaylist" })
        XCTAssertEqual(creation.name, "File UX")
        XCTAssertEqual(addition.playlistId, creation.playlistId)
        XCTAssertEqual(addition.songIds, ["ux-song-1", "ux-song-2", "ux-search-song-exact", "ux-search-song-prefix"])
        captureHierarchy("queue-save-playlist-order-persisted")
        try await Task.sleep(for: .seconds(2))
    }

    private func openEditableFixtureQueue() async throws -> [String] {
        try await launchFixtureApp(queueCatalog: true)
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "queue-edit-playlist")
        try require(app.staticTexts["Aurore au piano"].firstMatch)
        try playPlaylistFromBeginning()
        try require(app.buttons["Pause"].firstMatch)
        XCTAssertEqual(try miniPlayerTitle().label, firstTitle)
        let miniTitle = try miniPlayerTitle()
        captureHierarchy("queue-edit-before-full-player")
        miniTitle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        try tap(app.buttons["File d'attente"], named: "queue-edit-open")

        let expected = ["queue.track.ux-song-2.0", "queue.track.ux-search-song-prefix.0", "queue.track.ux-search-song-exact.0"]
        for id in expected { try require(searchElement(id)) }
        XCTAssertEqual(orderedQueueIdentifiers(), expected)
        return expected
    }

    private func queueCell(_ identifier: String) -> XCUIElement {
        app.cells.containing(.any, identifier: identifier).firstMatch
    }

    private func orderedQueueIdentifiers() -> [String] {
        let texts = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "queue.track."))
            .allElementsBoundByIndex
        var seen = Set<String>()
        let rows = texts.compactMap { row -> (String, CGFloat)? in
            let identifier = row.identifier
            return seen.insert(identifier).inserted ? (identifier, row.frame.minY) : nil
        }
        return rows.sorted { $0.1 < $1.1 }.map { $0.0 }
    }

    func testFixtureSearchRankingAndFilters() async throws {
        try await launchFixtureApp(searchCatalog: true)
        try tapTab("Recherche")
        try submitSearch("aurore")

        // The fixture returns the prefix song first; the exact song must win the top slot.
        let exactSong = "song:ux-search-song-exact"
        let prefixSong = "song:ux-search-song-prefix"
        try assertTopSearchResult(id: exactSong, title: "Aurore")
        XCTAssertFalse(searchElement("search.result.\(exactSong)").exists,
                       "The top result must not be duplicated in its ordinary section.")
        captureHierarchy("search-top-exact-song")
        try await Task.sleep(for: .seconds(2))

        let expected: [(scope: String, ids: Set<String>)] = [
            ("songs", [exactSong, prefixSong]),
            ("albums", ["album:ux-search-album"]),
            ("artists", ["artist:ux-search-artist"]),
            ("playlists", ["playlist:ux-search-playlist"])
        ]
        for item in expected {
            try selectSearchScope(item.scope)
            for id in item.ids { try require(searchElement("search.result.\(id)")) }
            XCTAssertEqual(searchResultIdentifiers(prefix: "search.result."),
                           Set(item.ids.map { "search.result.\($0)" }),
                           "Each filter must expose exactly its fixture records, without another result type.")
            XCTAssertTrue(searchResultIdentifiers(prefix: "search.topResult.").isEmpty)
            captureHierarchy("search-filter-\(item.scope)")
            try await Task.sleep(for: .seconds(2))
        }
        try selectSearchScope("all")
        try assertTopSearchResult(id: exactSong, title: "Aurore")
        captureHierarchy("search-all-restored")
        try await Task.sleep(for: .seconds(2))
    }

    func testFixtureSearchPlaylistNavigation() async throws {
        try await launchFixtureApp(searchCatalog: true)
        try tapTab("Recherche")
        try submitSearch("Aurore du dimanche")
        let playlistID = "playlist:ux-search-playlist"
        try assertTopSearchResult(id: playlistID, title: "Aurore du dimanche")
        captureHierarchy("search-top-exact-playlist")
        try await Task.sleep(for: .seconds(2))
        try tap(searchElement("search.topResult.\(playlistID)"), named: "search-open-playlist")
        try require(app.buttons["Télécharger la playlist"])
        try require(app.staticTexts["Aurore du dimanche"].firstMatch)
        try require(app.staticTexts["Aurore au piano"].firstMatch)
        try require(app.staticTexts["Aurore"].firstMatch)
        captureHierarchy("search-playlist-destination-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Retour"].firstMatch, named: "search-back-from-playlist")
        try assertTopSearchResult(id: playlistID, title: "Aurore du dimanche")
        XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Aurore du dimanche")
        captureHierarchy("search-query-preserved-after-navigation")
        try await Task.sleep(for: .seconds(2))
    }

    func testFixtureGroupedAdditionToExistingPlaylist() async throws {
        try await launchFixtureApp(searchCatalog: true)
        try openAuroreSelection()
        try submitSearch("Escapade")
        let destination = app.buttons["playlist.destination.ux-playlist"]
        try require(destination)
        XCTAssertFalse(app.buttons["playlist.destination.ux-search-playlist"].exists)
        captureHierarchy("playlist-destination-search-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(destination, named: "playlist-add-selection-existing")
        XCTAssertTrue(destination.waitForNonExistence(timeout: 8))
        let mutations = try await fixtureMutations()
        let addition = try XCTUnwrap(mutations.last { $0.endpoint == "updatePlaylist" })
        XCTAssertEqual(addition.playlistId, "ux-playlist")
        XCTAssertEqual(addition.songIds, ["ux-song-1", "ux-song-2", "ux-search-song-exact", "ux-search-song-prefix"],
                       "The two selected songs must be appended once, in displayed search order.")
        captureHierarchy("playlist-grouped-addition-persisted")
        try await Task.sleep(for: .seconds(2))
    }

    func testFixtureGroupedAdditionToNewPlaylist() async throws {
        try await launchFixtureApp(searchCatalog: true)
        try openAuroreSelection()
        try tap(app.buttons["playlist.destination.new"], named: "playlist-new-form")
        let name = app.textFields["playlist.new.name"]
        try enter("Aurore UX", into: name)
        XCTAssertEqual(name.value as? String, "Aurore UX")
        captureHierarchy("playlist-new-selection-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["playlist.new.save"], named: "playlist-new-save")
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))
        let mutations = try await fixtureMutations()
        let creation = try XCTUnwrap(mutations.first { $0.endpoint == "createPlaylist" })
        let addition = try XCTUnwrap(mutations.last { $0.endpoint == "updatePlaylist" })
        XCTAssertEqual(creation.name, "Aurore UX")
        XCTAssertEqual(addition.playlistId, creation.playlistId)
        XCTAssertEqual(addition.songIds, ["ux-search-song-exact", "ux-search-song-prefix"])
        let result = searchElement("search.result.playlist:\(creation.playlistId)")
        try require(result, timeout: 8)
        XCTAssertTrue(result.label.contains("Aurore UX") || result.staticTexts["Aurore UX"].exists)
        captureHierarchy("playlist-new-grouped-addition-persisted")
        try await Task.sleep(for: .seconds(2))
    }

    private func openAuroreSelection() throws {
        try tapTab("Recherche")
        try submitSearch("aurore")
        try assertTopSearchResult(id: "song:ux-search-song-exact", title: "Aurore")
        try tap(app.buttons["search.selectSongs"], named: "playlist-song-selection")
        let exact = app.buttons["songs.selection.ux-search-song-exact"]
        let prefix = app.buttons["songs.selection.ux-search-song-prefix"]
        // Select in reverse order; committing must still follow the displayed collection order.
        XCTAssertTrue(app.buttons["Tout sélectionner"].exists)
        try tap(prefix, named: "playlist-select-prefix")
        try tap(exact, named: "playlist-select-exact")
        XCTAssertTrue(prefix.isSelected)
        XCTAssertTrue(exact.isSelected)
        XCTAssertTrue(app.buttons["Tout désélectionner"].exists)
        XCTAssertTrue(app.buttons["songs.selection.add"].isEnabled)
        captureHierarchy("playlist-two-songs-selected")
        try tap(app.buttons["songs.selection.add"], named: "playlist-destinations")
        try require(app.buttons["playlist.destination.new"])
    }

    func testFixtureHomePlaylistPriority() async throws {
        try await launchFixtureApp(homeCatalog: true)
        XCTAssertFalse(app.buttons["home.resume.open"].exists)
        XCTAssertFalse(app.buttons["home.resume.playPause"].exists)
        let playlist = app.buttons["home.playlist.ux-playlist"]
        try require(playlist)
        XCTAssertTrue(playlist.isHittable, "A playlist must be visible immediately at the top of Home.")
        XCTAssertTrue(playlist.label.contains("Escapade temporaire"))
        let metadata = ([playlist.label] + playlist.staticTexts.allElementsBoundByIndex.map(\.label)).joined(separator: " ")
        XCTAssertTrue(metadata.contains("Mise à jour"), "The card must expose its localized update date.")
        let changed = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-09-01T12:00:00Z"))
        let relativeDate = changed.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))
        XCTAssertTrue(metadata.contains(relativeDate),
                      "The date must describe the fixture playlist's actual changed timestamp.")
        XCTAssertFalse(metadata.contains("Updated"))
        let firstOtherShelf = searchElement("home.favoriteSongs")
        try require(firstOtherShelf)
        XCTAssertLessThan(playlist.frame.minY, firstOtherShelf.frame.minY)
        captureHierarchy("home-playlists-first-with-update-date")
        try await Task.sleep(for: .seconds(2))
        try tap(playlist, named: "home-priority-playlist-open")
        try require(app.staticTexts[firstTitle].firstMatch)
        try require(app.staticTexts[secondTitle].firstMatch)
        captureHierarchy("home-priority-playlist-destination")
        try await Task.sleep(for: .seconds(2))
    }

    func testFixturePlaylistArtworkAndSongMenu() async throws {
        try await openFixtureArtworkPlaylist()
        let controls = ["shuffle", "play", "download"].map { app.buttons["playlist.detail.\($0)"] }
        var controlFrames: [CGRect] = []
        let screen = app.frame
        for control in controls {
            try require(control)
            XCTAssertTrue(control.isHittable)
            let frame = control.frame
            controlFrames.append(frame)
            XCTAssertGreaterThanOrEqual(frame.width, 44)
            XCTAssertGreaterThanOrEqual(frame.height, 44)
            XCTAssertGreaterThanOrEqual(frame.minX, screen.minX)
            XCTAssertLessThanOrEqual(frame.maxX, screen.maxX)
        }
        for (left, right) in zip(controlFrames, controlFrames.dropFirst()) {
            XCTAssertLessThanOrEqual(left.maxX, right.minX, "Playlist controls must not overlap.")
        }
        captureHierarchy("playlist-detail-bright-artwork-header")
        try await Task.sleep(for: .seconds(3))

        let songMenu = searchElement("playlist.song.menu.ux-song-1")
        try scrollPlaylistTo(songMenu, named: "first-song-menu")
        try tap(songMenu, named: "playlist-detail-song-menu-open")
        try require(app.buttons["Informations"])
        captureHierarchy("playlist-detail-song-menu-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Informations"], named: "playlist-detail-song-information")
        try require(app.navigationBars["Informations"])
        // LabeledContent exposes its label and value as one accessibility element.
        for label in ["Titre, \(firstTitle)", "Artiste, Atelier Minidisc"] {
            let value = app.staticTexts[label]
            try require(value)
            XCTAssertTrue(value.isHittable, "The sheet must show the exact selected fixture track.")
        }
        captureHierarchy("playlist-detail-exact-song-information")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Terminé"], named: "playlist-detail-close-information")

        let lastTitle = app.staticTexts["Couleur du jour 12"].firstMatch
        try scrollPlaylistTo(lastTitle, named: "last-song")
        captureHierarchy("playlist-detail-scrolled-last-song")
        try await Task.sleep(for: .seconds(3))
    }

    func testFixturePlaylistArtworkLargeText() async throws {
        try await openFixtureArtworkPlaylist(contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        captureHierarchy("playlist-detail-xxxl-artwork-top")
        try await Task.sleep(for: .seconds(3))
        let title = searchElement("playlist.detail.title")
        try scrollPlaylistTo(title, named: "large-title")
        XCTAssertEqual(title.label, "Escapade temporaire")
        XCTAssertLessThanOrEqual(title.frame.width, app.frame.width)
        captureHierarchy("playlist-detail-xxxl-title-and-metadata")
        try await Task.sleep(for: .seconds(3))
        let songMenu = searchElement("playlist.song.menu.ux-song-2")
        try scrollPlaylistTo(songMenu, named: "large-long-song")
        XCTAssertGreaterThanOrEqual(songMenu.frame.width, 44)
        XCTAssertGreaterThanOrEqual(songMenu.frame.height, 44)
        captureHierarchy("playlist-detail-xxxl-long-song-row")
        try await Task.sleep(for: .seconds(3))
    }

    func testFixturePlaylistGeneratedArtwork() async throws {
        try await launchFixtureApp(playlistArtworkCatalog: true)
        try openBrowse("Listes de lecture")
        try tap(app.staticTexts["Palette générée"].firstMatch, named: "playlist-detail-open-generator-fixture")
        try require(searchElement("playlist.detail.title"))
        XCTAssertEqual(searchElement("playlist.detail.title").label, "Palette générée")
        try tap(app.buttons["Plus d'options"].firstMatch, named: "playlist-detail-options")
        try tap(app.buttons["Modifier"], named: "playlist-detail-edit-cover")
        try require(app.textFields["Titre de la liste de lecture"])
        let carousel = app.scrollViews.firstMatch
        try require(carousel)
        let prism = searchElement("playlist.cover.option.prism")
        for attempt in 0..<4 {
            // XCTest reports an error when querying hittability of a fully offscreen
            // carousel option. Read its geometry before asking for a hit point.
            if prism.exists, carousel.frame.contains(CGPoint(x: prism.frame.midX, y: prism.frame.midY)),
               prism.isHittable { break }
            captureHierarchy("before-playlist-cover-page-\(attempt)")
            carousel.swipeLeft(velocity: .slow)
            captureHierarchy("after-playlist-cover-page-\(attempt)")
        }
        try tap(prism, named: "playlist-detail-select-prism")
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: prism)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 3), .completed)
        captureHierarchy("playlist-detail-generated-cover-picker")
        try await Task.sleep(for: .seconds(3))
        try tap(app.buttons["Enregistrer"].firstMatch, named: "playlist-detail-save-generated-cover")
        try require(searchElement("playlist.detail.title"), timeout: 10)
        XCTAssertEqual(searchElement("playlist.detail.title").label, "Palette générée")
        XCTAssertFalse(app.textFields["Titre de la liste de lecture"].exists)
        captureHierarchy("playlist-detail-generated-cover-saved")
        try await Task.sleep(for: .seconds(3))
    }

    func testFixturePlayerAlbumNavigationPreservesTabAndBackStack() async throws {
        try await openFixtureArtworkPlaylist()
        try tap(app.buttons["playlist.detail.play"], named: "album-navigation-start-playback")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        try openCurrentPlayer(title: firstTitle, named: "album-navigation-open-player")
        let before = try playbackSeconds(searchElement("Position de lecture"))
        try openAlbumFromPlayer()
        XCTAssertTrue(app.tabBars.buttons["Accueil"].isSelected)

        // Opening the same album again reveals the current page instead of adding a duplicate.
        try openCurrentPlayer(title: firstTitle, named: "album-navigation-reopen-player")
        XCTAssertGreaterThanOrEqual(try playbackSeconds(searchElement("Position de lecture")), before)
        try await assertPlayheadAdvances()
        try tap(app.buttons["Pause"].firstMatch, named: "album-navigation-pause")
        try openAlbumFromPlayer()
        try tapBack(named: "album-navigation-back-once")
        XCTAssertEqual(searchElement("playlist.detail.title").label, "Escapade temporaire")

        for tab in ["Bibliothèque", "Découvrir", "Recherche"] {
            try tapTab(tab)
            if tab == "Recherche" { try submitSearch("Matin tranquille") }
            try openCurrentPlayer(title: firstTitle, named: "album-navigation-from-\(tab)")
            try openAlbumFromPlayer()
            XCTAssertTrue(app.tabBars.buttons[tab].isSelected)
            XCTAssertFalse(app.buttons["Pause"].exists, "Navigation must preserve a user pause.")
            try tapBack(named: "album-navigation-return-to-\(tab)")
            if tab == "Recherche" {
                XCTAssertEqual(app.searchFields.firstMatch.value as? String, "Matin tranquille")
            } else {
                try require(app.navigationBars[tab])
            }
        }
        captureHierarchy("album-navigation-tabs-and-back-stack")
    }

    func testFixtureOfflinePlaylistShuffleCanRestorePlaylistOrder() async throws {
        try await launchFixtureApp()
        try setOfflineMode(false)
        try await setFixtureState(["queue_catalog": true])
        try tap(app.buttons["home.playlist.ux-playlist"], named: "shuffle-playlist")
        try require(app.staticTexts["Aurore"].firstMatch, timeout: 10)
        if !app.buttons["Retirer le téléchargement"].exists {
            try tap(app.buttons["playlist.detail.download"], named: "shuffle-download")
        }
        try require(app.buttons["Retirer le téléchargement"], timeout: 30)
        try tapBack(named: "shuffle-home")
        try setOfflineMode(true)
        try tap(app.buttons["home.playlist.ux-playlist"], named: "shuffle-offline-playlist")
        try tap(app.buttons["playlist.detail.shuffle"], named: "shuffle-start")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)

        let original = ["ux-song-1", "ux-song-2", "ux-search-song-prefix", "ux-search-song-exact"]
        let titleToID = [firstTitle: original[0], secondTitle: original[1],
                         "Aurore au piano": original[2], "Aurore": original[3]]
        let miniTitle = app.staticTexts["player.mini.title"]
        let firstID = try XCTUnwrap(titleToID[miniTitle.label])
        try tap(miniTitle, named: "shuffle-player")
        try require(app.buttons["Fermer le lecteur"])
        try await assertPlayheadAdvances()
        try tap(app.buttons["Pause"].firstMatch, named: "shuffle-pause")
        if orderedQueueIdentifiers().isEmpty {
            try tap(app.buttons["File d'attente"], named: "shuffle-show-queue")
        }
        try require(app.buttons["Lecture aléatoire activée"])
        let upNext = orderedQueueIdentifiers()
        XCTAssertEqual(upNext.count, 3)
        XCTAssertEqual(Set(upNext + ["queue.track.\(firstID).0"]),
                       Set(original.map { "queue.track.\($0).0" }))
        captureHierarchy("shuffle-offline-active")

        try tap(app.buttons["Fermer le lecteur"], named: "shuffle-close")
        let nextTitle = try XCTUnwrap(titleToID.first { "queue.track.\($0.value).0" == upNext.first }?.key)
        try tap(try visibleMiniPlayerButton("Passer au suivant"), named: "shuffle-next")
        let nextAppears = expectation(for: NSPredicate(format: "label == %@", nextTitle), evaluatedWith: miniTitle)
        await fulfillment(of: [nextAppears], timeout: 8)
        try tap(miniTitle, named: "shuffle-reopen")
        try require(app.buttons["Fermer le lecteur"])
        if orderedQueueIdentifiers().isEmpty {
            try tap(app.buttons["File d'attente"], named: "shuffle-reopen-queue")
        }
        try require(app.buttons["Lecture aléatoire activée"])
        XCTAssertEqual(orderedQueueIdentifiers(), Array(upNext.dropFirst()))
        try tap(app.buttons["Lecture aléatoire activée"], named: "shuffle-disable")
        try require(app.buttons["Lecture aléatoire désactivée"])
        let nextID = try XCTUnwrap(titleToID[nextTitle])
        let index = try XCTUnwrap(original.firstIndex(of: nextID))
        XCTAssertEqual(orderedQueueIdentifiers(), original.dropFirst(index + 1).map { "queue.track.\($0).0" })
        captureHierarchy("shuffle-offline-original-order-restored")
        try tap(app.buttons["Fermer le lecteur"], named: "shuffle-close-restored")
        XCTAssertEqual(miniTitle.label, nextTitle)
        try tap(try visibleMiniPlayerButton("Pause"), named: "shuffle-finish-paused")
        try tapBack(named: "shuffle-return-home")
        try setOfflineMode(false)
    }

    func testFixturePlayerAlbumNavigationOffline() async throws {
        try await launchFixtureApp()
        try tap(app.staticTexts["Escapade temporaire"].firstMatch, named: "offline-album-playlist")
        try require(app.staticTexts[firstTitle].firstMatch, timeout: 10)
        if app.buttons["Télécharger la playlist"].exists {
            try tap(app.buttons["Télécharger la playlist"], named: "offline-album-download")
        }
        try require(app.buttons["Retirer le téléchargement"], timeout: 30)
        try tap(app.buttons["playlist.detail.play"], named: "offline-album-start")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        try tap(try visibleMiniPlayerButton("Pause"), named: "offline-album-pause")
        try tapBack(named: "offline-album-return-home")
        try setOfflineMode(true)
        try tapTab("Bibliothèque")
        try openCurrentPlayer(title: firstTitle, named: "offline-album-open-player")
        try openAlbumFromPlayer()
        XCTAssertTrue(app.tabBars.buttons["Bibliothèque"].isSelected)
        try require(app.staticTexts[secondTitle].firstMatch, timeout: 10)
        XCTAssertFalse(app.buttons["Pause"].exists)
        captureHierarchy("album-navigation-downloaded-offline")
        try tapBack(named: "offline-album-return-library")
        try require(app.navigationBars["Bibliothèque"])
        try tapTab("Accueil")
        try setOfflineMode(false)
    }

    private func openAlbumFromPlayer() throws {
        try tap(app.buttons["player.moreOptions"], named: "album-navigation-menu")
        let action = app.buttons["player.goToAlbum"]
        try require(action)
        XCTAssertTrue(action.isEnabled)
        try tap(action, named: "album-navigation-go")
        XCTAssertTrue(app.buttons["Fermer le lecteur"].waitForNonExistence(timeout: 5))
        try require(app.staticTexts["Horizons de test"].firstMatch, timeout: 10)
        XCTAssertFalse(app.sheets.firstMatch.exists)
    }

    private func setOfflineMode(_ enabled: Bool) throws {
        try tap(app.buttons["Réglages"], named: "album-navigation-settings")
        try tap(app.buttons["Application"], named: "album-navigation-application-settings")
        let row = app.switches["offline-mode-toggle"].firstMatch
        try require(row)
        let toggle = row.switches.firstMatch.exists ? row.switches.firstMatch : row
        if (toggle.value as? String == "1") != enabled {
            try tap(toggle, named: "album-navigation-offline-toggle")
        }
        XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
        try tapBack(named: "album-navigation-settings-back")
        try tap(app.buttons["Fermer"], named: "album-navigation-settings-close")
    }

    func testFixturePlaylistMenuAndRowPlayback() async throws {
        try await openFixtureArtworkPlaylist()
        try tap(app.buttons["playlist.detail.play"], named: "playlist-detail-start-first-song")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        try tap(try visibleMiniPlayerButton("Pause"), named: "playlist-detail-pause-first-song")
        let miniControl = try visibleMiniPlayerButton("Lecture")
        let controlFrame = miniControl.frame
        let miniRegion = CGRect(x: 0, y: controlFrame.minY - 8, width: app.frame.width,
                                height: controlFrame.height + 16)
        func miniContains(_ title: String) -> Bool {
            app.staticTexts.matching(identifier: title).allElementsBoundByIndex.contains {
                $0.frame.intersects(miniRegion)
            }
        }
        XCTAssertTrue(miniContains(firstTitle))

        // Open another song's menu: an accidental row tap would change the current track.
        let menu = searchElement("playlist.song.menu.ux-song-2")
        try scrollPlaylistTo(menu, named: "second-song-menu")
        try tap(menu, named: "playlist-detail-second-song-menu")
        let info = app.buttons["Informations"]
        try require(info)
        XCTAssertTrue(miniContains(firstTitle), "Opening a future song's menu must preserve the paused current song.")
        captureHierarchy("playlist-detail-menu-preserves-current-track")
        try await Task.sleep(for: .seconds(2))

        // Dismiss outside the observed menu, in the artwork's left margin.
        // Avoid the unrelated Informations sheet's simulator animation wait.
        let artwork = searchElement("playlist.detail.artwork").frame
        let point = CGVector(dx: max(8, info.frame.minX / 3), dy: max(125, artwork.midY))
        captureHierarchy("before-dismiss-playlist-song-menu")
        app.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
        captureHierarchy("after-dismiss-playlist-song-menu")
        XCTAssertFalse(info.exists)

        let rowTitle = try XCTUnwrap(app.staticTexts.matching(identifier: secondTitle).allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.maxY < miniRegion.minY
        })
        try tap(rowTitle, named: "playlist-detail-play-second-song-row")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        XCTAssertTrue(miniContains(secondTitle))
        try openCurrentPlayer(title: secondTitle, named: "playlist-detail-row-player")
        try await assertPlayheadAdvances()
        captureHierarchy("playlist-detail-row-starts-exact-song-and-audio")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Pause"].firstMatch, named: "playlist-detail-row-playback-paused")
    }

    func testFixturePlaylistFeaturedArtistNavigation() async throws {
        try await launchFixtureApp(playlistArtworkCatalog: true)
        try openBrowse("Listes de lecture")
        try tap(app.staticTexts["Palette générée"].firstMatch, named: "playlist-detail-open-featured-fixture")
        try require(searchElement("playlist.detail.title"))
        XCTAssertEqual(searchElement("playlist.detail.title").label, "Palette générée")

        let artist = app.buttons["playlist.featured.artist.ux-artist"]
        try scrollPlaylistTo(artist, named: "featured-artist")
        XCTAssertTrue(artist.label.contains("Atelier Minidisc"))
        let heading = app.staticTexts["Artistes en vedette"]
        try require(heading)
        XCTAssertTrue(heading.isHittable)
        XCTAssertLessThan(heading.frame.maxY, artist.frame.minY)
        captureHierarchy("playlist-detail-featured-artists-shelf")
        try await Task.sleep(for: .seconds(3))

        try await setFixtureState(["reset_requests": true])
        try tap(artist, named: "playlist-detail-featured-artist-open")
        try require(app.buttons["Informations"].firstMatch, timeout: 10)
        XCTAssertTrue(app.staticTexts.matching(identifier: "Atelier Minidisc").allElementsBoundByIndex.contains {
            $0.frame.intersects(app.frame) && $0.isHittable
        })
        let requests = try await fixtureRequests()
        // The album index can satisfy getArtist locally; the artist page still
        // requests its extra information with the destination's exact ID.
        XCTAssertTrue(requests.contains {
            ["getArtist", "getArtistInfo2"].contains($0.endpoint) && $0.id == "ux-artist"
        }, "The card must open the exact synthetic artist, not another artist with a similar label.")
        captureHierarchy("playlist-detail-featured-artist-destination")
        try await Task.sleep(for: .seconds(3))
    }

    private func openFixtureArtworkPlaylist(contentSize: String? = nil) async throws {
        try await launchFixtureApp(playlistArtworkCatalog: true, contentSize: contentSize)
        try tap(app.buttons["home.playlist.ux-playlist"], named: "playlist-detail-open-bright-fixture")
        try require(searchElement("playlist.detail.artwork"), timeout: 10)
        let title = searchElement("playlist.detail.title")
        try require(title)
        XCTAssertEqual(title.label, "Escapade temporaire")
        // Owner and update metadata must belong to this synthetic playlist.
        // The normal probe also reaches the 14th song to reject a stale two-track detail.
        let metadata = searchElement("playlist.detail.metadata")
        try require(metadata)
        try require(metadata.staticTexts["test"])
        XCTAssertTrue(metadata.staticTexts.allElementsBoundByIndex.contains { $0.label.contains("Mise à jour") })
    }

    private func scrollPlaylistTo(_ element: XCUIElement, named name: String) throws {
        let collection = app.collectionViews.firstMatch
        try require(collection)
        for attempt in 0..<8 {
            if element.exists {
                let frame = element.frame
                if frame.minY >= 115, frame.maxY <= app.frame.maxY - 150, element.isHittable { return }
            }
            captureHierarchy("before-playlist-scroll-\(name)-\(attempt)")
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: collection.frame.midX, dy: app.frame.maxY - 210))
            let end = origin.withOffset(CGVector(dx: collection.frame.midX, dy: app.frame.maxY - 430))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
            captureHierarchy("after-playlist-scroll-\(name)-\(attempt)")
        }
        try require(element)
        XCTAssertTrue(element.isHittable && element.frame.minY >= 115 && element.frame.maxY <= app.frame.maxY - 150,
                      "The requested playlist content must be visible above the mini-player after ordinary scrolling.")
    }

    func testFixtureSearchVisibleAndSelectionHeader() async throws {
        try await launchFixtureApp(searchCatalog: true)
        try tapTab("Recherche")
        try require(app.searchFields.firstMatch)
        XCTAssertTrue(app.searchFields.firstMatch.isHittable, "Search must be available without a reveal gesture.")
        captureHierarchy("search-open-field-visible")
        try await Task.sleep(for: .seconds(2))
        try submitSearch("aurore")
        try assertTopSearchResult(id: "song:ux-search-song-exact", title: "Aurore")
        try assertSelectionBelowSearchScopes()
        captureHierarchy("search-top-result-selection-header")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["search.selectSongs"], named: "search-header-selection-open")
        try require(app.buttons["songs.selection.ux-search-song-exact"])
        try require(app.buttons["songs.selection.ux-search-song-prefix"])
        let cancel = try XCTUnwrap(app.buttons.matching(identifier: "Annuler").allElementsBoundByIndex.last { $0.isHittable })
        try tap(cancel, named: "search-header-selection-close")
        try selectSearchScope("songs")
        try require(searchElement("search.result.song:ux-search-song-exact"))
        try assertSelectionBelowSearchScopes()
        captureHierarchy("search-songs-selection-header")
        try await Task.sleep(for: .seconds(2))
        try selectSearchScope("playlists")
        try require(searchElement("search.result.playlist:ux-search-playlist"))
        XCTAssertFalse(app.buttons["search.selectSongs"].exists)
        captureHierarchy("search-scopes-clipped-at-trailing-edge")
        try await Task.sleep(for: .seconds(2))
        try tapTab("Accueil")
        try tapTab("Recherche")
        try require(app.searchFields.firstMatch)
        XCTAssertTrue(app.searchFields.firstMatch.isHittable)
        captureHierarchy("search-return-field-still-visible")
        try await Task.sleep(for: .seconds(2))
    }

    func testFixtureAlbumIndexListAndGrid() async throws {
        try await launchFixtureApp(browseCatalog: true)
        try openBrowse("Albums")
        try assertInlineTitle("Albums")
        try prepareBrowseList(title: "Albums", layoutID: "browse.albums.layout", sortLabel: "Recently Added")
        try refreshBrowseCatalog(identifierPrefix: "browse.album.ux-browse-album-", named: "albums")
        try await verifyAlphabetJumps(recordPrefix: "browse.album.", fixtureKind: "album", context: "albums-list")
        XCTAssertEqual(try browseSortButton(title: "Albums").label, "Name")
        let layout = app.buttons["browse.albums.layout"]
        try require(layout)
        XCTAssertEqual(layout.label, "Vue en grille")
        try tap(layout, named: "albums-switch-to-grid")
        XCTAssertEqual(layout.label, "Vue en liste")
        try await verifyAlphabetJumps(recordPrefix: "browse.album.", fixtureKind: "album", context: "albums-grid")
    }

    func testFixtureArtistIndexListAndGrid() async throws {
        try await launchFixtureApp(browseCatalog: true)
        try openBrowse("Artistes")
        try assertInlineTitle("Artistes")
        try prepareBrowseList(title: "Artistes", layoutID: "browse.artists.layout", sortLabel: "Album Count")
        try refreshBrowseCatalog(identifierPrefix: "browse.artist.ux-browse-artist-", named: "artists")
        try await verifyAlphabetJumps(recordPrefix: "browse.artist.", fixtureKind: "artist", context: "artists-list")
        XCTAssertEqual(try browseSortButton(title: "Artistes").label, "Name")
        let layout = app.buttons["browse.artists.layout"]
        try require(layout)
        XCTAssertEqual(layout.label, "Vue en grille")
        try tap(layout, named: "artists-switch-to-grid")
        XCTAssertEqual(layout.label, "Vue en liste")
        try await verifyAlphabetJumps(recordPrefix: "browse.artist.", fixtureKind: "artist", context: "artists-grid")
    }

    func testFixtureFavoriteIndexWithoutSongsHeader() async throws {
        try await launchFixtureApp(browseCatalog: true)
        try openBrowse("Favoris")
        try assertInlineTitle("Favoris")
        XCTAssertFalse(app.staticTexts.matching(identifier: "Titres").allElementsBoundByIndex.contains { $0.isHittable })
        captureHierarchy("favorites-without-redundant-songs-header")
        try await Task.sleep(for: .seconds(2))
        try await verifyAlphabetJumps(recordPrefix: "favorites.song.", fixtureKind: "song", context: "favorites")
    }

    func testFixtureDownloadAlphabetIndex() async throws {
        try await launchFixtureApp(browseCatalog: true)
        try openBrowse("Listes de lecture")
        try tap(app.staticTexts["Index alphabétique"].firstMatch, named: "downloads-open-alphabet-playlist")
        try require(app.staticTexts["Aube 01"].firstMatch)
        if !app.buttons["Retirer le téléchargement"].exists {
            try tap(app.buttons["Télécharger la playlist"], named: "downloads-prepare-alphabet-fixture")
            try require(app.buttons["Retirer le téléchargement"], timeout: 30)
        }
        try tapBack(named: "downloads-back-to-playlists")
        try tapBack(named: "downloads-back-to-library")
        try tap(app.buttons["Téléchargements"], named: "downloads-index-open")
        try assertInlineTitle("Téléchargements")
        try await verifyAlphabetJumps(recordPrefix: "downloads.album.", fixtureKind: "album", context: "downloads")
    }

    func testFixtureFavoriteAlbumAndArtistIndex() async throws {
        try await launchFixtureApp(browseCatalog: true)
        try openBrowse("Favoris")
        // Neither initial belongs to a favorite song: the index must reach the other
        // typed sections even when their rows have never been materialized onscreen.
        for (letter, label) in [("H", "Horizons de test, Atelier Minidisc, 2026"), ("I", "Iris Ensemble, 0 album")] {
            try tap(searchElement("alphabet.jump.#"), named: "favorites-mixed-return-to-songs")
            try tap(searchElement("alphabet.jump.\(letter)"), named: "favorites-mixed-jump-\(letter)")
            let row = app.buttons[label]
            try require(row)
            XCTAssertTrue(row.isHittable && row.frame.intersects(app.frame))
            captureHierarchy("favorites-mixed-index-\(letter)-confirmed")
            try await Task.sleep(for: .seconds(2))
        }
    }

    func testFixtureBrowseCompactTitles() async throws {
        try await launchFixtureApp(browseCatalog: true)
        for title in ["Listes de lecture", "Titres"] {
            try openBrowse(title)
            try assertInlineTitle(title)
            captureHierarchy(title == "Titres" ? "songs-inline-navigation-title" : "playlists-inline-navigation-title")
            try await Task.sleep(for: .seconds(2))
            try tapBack(named: "browse-title-back")
        }
    }

    func testFixtureDiscoverStationPlayback() async throws {
        try await launchFixtureApp(queueCatalog: true, homeCatalog: true)
        try tapTab("Découvrir")
        let station = searchElement("discover.station.ux-search-artist")
        try require(station, timeout: 10)
        try assertStationCardLabels(station)
        XCTAssertFalse(searchElement("discover.freshReleases").exists)
        captureHierarchy("discover-stations-without-empty-fresh-releases")
        try await Task.sleep(for: .seconds(2))
        try await setFixtureState(["reset_requests": true])
        try tap(station, named: "discover-play-aurore-station")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        try openCurrentPlayer(title: "Aurore", named: "discover-station-player")
        try await assertPlayheadAdvances()
        let requests = try await fixtureRequests()
        XCTAssertTrue(requests.contains { $0.endpoint == "getSimilarSongs2" && $0.id == "ux-search-artist" },
                      "The tapped card must seed the artist mix with the exact favorite artist ID.")
        captureHierarchy("discover-station-seed-and-audio-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Pause"].firstMatch, named: "discover-station-paused")
    }

    func testFixtureDiscoverIllustratedShuffle() async throws {
        try await launchFixtureApp(queueCatalog: true, homeCatalog: true)
        try tapTab("Découvrir")
        let shuffle = searchElement("discover.smartShuffle")
        try require(shuffle, timeout: 10)
        try scrollHomeTo(shuffle, named: "discover-shuffle-card")
        captureHierarchy("discover-illustrated-smart-shuffle-card")
        try await Task.sleep(for: .seconds(2))
        try tap(shuffle, named: "discover-smart-shuffle-start")
        try require(app.buttons["Pause"].firstMatch, timeout: 8)
        let mini = try XCTUnwrap(app.staticTexts.allElementsBoundByIndex.first {
            $0.frame.minY > app.frame.midY && $0.frame.maxY < app.frame.maxY && $0.isHittable
                && ([firstTitle, secondTitle, "Aurore", "Aurore au piano", "Rivière", "Reflets"].contains($0.label)
                    || $0.label.hasPrefix("Repère "))
        })
        try tap(mini, named: "discover-shuffle-player")
        try await assertPlayheadAdvances()
        try tap(app.buttons["File d'attente"], named: "discover-shuffle-queue")
        XCTAssertGreaterThanOrEqual(orderedQueueIdentifiers().count, 2)
        captureHierarchy("discover-smart-shuffle-audio-and-queue-confirmed")
        try await Task.sleep(for: .seconds(2))
        try tap(app.buttons["Pause"].firstMatch, named: "discover-shuffle-paused")
    }

    func testFixtureRefinementLargeText() async throws {
        try await captureFixtureStationLargeText()
        let shuffle = searchElement("discover.smartShuffle")
        try scrollCardToTop(shuffle, named: "discover-large-shuffle")
        XCTAssertLessThanOrEqual(shuffle.frame.maxY, app.frame.maxY - 110)
        captureHierarchy("discover-large-text-shuffle-card")
        try await Task.sleep(for: .seconds(3))
        try tapTab("Recherche")
        try require(app.searchFields.firstMatch)
        XCTAssertTrue(app.searchFields.firstMatch.isHittable)
        try submitSearch("aurore")
        try assertTopSearchResult(id: "song:ux-search-song-exact", title: "Aurore")
        try assertSelectionBelowSearchScopes()
        captureHierarchy("search-large-text-selection-header")
        try await Task.sleep(for: .seconds(3))
        try tap(app.buttons["search.selectSongs"], named: "search-large-text-selection-open")
        try require(app.buttons["songs.selection.ux-search-song-exact"])
        try require(app.buttons["songs.selection.ux-search-song-prefix"])
        captureHierarchy("search-large-text-selection-sheet")
        try await Task.sleep(for: .seconds(3))
    }

    private func assertStationCardLabels(_ station: XCUIElement) throws {
        XCTAssertEqual(station.label, "Aurore Ensemble et artistes similaires")
        XCTAssertEqual(station.value as? String, "Station de radio")
        for label in ["Aurore Ensemble et artistes similaires", "Station de radio"] {
            try require(station.descendants(matching: .staticText).matching(identifier: label).firstMatch)
        }
    }

    private func captureFixtureStationLargeText() async throws {
        try await launchFixtureApp(homeCatalog: true, contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        try tapTab("Découvrir")
        let station = searchElement("discover.station.ux-search-artist")
        try require(station, timeout: 10)
        try scrollCardToTop(station, named: "discover-large-station")
        try assertStationCardLabels(station)
        for label in ["Aurore Ensemble et artistes similaires", "Station de radio"] {
            let text = station.descendants(matching: .staticText).matching(identifier: label).firstMatch
            XCTAssertTrue(text.isHittable && text.frame.maxY < app.frame.maxY - 130)
        }
        captureHierarchy("discover-large-text-station-card")
        try await Task.sleep(for: .seconds(3))
    }

    private func openBrowse(_ title: String) throws {
        try tapTab("Bibliothèque")
        try require(app.navigationBars["Bibliothèque"])
        try tap(app.buttons[title], named: "browse-open-\(title)")
        try require(app.navigationBars[title])
    }

    private func scrollCardToTop(_ element: XCUIElement, named name: String) throws {
        // Large cards nearly fill the viewport. Full swipes oscillate past them;
        // use the observed frame to align their top with the visible content edge.
        try require(element)
        let scroll = app.scrollViews.firstMatch
        try require(scroll)
        for _ in 0..<4 {
            let displacement = 124 - element.frame.minY
            if abs(displacement) <= 12 && element.isHittable { return }
            let delta = max(-350, min(350, displacement))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let startY: CGFloat = delta > 0 ? 240 : 650
            let start = origin.withOffset(CGVector(dx: scroll.frame.midX, dy: startY))
            let end = origin.withOffset(CGVector(dx: scroll.frame.midX, dy: startY + delta))
            captureHierarchy("before-align-" + name)
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
            captureHierarchy("after-align-" + name)
        }
        XCTAssertTrue(element.isHittable && element.frame.minY >= 100 && element.frame.minY <= 160,
                      "The card must be aligned inside the viewport before exporting visual proof.")
    }

    private func assertInlineTitle(_ title: String) throws {
        let navigation = app.navigationBars[title]
        try require(navigation)
        XCTAssertLessThanOrEqual(navigation.frame.height, 60,
                                 "At ordinary text size, the browse title must use a compact navigation bar.")
    }

    private func browseSortButton(title: String) throws -> XCUIElement {
        // The current production sort-menu labels are raw enum strings (separate from the localized layout button).
        try XCTUnwrap(app.navigationBars[title].buttons.allElementsBoundByIndex.first {
            ["Recently Added", "Release Year", "Name", "Album Count"].contains($0.label)
        })
    }

    private func prepareBrowseList(title: String, layoutID: String, sortLabel: String) throws {
        let layout = app.buttons[layoutID]
        try require(layout)
        if layout.label == "Vue en liste" { try tap(layout, named: "browse-normalize-list") }
        XCTAssertEqual(layout.label, "Vue en grille")
        try tap(try browseSortButton(title: title), named: "browse-open-sort")
        let option = try XCTUnwrap(app.buttons.matching(identifier: sortLabel).allElementsBoundByIndex.last { $0.isHittable })
        try tap(option, named: "browse-choose-initial-sort")
        XCTAssertEqual(try browseSortButton(title: title).label, sortLabel)
    }

    private func tapBack(named name: String) throws {
        let native = app.navigationBars.buttons["BackButton"].firstMatch
        if native.exists, native.isHittable { try tap(native, named: name) }
        else { try tap(app.buttons["Retour"].firstMatch, named: name) }
    }

    private func refreshBrowseCatalog(identifierPrefix: String, named name: String) throws {
        // The fixture changes catalog profiles between probes; exercise the real refresh gesture
        // so a complete persistent index from Home/Search cannot hide the new browse records.
        try pullToRefreshCatalog(named: name)
        let record = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", identifierPrefix)).firstMatch
        try require(record, timeout: 10)
    }

    private func pullToRefreshCatalog(named name: String) throws {
        let candidates = app.collectionViews.allElementsBoundByIndex
            + app.tables.allElementsBoundByIndex + app.scrollViews.allElementsBoundByIndex
        let scroll = try XCTUnwrap(candidates.filter {
            $0.frame.intersects(app.frame) && $0.isHittable
        }.max { $0.frame.height < $1.frame.height })
        captureHierarchy("before-\(name)-catalog-refresh")
        let top = app.navigationBars.firstMatch.frame.maxY
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let start = origin.withOffset(CGVector(dx: scroll.frame.midX, dy: top + 120))
        let end = origin.withOffset(CGVector(dx: scroll.frame.midX, dy: app.frame.maxY - 170))
        start.press(forDuration: 0.05, thenDragTo: end)
        captureHierarchy("\(name)-catalog-refreshed")
    }

    private func verifyAlphabetJumps(recordPrefix: String, fixtureKind: String, context: String) async throws {
        // Start at the far end to prove movement, then return to A and check accent/digit buckets.
        for (letter, bucket) in [("Z", "z"), ("A", "a"), ("E", "e"), ("#", "hash")] {
            let jump = searchElement("alphabet.jump.\(letter)")
            try tap(jump, named: "\(context)-jump-\(bucket)")
            let record = searchElement("\(recordPrefix)ux-browse-\(fixtureKind)-\(bucket)-01")
            try require(record)
            XCTAssertTrue(record.frame.intersects(app.frame) && record.isHittable,
                          "\(context): \(letter) must reveal the exact fixture record, including É → E and digits → #.")
            captureHierarchy("\(context)-index-\(bucket)-confirmed")
            try await Task.sleep(for: .seconds(2))
        }
    }

    private func assertSelectionBelowSearchScopes() throws {
        let selection = app.buttons["search.selectSongs"]
        try require(selection)
        XCTAssertTrue(selection.isHittable)
        let scopeBar = try XCTUnwrap(app.scrollViews.containing(.button, identifier: "search.scope.all")
            .allElementsBoundByIndex.filter { !$0.frame.isEmpty }.min { $0.frame.height < $1.frame.height })
        XCTAssertGreaterThanOrEqual(selection.frame.minY, scopeBar.frame.maxY,
                                    "Select Songs belongs to the result header, below the separately clipped filters.")
    }

    private func visibleMiniPlayerButton(_ title: String) throws -> XCUIElement {
        let candidates = app.buttons.matching(identifier: title).allElementsBoundByIndex.filter {
            $0.frame.minY > app.frame.midY && $0.frame.maxY < app.frame.maxY && $0.isHittable
        }
        // Accessibility traversal order can place the playlist header last.
        // The mini-player is the lowest visible control with this label.
        return try XCTUnwrap(candidates.max { $0.frame.midY < $1.frame.midY })
    }

    private func openCurrentPlayer(title: String, named name: String) throws {
        let candidates = app.staticTexts.matching(identifier: title).allElementsBoundByIndex.filter {
            $0.frame.minY > app.frame.midY && $0.frame.maxY < app.frame.maxY && $0.isHittable
        }
        // A playlist row can expose the same title later in accessibility order.
        let mini = try XCTUnwrap(candidates.max { $0.frame.midY < $1.frame.midY },
                                 "The expected track title must be visible in the mini-player.")
        try tap(mini, named: name)
        try require(searchElement("Position de lecture"))
    }

    private func assertPlayheadAdvances() async throws {
        let position = searchElement("Position de lecture")
        try require(position)
        let before = try playbackSeconds(position)
        try await Task.sleep(for: .seconds(2))
        XCTAssertGreaterThan(try playbackSeconds(position), before, "The fixture WAV must actually advance, not only show Pause.")
    }

    func testFixturePersonalHome() async throws {
        try await launchFixtureApp(homeCatalog: true)
        XCTAssertFalse(app.buttons["home.resume.open"].exists)
        XCTAssertFalse(app.buttons["home.resume.playPause"].exists)
        let favoriteSongs = searchElement("home.favoriteSongs")
        try scrollHomeTo(favoriteSongs, named: "home-favorite-songs")
        let favorite = app.buttons.matching(identifier: "home.favoriteSongs").allElementsBoundByIndex.first {
            $0.label == "Aurore, Aurore Ensemble" && $0.isHittable
        }
        try tap(try XCTUnwrap(favorite), named: "home-play-favorite")
        try require(app.buttons["Pause"].firstMatch)
        try tap(app.buttons["Pause"].firstMatch, named: "home-mini-player-pause")
        try tap(try visibleMiniPlayerButton("Lecture"), named: "home-mini-player-resume")
        try require(app.buttons["Pause"].firstMatch)
        try openCurrentPlayer(title: "Aurore", named: "home-open-current-player")
        let position = searchElement("Position de lecture")
        try require(position)
        let before = try playbackSeconds(position)
        try await Task.sleep(for: .seconds(2))
        XCTAssertGreaterThan(try playbackSeconds(position), before)
        try tap(app.buttons["Pause"].firstMatch, named: "home-player-paused")
        try tap(app.buttons["Fermer le lecteur"], named: "home-return-from-player")
        captureHierarchy("home-favorite-playback-functional")
        try await Task.sleep(for: .seconds(2))

        let sections = [
            ("home.favoriteAlbums", "Horizons de test"),
            ("home.recentlyPlayed", "Aurore — Sessions"),
            ("home.heavyRotation", "Écoute familière 01"),
            ("home.rediscover", "Écoute familière 13"),
            ("home.relevantAdditions", "Aurore — Sessions"),
            ("home.recentlyAdded", "Rives")
        ]
        for (identifier, title) in sections {
            let shelf = app.scrollViews.matching(identifier: identifier).firstMatch
            try require(shelf)
            let record = shelf.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ",")).firstMatch
            try require(record)
            try scrollHomeTo(record, named: identifier)
            captureHierarchy(identifier + "-confirmed")
            try await Task.sleep(for: .seconds(2))
        }
        let recentShelf = app.scrollViews.matching(identifier: "home.recentlyAdded").firstMatch
        try tap(recentShelf.buttons["Rives, Ensemble des rives"], named: "home-open-new-album")
        try require(app.staticTexts["Rivière"].firstMatch)
        try require(app.staticTexts["Reflets"].firstMatch)
        captureHierarchy("home-new-album-navigation-confirmed")
        try await Task.sleep(for: .seconds(2))
    }

    func testFixtureHomeLargeText() async throws {
        try await launchFixtureApp(homeCatalog: true, contentSize: "UICTContentSizeCategoryAccessibilityXXXL")
        captureHierarchy("home-large-text-top")
        try await Task.sleep(for: .seconds(3))
        let favoriteShelf = app.scrollViews.matching(identifier: "home.favoriteAlbums").firstMatch
        try scrollHomeTo(favoriteShelf.buttons["Horizons de test, Atelier Minidisc"], named: "home-large-album-card")
        captureHierarchy("home-large-text-album-card")
        try await Task.sleep(for: .seconds(3))
        try scrollHomeTo(searchElement("home.relevantAdditions"), named: "home-large-relevant-additions")
        captureHierarchy("home-large-text-relevant-additions")
        try await Task.sleep(for: .seconds(3))
        // Launch arguments are per run: also inspect the compact player at ordinary text size.
        try await launchFixtureApp(homeCatalog: true)
        try scrollHomeTo(searchElement("home.relevantAdditions"), named: "home-normal-relevant-additions")
        captureHierarchy("home-normal-player-and-relevant-additions")
        try await Task.sleep(for: .seconds(3))
    }

    private func scrollHomeTo(_ element: XCUIElement, named name: String) throws {
        try require(element)
        let scroll = app.scrollViews.firstMatch
        try require(scroll)
        for _ in 0..<6 {
            let frame = element.frame
            if frame.minY >= 120 && frame.maxY <= app.frame.maxY - 110 && element.isHittable { return }
            captureHierarchy("before-scroll-" + name)
            if frame.midY > app.frame.midY { scroll.swipeUp() } else { scroll.swipeDown() }
            captureHierarchy("after-scroll-" + name)
        }
        guard element.frame.intersects(app.frame), element.isHittable else {
            throw NSError(domain: "MinidiscUXVerification", code: 5,
                          userInfo: [NSLocalizedDescriptionKey: "Home element is not visible after bounded scrolling: \(name)"])
        }
    }

    private struct FixtureMutation: Decodable {
        let endpoint: String
        let playlistId: String
        let songIds: [String]?
        let name: String?
    }

    private struct FixtureRequest: Decodable {
        let endpoint: String
        let id: String?
    }

    private func fixtureRequests() async throws -> [FixtureRequest] {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18992/__requests"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        let (data, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Minidisc-UX-Fixture"), "1")
        return try JSONDecoder().decode([FixtureRequest].self, from: data)
    }

    private func fixtureMutations() async throws -> [FixtureMutation] {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18992/__mutations"))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        let (data, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Minidisc-UX-Fixture"), "1")
        return try JSONDecoder().decode([FixtureMutation].self, from: data)
    }

    private func searchElement(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    private func searchResultIdentifiers(prefix: String) -> Set<String> {
        Set(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
            .allElementsBoundByIndex.map(\.identifier))
    }

    private func assertTopSearchResult(id: String, title: String) throws {
        let identifier = "search.topResult.\(id)"
        let result = searchElement(identifier)
        try require(result, timeout: 8)
        XCTAssertEqual(searchResultIdentifiers(prefix: "search.topResult."), Set([identifier]))
        let exactTitle = result.descendants(matching: .staticText).matching(identifier: title).firstMatch
        XCTAssertTrue(exactTitle.exists || result.label == title,
                      "The top row must carry the expected record's exact title, as well as its type and ID.")
    }

    private func submitSearch(_ query: String) throws {
        // Search must be directly available; revealing a hidden drawer would mask a regression.
        try require(app.searchFields.firstMatch)
        let field = try XCTUnwrap(app.searchFields.allElementsBoundByIndex.first { $0.isHittable },
                                  "The active sheet or tab must expose a hittable search field.")
        captureHierarchy("search-before-query")
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        if field.buttons.firstMatch.exists {
            try tap(field.buttons.firstMatch, named: "search-clear-query")
        }
        // The iOS 27 simulator can lose synthetic keystrokes during live result updates.
        // Send bounded individual keys and verify the actual query before testing ranking.
        for character in query { field.typeText(String(character)) }
        XCTAssertEqual(field.value as? String, query, "The entered query must be exact before evaluating its results.")
        field.typeText("\n")
        captureHierarchy("search-query-submitted")
    }

    private func selectSearchScope(_ scope: String) throws {
        let button = app.buttons["search.scope.\(scope)"]
        try require(button)
        captureHierarchy("search-before-scope-\(scope)")
        if button.frame.minX < app.frame.minX || button.frame.maxX > app.frame.maxX || !button.isHittable {
            let bar = app.scrollViews.containing(.button, identifier: "search.scope.all").firstMatch
            try require(bar)
            if button.frame.midX > app.frame.midX { bar.swipeLeft() } else { bar.swipeRight() }
            captureHierarchy("search-scope-scroll-\(scope)")
        }
        try tap(button, named: "search-scope-\(scope)")
        XCTAssertTrue(button.isSelected)
    }

    func testOnboardingAccessibilityXXXL() async throws {
        try await requireLocalFixture()
        app.launchArguments = [
            "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launch()
        guard app.buttons["onboarding.connectServer"].waitForExistence(timeout: 5) else {
            throw XCTSkip("Reinstall on the disposable simulator before checking welcome text at AX XXXL.")
        }
        captureHierarchy("onboarding-xxxl-top")
        try await Task.sleep(for: .seconds(2))
        let scroll = app.scrollViews.firstMatch
        try require(scroll)
        scroll.swipeUp()
        captureHierarchy("onboarding-xxxl-scrolled")
        XCTAssertTrue(app.buttons["onboarding.connectServer"].isHittable)
        try await Task.sleep(for: .seconds(3))
    }

    private func playPlaylistFromBeginning() throws {
        // Both the playlist header and a restored mini-player expose "Lecture".
        // The header is the wide button; the mini-player only resumes its current item.
        let headerPlay = try XCTUnwrap(app.buttons.matching(identifier: "Lecture").allElementsBoundByIndex.first {
            $0.frame.width > 100 && $0.isHittable
        })
        captureHierarchy("before-play-playlist")
        headerPlay.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        captureHierarchy("play-playlist")
    }

    private func miniPlayerTitle() throws -> XCUIElement {
        try XCTUnwrap(app.staticTexts.allElementsBoundByIndex.filter {
            [firstTitle, secondTitle].contains($0.label)
        }.max { $0.frame.midY < $1.frame.midY })
    }

    private func playbackSeconds(_ element: XCUIElement) throws -> Int {
        let value = try XCTUnwrap(element.value as? String)
        let components = value.split(separator: ":").compactMap { Int($0) }
        guard components.count == 2 else {
            throw NSError(domain: "MinidiscUXVerification", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Unexpected playback position: \(value)"])
        }
        return components[0] * 60 + components[1]
    }

    private func tapTab(_ label: String) throws {
        let element = app.tabBars.buttons[label]
        try require(element)
        captureHierarchy("before-tab-\(label)")
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        captureHierarchy("tab-\(label)")
    }

    private func setFixtureState(_ state: [String: Bool]) async throws {
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18992/__state"))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 2
        request.httpBody = try JSONSerialization.data(withJSONObject: state)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
        ]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        XCTAssertEqual(http.statusCode, 200)
        XCTAssertEqual(http.value(forHTTPHeaderField: "X-Minidisc-UX-Fixture"), "1")
        let appliedState = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Bool])
        for (key, value) in state { XCTAssertEqual(appliedState[key], value) }
    }

    private func requireLocalFixture() async throws {
        guard ProcessInfo.processInfo.environment["SIMULATOR_DEVICE_NAME"] == "Minidisc UX Verification" else {
            throw XCTSkip("Run only on the disposable simulator named Minidisc UX Verification.")
        }
        let url = try XCTUnwrap(URL(string: "http://127.0.0.1:18992/__state"))
        var request = URLRequest(url: url)
        request.timeoutInterval = 2
        do {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.connectionProxyDictionary = [
                "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
                "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0
            ]
            let session = URLSession(configuration: configuration)
            defer { session.invalidateAndCancel() }
            let (_, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse,
                  response.statusCode == 200,
                  response.value(forHTTPHeaderField: "X-Minidisc-UX-Fixture") == "1" else {
                throw XCTSkip("Start the local UX fixture server on port 18992 before this scenario.")
            }
        } catch {
            throw XCTSkip("The disposable UX fixture is not running on this simulator host.")
        }
    }

    private func require(_ element: XCUIElement, timeout: TimeInterval = 5) throws {
        guard element.exists || element.waitForExistence(timeout: timeout) else {
            captureHierarchy("missing-element")
            // Give the external simctl watcher time to capture before XCTest tears down the app.
            Thread.sleep(forTimeInterval: 2)
            throw NSError(domain: "MinidiscUXVerification", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Missing UI element: \(element.description)"])
        }
    }

    private func enter(_ text: String, into element: XCUIElement) throws {
        try require(element)
        captureHierarchy("before-enter-field")
        element.tap()
        element.typeText(text)
        captureHierarchy("after-enter-field")
    }

    private func tap(_ element: XCUIElement, named name: String) throws {
        try require(element)
        captureHierarchy("before-\(name)")
        if element.frame.intersects(app.frame), !element.isHittable {
            // A dismissed system password sheet may briefly retain its transparent window.
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: element)
            _ = XCTWaiter.wait(for: [ready], timeout: 3)
            captureHierarchy("settled-before-\(name)")
        }
        guard element.frame.intersects(app.frame), element.isHittable else {
            throw NSError(domain: "MinidiscUXVerification", code: 7,
                          userInfo: [NSLocalizedDescriptionKey: "Refusing to tap a hidden UI element: \(name)"])
        }
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        captureHierarchy(name)
    }

    private func captureHierarchy(_ name: String) {
        let description = app.debugDescription
        print("UX_STEP: \(name)")
        let hierarchy = XCTAttachment(string: description)
        hierarchy.name = "\(name)-hierarchy"
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
    }
}
