import Foundation
import Observation
import SwiftSonic

/// One in-memory shelf per Discover view. Never persist listening data or reuse a
/// library match after switching accounts or servers.
@MainActor @Observable
final class LastFMRecommendations {
    nonisolated struct Scope: Hashable, Sendable {
        let account: LastFMDiscoveryAccount
        let serverID: UUID?
    }

    nonisolated struct Artist: Identifiable, Sendable {
        let name: String
        let url: URL
        let image: URL?
        var libraryArtist: ArtistID3?
        var id: String { LibraryIndexText.normalized(name) }
    }

    typealias Fetch = @MainActor (String, [String: String], String) async throws -> Data
    private static let client = LastFMClient()
    private let fetch: Fetch
    private var scope: Scope?
    private var artists: [Artist] = []
    private var expires = Date.distantPast
    private var generation = 0

    init(fetch: Fetch? = nil) {
        self.fetch = fetch ?? { method, parameters, key in
            try await Self.client.get(method: method, parameters: parameters, apiKey: key)
        }
    }

    // The local catalog loads independently of Last.fm. Resolve it from the
    // current snapshot so new imports and removals update the shelf immediately.
    func artists(for requestedScope: Scope?, localArtists: [ArtistID3] = []) -> [Artist] {
        guard requestedScope == scope, !artists.isEmpty else { return [] }
        var names = Set(artists.lazy.filter { $0.libraryArtist == nil }.map(\.id))
        var local: [String: ArtistID3] = [:]
        for artist in localArtists {
            if names.isEmpty { break }
            let key = LibraryIndexText.normalized(artist.name)
            if names.remove(key) != nil { local[key] = artist }
        }
        var matches: [Artist] = []
        var external: [Artist] = []
        for var artist in artists {
            artist.libraryArtist = artist.libraryArtist ?? local[artist.id]
            if artist.libraryArtist != nil { matches.append(artist) } else { external.append(artist) }
        }
        return matches + external
    }

    func load(for requestedScope: Scope?, index: LibraryIndexStore?, now: Date = Date()) async {
        guard !Task.isCancelled else { return }
        if scope != requestedScope {
            scope = requestedScope
            artists = []
            expires = .distantPast
        }
        guard let scope else { return }
        generation += 1
        let request = generation
        do {
            let refresh = now >= expires
            var results = artists
            if refresh {
                let candidates = try await suggestions(for: scope.account, request: request)
                results = candidates.compactMap { candidate in
                    guard let url = candidate.destination else { return nil }
                    return Artist(name: candidate.name, url: url, image: candidate.artwork)
                }
            }
            // Recheck the local server index on every appearance or pull to
            // refresh, even if the Last.fm response is still fresh.
            if let serverID = scope.serverID, let index {
                for position in results.indices {
                    guard !Task.isCancelled, self.scope == scope, generation == request else { return }
                    let name = results[position].name
                    results[position].libraryArtist = try? await index.artist(named: name, serverID: serverID)
                }
            }
            guard !Task.isCancelled, self.scope == scope, generation == request else { return }
            artists = results
            if refresh { expires = now.addingTimeInterval(15 * 60) }
        } catch {
            // This optional shelf should never block the other Discover sections.
            guard !Task.isCancelled, self.scope == scope, generation == request else { return }
            expires = now.addingTimeInterval(60)
        }
    }

    private func suggestions(for account: LastFMDiscoveryAccount, request: Int) async throws -> [Candidate] {
        func checkActive() throws {
            guard !Task.isCancelled, scope != nil, generation == request else { throw CancellationError() }
        }
        var seeds: [Candidate] = []
        var seen = Set<String>()
        for period in ["1month", "overall"] {
            try checkActive()
            let data = try await fetch("user.getTopArtists", ["user": account.username, "period": period, "limit": "2"], account.apiKey)
            seeds = try JSONDecoder().decode(Top.self, from: data).topartists.artist
                .filter { !$0.key.isEmpty && seen.insert($0.key).inserted }
            if !seeds.isEmpty { break }
        }

        var groups: [[Candidate]] = []
        var failure: Error?
        for seed in seeds.prefix(2) {
            try checkActive()
            do {
                let data = try await fetch("artist.getSimilar", ["artist": seed.name, "limit": "8"], account.apiKey)
                groups.append(try JSONDecoder().decode(Similar.self, from: data).similarartists.artist)
            } catch {
                failure = error
            }
        }
        if groups.isEmpty, let failure { throw failure }
        // Alternate seeds so neither one fills the entire carousel.
        var result: [Candidate] = []
        for rank in 0..<8 {
            for group in groups where group.indices.contains(rank) {
                let artist = group[rank]
                if !artist.key.isEmpty, seen.insert(artist.key).inserted {
                    result.append(artist)
                }
            }
        }
        return result
    }

    private struct Top: Decodable { let topartists: Artists }
    private struct Similar: Decodable { let similarartists: Artists }
    private struct Artists: Decodable { let artist: [Candidate] }
    private struct Candidate: Decodable {
        let name: String
        let url: String?
        let image: [[String: String]]?
        var key: String { LibraryIndexText.normalized(name) }

        var destination: URL? {
            if let url, let link = URL(string: url), link.scheme == "https", let host = link.host,
               ["www.last.fm", "last.fm"].contains(host), link.path.hasPrefix("/music/") {
                return link
            }
            var search = URLComponents(string: "https://www.last.fm/search/artists")
            search?.queryItems = [URLQueryItem(name: "q", value: name)]
            return search?.url
        }

        var artwork: URL? {
            // Last.fm frequently supplies its generic star instead of a portrait.
            image?.reversed().compactMap { $0["#text"] }.compactMap { URL(string: $0) }.first {
                $0.scheme == "https" && $0.host == "lastfm.freetls.fastly.net"
                    && !$0.lastPathComponent.hasPrefix("2a96cbd8b46e442fc41c2b86b821562f")
            }
        }
    }
}
