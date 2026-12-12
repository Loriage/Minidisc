import Foundation
import SwiftData
import SwiftSonic
import Testing
@testable import Minidisc

@Suite("Last.fm Discover")
@MainActor
struct LastFMRecommendationsTests {
    private func scope(_ username: String = "alex", server: UUID? = nil) -> LastFMRecommendations.Scope {
        .init(account: .init(username: username, apiKey: "test-key"), serverID: server)
    }

    @Test func mixesTwoSeedsAndPrioritizesLibraryMatches() async throws {
        let server = UUID()
        let index = LibraryIndexStore(modelContainer: try ModelContainer.libraryIndex(inMemory: true))
        let libraryArtist = ArtistID3(id: "server-1", name: "Phoenix", albumCount: 2, coverArt: "cover")
        try await index.upsertArtists([("P", libraryArtist)], serverID: server, generation: "test")
        let local = ArtistID3(id: "local-artists:1", name: "Björk", albumCount: 1)
        var calls: [String] = []
        let shelf = LastFMRecommendations { method, params, key in
            #expect(key == "test-key")
            calls.append(params["artist"] ?? method)
            if method == "user.getTopArtists" {
                #expect(params == ["user": "alex", "period": "1month", "limit": "2"])
                return Data(#"{"topartists":{"artist":[{"name":"Air","playcount":"92"},{"name":"Justice","playcount":"85"}]}}"#.utf8)
            }
            #expect(method == "artist.getSimilar")
            if params["artist"] == "Air" {
                return Data("""
                {"similarartists":{"artist":[
                    {"name":"AIR"},
                    {"name":"M83","url":"https://www.last.fm/music/M83","image":[
                        {"#text":"https://lastfm.freetls.fastly.net/i/u/300x300/2a96cbd8b46e442fc41c2b86b821562f.png","size":"extralarge"}
                    ]},
                    {"name":"Phoenix"}
                ]}}
                """.utf8)
            }
            return Data("""
            {"similarartists":{"artist":[
                {"name":"Bjork"},{"name":"M83 "},{"name":"Justice"},
                {"name":"Cassius","url":"https://other.invalid/music/Cassius"}
            ]}}
            """.utf8)
        }
        let active = scope(server: server)
        await shelf.load(for: active, index: index)
        let artists = shelf.artists(for: active, localArtists: [local])
        #expect(calls == ["user.getTopArtists", "Air", "Justice"])
        #expect(artists.map(\.name) == ["Bjork", "Phoenix", "M83", "Cassius"])
        #expect(artists.compactMap(\.libraryArtist?.id) == [local.id, libraryArtist.id])
        #expect(artists.first { $0.name == "Phoenix" }?.libraryArtist?.coverArt == "cover")
        let external = try #require(artists.first { $0.name == "M83" })
        #expect(external.image == nil)
        #expect(external.url.absoluteString == "https://www.last.fm/music/M83")
        #expect(artists.last?.url.absoluteString == "https://www.last.fm/search/artists?q=Cassius")

        let otherServer = scope(server: UUID())
        #expect(shelf.artists(for: otherServer).isEmpty)
        await shelf.load(for: otherServer, index: index)
        #expect(shelf.artists(for: otherServer).compactMap(\.libraryArtist).isEmpty)
        #expect(shelf.artists(for: active).isEmpty)
    }

    @Test func emptyMonthFallsBackToOverallAndCacheIsScopedAndExpires() async {
        var calls: [String] = []
        let shelf = LastFMRecommendations { _, params, _ in
            calls.append(params["period"] ?? "similar")
            switch params["period"] {
            case "1month": return Data(#"{"topartists":{"artist":[]}}"#.utf8)
            case "overall": return Data(#"{"topartists":{"artist":[{"name":"Air"}]}}"#.utf8)
            default: return Data(#"{"similarartists":{"artist":[{"name":"Phoenix"}]}}"#.utf8)
            }
        }
        let start = Date()
        let first = scope()
        await shelf.load(for: first, index: nil, now: start)
        await shelf.load(for: first, index: nil, now: start.addingTimeInterval(60))
        #expect(calls == ["1month", "overall", "similar"])
        #expect(shelf.artists(for: first).map(\.name) == ["Phoenix"])
        await shelf.load(for: first, index: nil, now: start.addingTimeInterval(901))
        #expect(calls.count == 6)
        let second = scope("other")
        #expect(shelf.artists(for: second).isEmpty)
        await shelf.load(for: second, index: nil)
        #expect(calls.count == 9)
        #expect(shelf.artists(for: first).isEmpty)
        await shelf.load(for: nil, index: nil)
        #expect(shelf.artists(for: second).isEmpty)
        #expect(calls.count == 9)
    }

    @Test func lateCatalogAndIndexMatchesDoNotRefetchLastFM() async throws {
        var calls = 0
        let shelf = LastFMRecommendations { method, _, _ in
            calls += 1
            if method == "user.getTopArtists" {
                return Data(#"{"topartists":{"artist":[{"name":"Air"}]}}"#.utf8)
            }
            return Data(#"{"similarartists":{"artist":[{"name":"Cassius"},{"name":"Phoenix"}]}}"#.utf8)
        }
        let server = UUID()
        let active = scope(server: server)
        let index = LibraryIndexStore(modelContainer: try ModelContainer.libraryIndex(inMemory: true))
        await shelf.load(for: active, index: index)
        #expect(shelf.artists(for: active).compactMap(\.libraryArtist).isEmpty)

        let local = ArtistID3(id: "local-artists:1", name: "Phoenix", albumCount: 1)
        #expect(shelf.artists(for: active, localArtists: [local]).first?.libraryArtist?.id == local.id)
        #expect(shelf.artists(for: active, localArtists: []).compactMap(\.libraryArtist).isEmpty)

        let remote = ArtistID3(id: "server-1", name: "Cassius", albumCount: 2)
        try await index.upsertArtists([("C", remote)], serverID: server, generation: "test")
        await shelf.load(for: active, index: index)
        let updated = shelf.artists(for: active, localArtists: [local])
        #expect(updated.compactMap(\.libraryArtist?.id) == [remote.id, local.id])
        #expect(calls == 2)
    }

    @Test func cancelledResponseCannotLaunchMoreRequests() async {
        var calls = 0
        let shelf = LastFMRecommendations { _, _, _ in
            calls += 1
            withUnsafeCurrentTask { $0?.cancel() }
            return Data(#"{"topartists":{"artist":[{"name":"Air"}]}}"#.utf8)
        }
        let active = scope()
        let work = Task { await shelf.load(for: active, index: nil) }
        await work.value
        #expect(calls == 1)
        #expect(shelf.artists(for: active).isEmpty)
    }
}
