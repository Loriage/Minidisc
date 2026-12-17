import Foundation
import Testing
@testable import Minidisc

@Suite("On-device playback details")
@MainActor
struct PlaybackDiagnosticsDetailsTests {
    @Test func serverAndRadioOriginsExcludePrivateFields() {
        let address = "https://listener:password@music.example:4533/rest/stream?token=secret#song"
        #expect(PlaybackDiagnosticsServer.origin(address) == "https://music.example:4533")
        #expect(PlaybackDiagnosticsServer.origin("http://[::1]:8000/live.mp3") == "http://[::1]:8000")
        #expect(PlaybackDiagnosticsServer.origin("file:///private/album.mp3") == nil)
        #expect(PlaybackDiagnosticsServer.origin("invalid") == nil)
        let config = ServerConfig(displayName: address, baseURL: address, username: "listener")
        #expect(PlaybackDiagnosticsServer.serverName(.init(from: config)) == "https://music.example:4533")
        config.displayName = "Home"
        #expect(PlaybackDiagnosticsServer.serverName(.init(from: config)) == "Home")
    }

    @Test func requestedQualityUsesOnlyAllowlistedParameters() throws {
        func quality(_ url: String) throws -> String? {
            let request = try PlaybackRequestDiagnostics(url: #require(URL(string: url)), headerCount: 2)
            return PlaybackDiagnosticsDetails.requestedQuality(request)
        }
        #expect(try quality("https://server/stream?format=opus&maxBitRate=192&token=secret") == "OPUS · 192 kbps")
        #expect(try quality("https://server/stream?format=raw") == String(localized: "Original"))
        #expect(try quality("https://server/stream?maxBitRate=0") == String(localized: "Server default"))
        #expect(try quality("https://server/stream?format=private&maxBitRate=secret") == nil)
        #expect(try quality("file:///local/song.mp3") == nil)
    }

    @Test func playbackClockIgnoresInvalidValues() {
        #expect(PlaybackDiagnosticsDetails.time(123.9) == "2:03")
        for value in [Double.nan, .infinity, -.infinity, -1, .greatestFiniteMagnitude] {
            #expect(PlaybackDiagnosticsDetails.time(value) == nil)
        }
    }
}
