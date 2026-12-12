import Foundation
import Observation

@MainActor
@Observable
final class LastFMService {
    // The random account ID ties queued listens to one Keychain entry without
    // copying the username or API credentials into preferences.
    private nonisolated struct Account: Codable, Sendable {
        let id: UUID
        let session: LastFMSession
    }

    private struct Listen: Codable, Equatable {
        let track: LastFMTrack
        let timestamp: Int
    }

    private struct Preferences: Codable {
        let accountID: UUID
        var scrobbling = false
        var nowPlaying = false
        var recommendations = true
        var requiresReauthorization = false
        var pending: [Listen] = []
    }

    private static let accountKey = "lastfm.account"
    private static let preferencesKey = "lastfm.preferences"
    private let client: any LastFMServing
    private let keychain: any KeychainServiceProtocol
    private let defaults: UserDefaults
    private let serverState: ServerState
    private var account: Account?
    private var preferences: Preferences? {
        didSet {
            if let preferences, let data = try? JSONEncoder().encode(preferences) {
                defaults.set(data, forKey: Self.preferencesKey)
            } else {
                defaults.removeObject(forKey: Self.preferencesKey)
            }
        }
    }

    private var isUpdatingAccount = false
    private var flushingAccount: UUID?
    private(set) var isLoading = false
    private(set) var failedToLoad = false

    init(client: any LastFMServing = LastFMClient(), keychain: any KeychainServiceProtocol,
         defaults: UserDefaults, serverState: ServerState) {
        self.client = client
        self.keychain = keychain
        self.defaults = defaults
        self.serverState = serverState
    }

    var username: String? { account?.session.username }
    var pendingCount: Int { preferences?.pending.count ?? 0 }
    var requiresReauthorization: Bool { preferences?.requiresReauthorization == true }
    var isOnline: Bool { serverState.isOnline }

    var scrobblingEnabled: Bool {
        get { preferences?.scrobbling == true }
        set {
            preferences?.scrobbling = newValue
            if !newValue { preferences?.pending.removeAll() }
        }
    }

    var nowPlayingEnabled: Bool {
        get { preferences?.nowPlaying == true }
        set { preferences?.nowPlaying = newValue }
    }

    var recommendationsEnabled: Bool {
        get { preferences?.recommendations == true }
        set { preferences?.recommendations = newValue }
    }

    var recommendationsAccount: LastFMDiscoveryAccount? {
        guard recommendationsEnabled, !requiresReauthorization, let session = account?.session else { return nil }
        return LastFMDiscoveryAccount(username: session.username, apiKey: session.keys.apiKey)
    }

    func loadPersistedState() async {
        guard account == nil, !isLoading, !isUpdatingAccount else { return }
        isLoading = true
        failedToLoad = false
        do {
            if let stored = try await keychain.retrieve(Account.self, forKey: Self.accountKey) {
                let saved = defaults.data(forKey: Self.preferencesKey).flatMap {
                    try? JSONDecoder().decode(Preferences.self, from: $0)
                }
                account = stored
                preferences = saved?.accountID == stored.id ? saved : Preferences(accountID: stored.id)
            } else {
                preferences = nil
            }
        } catch {
            failedToLoad = true
        }
        isLoading = false
        await flushOfflineQueue()
    }

    func beginAuthorization(keys: LastFMKeys? = nil) async throws -> LastFMAuthorization {
        guard let keys = keys ?? account?.session.keys, !keys.apiKey.isEmpty, !keys.secret.isEmpty else {
            throw LastFMError.api(10)
        }
        let token = try await client.requestToken(keys: keys)
        return try LastFMAuthorization(keys: keys, token: token)
    }

    func finishAuthorization(_ auth: LastFMAuthorization) async throws {
        guard !isLoading, !isUpdatingAccount else { throw CancellationError() }
        isUpdatingAccount = true
        defer { isUpdatingAccount = false }
        let session = try await client.session(keys: auth.keys, token: auth.token)
        try Task.checkCancellation()
        let sameUser = username?.caseInsensitiveCompare(session.username) == .orderedSame
        let updated = Account(id: sameUser ? account?.id ?? UUID() : UUID(), session: session)
        try await keychain.store(updated, forKey: Self.accountKey)
        account = updated
        if sameUser {
            preferences?.requiresReauthorization = false
        } else {
            preferences = Preferences(accountID: updated.id)
        }
        if pendingCount > 0 { Task { await flushOfflineQueue() } }
    }

    func disconnect() async throws {
        guard !isLoading, !isUpdatingAccount else { throw CancellationError() }
        isUpdatingAccount = true
        defer { isUpdatingAccount = false }
        try await keychain.delete(forKey: Self.accountKey)
        account = nil
        preferences = nil
    }

    func notifyTrackStarted(song: DisplayableSong) async {
        guard nowPlayingEnabled, isOnline, !requiresReauthorization, !isUpdatingAccount,
              !Task.isCancelled, let account, let track = LastFMTrack(song: song) else { return }
        do {
            try await client.nowPlaying(track, session: account.session)
        } catch {
            // Now Playing is ephemeral. Never replay a stale title when back online.
            if self.account?.session == account.session, Self.needsLogin(error) {
                preferences?.requiresReauthorization = true
            }
        }
    }

    // PlayerService calls this once the actual listening time reaches half
    // the track or four minutes, whichever comes first.
    func notifyScrobbleThreshold(song: DisplayableSong, startDate: Date) async {
        guard scrobblingEnabled, song.duration > 30, let track = LastFMTrack(song: song),
              let timestamp = Int(exactly: startDate.timeIntervalSince1970.rounded(.down)) else { return }
        let listen = Listen(track: track, timestamp: timestamp)
        if preferences?.pending.last != listen {
            preferences?.pending.append(listen)
            if pendingCount > 500 { preferences?.pending.removeFirst() }
        }
        await flushOfflineQueue()
    }

    func flushOfflineQueue() async {
        guard let account, flushingAccount != account.id, pendingCount > 0 else { return }
        flushingAccount = account.id
        defer {
            if flushingAccount == account.id { flushingAccount = nil }
        }
        while isOnline, scrobblingEnabled, !requiresReauthorization, !isUpdatingAccount,
              self.account?.id == account.id, !Task.isCancelled, let listen = preferences?.pending.first {
            do {
                try await client.scrobble(listen.track, timestamp: listen.timestamp, session: account.session)
            } catch {
                guard self.account?.session == account.session else { return }
                if Self.needsLogin(error) {
                    preferences?.requiresReauthorization = true
                    return
                }
                // A filtered or malformed listen shouldn't block later plays.
                // Keep connection, rate-limit and service failures for retry.
                switch error {
                case LastFMError.ignored, LastFMError.api(6): break
                default: return
                }
            }
            guard self.account?.id == account.id, preferences?.pending.first == listen else { return }
            preferences?.pending.removeFirst()
            if pendingCount > 0 { try? await Task.sleep(for: .milliseconds(300)) }
        }
    }

    private static func needsLogin(_ error: Error) -> Bool {
        switch error {
        case LastFMError.api(9), LastFMError.api(10), LastFMError.api(13), LastFMError.api(26): true
        default: false
        }
    }
}
