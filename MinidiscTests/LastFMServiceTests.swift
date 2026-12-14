import Foundation
import Testing
@testable import Minidisc

@MainActor
final class LastFMServiceClientStub: LastFMServing {
    var username = "listener"
    var scrobbleError: LastFMError?
    private(set) var nowPlayingTracks: [LastFMTrack] = []
    private(set) var attempts: [Int] = []
    private(set) var accepted: [LastFMTrack] = []

    func requestToken(keys: LastFMKeys) async throws -> String { "temporary-token" }

    @MainActor func session(keys: LastFMKeys, token: String) async throws -> LastFMSession {
        #expect(token == "temporary-token")
        return LastFMSession(keys: keys, username: username, sessionKey: "private-session-key")
    }

    @MainActor func nowPlaying(_ track: LastFMTrack, session: LastFMSession) async throws {
        nowPlayingTracks.append(track)
    }

    @MainActor func scrobble(_ track: LastFMTrack, timestamp: Int, session: LastFMSession) async throws {
        attempts.append(timestamp)
        if let scrobbleError { throw scrobbleError }
        accepted.append(track)
    }
}

@Suite("Last.fm service")
@MainActor
final class LastFMServiceTests {
    private let client = LastFMServiceClientStub()
    private let keychain = MockKeychain()
    private let server = ServerState()
    private let keys = LastFMKeys(apiKey: "public-api-key", secret: "private-api-secret")
    private let started = Date(timeIntervalSinceNow: -300)
    private let suiteName: String
    private let defaults: UserDefaults

    init() throws {
        let name = "LastFMServiceTests.\(UUID().uuidString)"
        suiteName = name
        defaults = try #require(UserDefaults(suiteName: name))
    }

    deinit { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    private func restore() async -> LastFMService {
        let service = LastFMService(client: client, keychain: keychain, defaults: defaults, serverState: server)
        await service.loadPersistedState()
        return service
    }

    private func connect() async throws -> LastFMService {
        let service = await restore()
        let auth = try await service.beginAuthorization(keys: keys)
        #expect(auth.url.scheme == "https")
        #expect(auth.url.host == "www.last.fm")
        #expect(!auth.url.absoluteString.contains(keys.secret))
        try await service.finishAuthorization(auth)
        return service
    }

    private func song(duration: TimeInterval = 180, artist: String? = "The Strokes") -> DisplayableSong {
        DisplayableSong(
            id: "track", title: "Machu Picchu", artist: artist, albumId: "album", albumName: "Angles",
            artistId: "artist", genre: nil, duration: duration, trackNumber: 1, isDownloaded: false,
            coverArtId: nil, audioFormat: nil, replayGainTrackGain: nil, replayGainTrackPeak: nil,
            replayGainAlbumGain: nil, replayGainAlbumPeak: nil, replayGainBaseGain: nil, replayGainFallbackGain: nil
        )
    }

    private func listen(_ service: LastFMService, to song: DisplayableSong) async {
        await service.notifyTrackStarted(song: song)
        await service.notifyScrobbleThreshold(song: song, startDate: started)
    }

    @Test func keychainFailureDoesNotEnableAnUnstoredAccount() async throws {
        let service = await restore()
        keychain.setShouldFailOnStore(true)
        let auth = try await service.beginAuthorization(keys: keys)
        await #expect(throws: MinidiscError.self) { try await service.finishAuthorization(auth) }
        #expect(service.username == nil)
        #expect(!service.scrobblingEnabled)
    }

    @Test func playbackSharingIsOptInAndEachSettingIsIndependent() async throws {
        let service = try await connect()
        #expect(!service.scrobblingEnabled)
        #expect(!service.nowPlayingEnabled)
        await listen(service, to: song())
        #expect(client.nowPlayingTracks.isEmpty)
        #expect(client.attempts.isEmpty)

        service.nowPlayingEnabled = true
        await listen(service, to: song())
        #expect(client.nowPlayingTracks.count == 1)
        #expect(client.attempts.isEmpty)

        service.nowPlayingEnabled = false
        service.scrobblingEnabled = true
        let restored = await restore()
        #expect(restored.username == client.username)
        #expect(restored.scrobblingEnabled)
        #expect(!restored.nowPlayingEnabled)
        await listen(restored, to: song())
        #expect(client.nowPlayingTracks.count == 1)
        #expect(client.attempts == [Int(started.timeIntervalSince1970)])
    }

    @Test func scrobbleRequiresUsableMetadataAndMoreThanThirtySeconds() async throws {
        let service = try await connect()
        service.scrobblingEnabled = true
        await listen(service, to: song(duration: 0))
        await listen(service, to: song(duration: 30))
        await listen(service, to: song(artist: nil))
        await listen(service, to: song(artist: "  "))
        #expect(client.attempts.isEmpty)
        await listen(service, to: song(duration: 31))
        #expect(client.accepted == [LastFMTrack(artist: "The Strokes", title: "Machu Picchu", album: "Angles", duration: 31)])
    }

    @Test func aLocalFilenameIsNeverSharedAsAnUntaggedTitle() {
        var local = song()
        local.localFile = LocalFileReference(folderID: UUID(), relativePath: "Music/Machu Picchu.flac")
        #expect(LastFMTrack(song: local) == nil)
        local.hasEmbeddedTitle = false
        #expect(LastFMTrack(song: local) == nil)
        local.hasEmbeddedTitle = true
        #expect(LastFMTrack(song: local)?.title == "Machu Picchu")
    }

    @Test func offlineQueueSurvivesRelaunchAndRetainsOriginalTimestampOnRetry() async throws {
        let service = try await connect()
        service.scrobblingEnabled = true
        service.nowPlayingEnabled = true
        server.isOfflineModeEnabled = true
        await listen(service, to: song())
        #expect(service.pendingCount == 1)
        #expect(client.attempts.isEmpty)
        #expect(client.nowPlayingTracks.isEmpty)

        let domain = try #require(defaults.persistentDomain(forName: suiteName))
        let bytes = try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)
        for secret in [keys.apiKey, keys.secret, client.username, "private-session-key", "temporary-token"] {
            #expect(bytes.range(of: Data(secret.utf8)) == nil)
        }

        let restored = await restore()
        #expect(restored.pendingCount == 1)
        client.scrobbleError = .api(16)
        server.isOfflineModeEnabled = false
        await restored.flushOfflineQueue()
        #expect(restored.pendingCount == 1)
        client.scrobbleError = nil
        await restored.flushOfflineQueue()
        await restored.flushOfflineQueue()
        let timestamp = Int(started.timeIntervalSince1970)
        #expect(client.attempts == [timestamp, timestamp])
        #expect(client.accepted.count == 1)
        #expect(client.nowPlayingTracks.isEmpty)
        #expect(restored.pendingCount == 0)
        let relaunched = await restore()
        #expect(relaunched.pendingCount == 0)
    }

    @Test func legacyPreferencesKeepPlaybackSettingsAndPendingListens() async throws {
        let service = try await connect()
        service.scrobblingEnabled = true
        server.isOnline = false
        await listen(service, to: song())

        let key = "lastfm.preferences"
        let saved = try #require(defaults.data(forKey: key))
        var previous = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        previous["recommendations"] = true
        defaults.set(try JSONSerialization.data(withJSONObject: previous), forKey: key)

        let restored = await restore()
        #expect(restored.username == client.username)
        #expect(restored.scrobblingEnabled)
        #expect(!restored.nowPlayingEnabled)
        #expect(restored.pendingCount == 1)
        let updated = try #require(defaults.data(forKey: key))
        let current = try #require(JSONSerialization.jsonObject(with: updated) as? [String: Any])
        #expect(current["recommendations"] == nil)
    }

    @Test func invalidSessionRequiresReauthorizationBeforeRetry() async throws {
        let service = try await connect()
        service.scrobblingEnabled = true
        client.scrobbleError = .api(9)
        await listen(service, to: song())
        #expect(service.requiresReauthorization)
        #expect(service.pendingCount == 1)
        client.scrobbleError = nil
        await service.flushOfflineQueue()
        #expect(client.accepted.isEmpty)
        let auth = try await service.beginAuthorization()
        try await service.finishAuthorization(auth)
        await service.flushOfflineQueue()
        #expect(!service.requiresReauthorization)
        #expect(client.accepted.count == 1)
        #expect(service.pendingCount == 0)
    }

    @Test func ignoredListenIsDroppedAndDoesNotBlockTheNextTrack() async throws {
        let service = try await connect()
        service.scrobblingEnabled = true
        client.scrobbleError = .ignored(3)
        await listen(service, to: song())
        #expect(service.pendingCount == 0)
        client.scrobbleError = nil
        await service.notifyScrobbleThreshold(song: song(), startDate: started.addingTimeInterval(180))
        #expect(client.attempts.count == 2)
        #expect(client.accepted.count == 1)
    }

    nonisolated enum Change: CaseIterable, Sendable { case disable, disconnect, switchAccount }

    @Test(arguments: Change.allCases)
    func pendingTracksAreDiscardedWhenSharingEnds(_ change: Change) async throws {
        let service = try await connect()
        service.scrobblingEnabled = true
        server.isOnline = false
        await listen(service, to: song())
        #expect(service.pendingCount == 1)
        switch change {
        case .disable:
            service.scrobblingEnabled = false
            service.scrobblingEnabled = true
        case .disconnect:
            try await service.disconnect()
        case .switchAccount:
            client.username = "another-listener"
            let auth = try await service.beginAuthorization(keys: keys)
            try await service.finishAuthorization(auth)
        }
        #expect(service.pendingCount == 0)
        server.isOnline = true
        let restored = await restore()
        if change == .disconnect {
            #expect(restored.username == nil)
        } else {
            #expect(restored.username == client.username)
        }
        await restored.flushOfflineQueue()
        #expect(restored.pendingCount == 0)
        #expect(client.attempts.isEmpty)
    }
}
