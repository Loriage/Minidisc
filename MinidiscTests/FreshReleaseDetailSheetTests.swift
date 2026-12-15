import Testing
import Foundation
@testable import Minidisc

@Suite("FreshReleaseDetailSheet — button logic")
struct FreshReleaseDetailSheetTests {

    private let releaseWithMBID = AlbumRecommendation(
        id: "46b8f06d-ce21-491c-8f72-64cd56a88801", title: "Random Access Memories", artistName: "Daft Punk",
        releaseDate: nil, coverArtURL: nil, inLibrary: false
    )
    private let releaseWithoutMBID = AlbumRecommendation(
        id: nil, title: "Unknown Album", artistName: "Unknown Artist",
        releaseDate: nil, coverArtURL: nil, inLibrary: false
    )
    private let twoProviders = [
        ExternalReleaseProvider(name: "Bandcamp", urlTemplate: "https://bandcamp.com/search?q=%s"),
        ExternalReleaseProvider(name: "Beatport", urlTemplate: "https://www.beatport.com/search?q=%s")
    ]

    @Test("Missing or invalid release groups have no catalog ID")
    func missingReleaseGroup() {
        #expect(releaseWithoutMBID.releaseGroupID == nil)
        let invalid = AlbumRecommendation(id: "unknown", title: "Test", artistName: "Artist",
                                         releaseDate: nil, coverArtURL: nil, inLibrary: false)
        #expect(invalid.releaseGroupID == nil)
    }

    private let artistID = UUID(uuidString: "66666666-7777-8888-9999-aaaaaaaaaaaa")!
    private let guestID = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!

    private func resolve(_ release: AlbumRecommendation, scenario: String) async throws -> LidarrArtistResolution {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FreshReleaseLidarrProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try #require(LidarrClient(urlString: "https://\(scenario).invalid", apiKey: "fixture", session: session))
        return try await LidarrArtistResolver.resolve(release: release, using: client)
    }

    @Test("A single artist MBID opens the managed artist even without a release group")
    func existingArtist() async throws {
        var release = releaseWithoutMBID
        release.artistMBIDs = [artistID]
        guard case .existing(let artist) = try await resolve(release, scenario: "existing") else {
            Issue.record("Expected the artist page")
            return
        }
        #expect(artist.id == 42)
    }

    @Test("A new artist goes to the add form for the exact MBID")
    func newArtist() async throws {
        var release = releaseWithMBID
        release.artistMBIDs = [artistID]
        guard case .add(let artist) = try await resolve(release, scenario: "new") else {
            Issue.record("Expected the add form")
            return
        }
        #expect(artist.foreignArtistId == artistID.uuidString.lowercased())
    }

    @Test("Lidarr identifies the album artist for a collaboration or missing credits", arguments: [true, false])
    func albumArtist(collaboration: Bool) async throws {
        var release = releaseWithMBID
        if collaboration { release.artistMBIDs = [guestID, artistID] }
        guard case .existing(let artist) = try await resolve(release, scenario: "match") else {
            Issue.record("Expected the artist of the matching release group")
            return
        }
        #expect(artist.id == 42)
    }

    @Test("Unreliable matches never open a different artist",
          arguments: ["missing", "ambiguous", "unrelated", "wrong-artist"])
    func unreliableAlbumArtist(scenario: String) async throws {
        var release = releaseWithMBID
        release.artistMBIDs = [guestID, artistID]
        guard case .notFound = try await resolve(release, scenario: scenario) else {
            Issue.record("Expected an unresolved artist")
            return
        }
    }

    @Test("Search by name only when no identifier is available")
    func missingIdentifiers() async throws {
        guard case .search = try await resolve(releaseWithoutMBID, scenario: "no-request") else {
            Issue.record("Expected the manual search")
            return
        }
    }

    @Test("empty providers + mbid → ListenBrainz fallback URL is well-formed")
    func emptyProvidersWithMBIDFallback() {
        let id = releaseWithMBID.id!
        let url = URL(string: "https://listenbrainz.org/release-group/\(id)")
        #expect(url != nil)
        #expect(url?.host() == "listenbrainz.org")
        #expect(url?.absoluteString.contains(id) == true)
    }

    @Test("empty providers + no mbid → no fallback URL can be constructed")
    func emptyProvidersNoMBIDNoFallback() {
        #expect(releaseWithoutMBID.id == nil)
        let lbURL: URL? = releaseWithoutMBID.id.flatMap {
            URL(string: "https://listenbrainz.org/release-group/\($0)")
        }
        #expect(lbURL == nil)
    }

    @Test("two providers configured → both produce non-nil search URLs")
    func twoProvidersProduceNonNilURLs() {
        for provider in twoProviders {
            let url = provider.buildURL(
                artistName: releaseWithMBID.artistName,
                albumTitle: releaseWithMBID.title
            )
            #expect(url != nil, "Provider '\(provider.name)' should produce a URL")
        }
    }

    @Test("two providers configured → no ListenBrainz URL appears in results")
    func twoProvidersDoNotProduceLBURL() {
        for provider in twoProviders {
            let url = provider.buildURL(
                artistName: releaseWithMBID.artistName,
                albumTitle: releaseWithMBID.title
            )
            #expect(url?.host()?.contains("listenbrainz") == false)
        }
    }

    @Test("provider URL encodes artist and album name correctly")
    func providerURLEncodesSearchTerm() {
        let provider = twoProviders[0]
        let url = provider.buildURL(
            artistName: releaseWithMBID.artistName,
            albumTitle: releaseWithMBID.title
        )
        let str = url?.absoluteString ?? ""
        #expect(str.contains("Daft%20Punk"), "Spaces must be percent-encoded")
        #expect(str.contains("Random%20Access%20Memories"))
    }
}

private nonisolated final class FreshReleaseLidarrProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET", let body = responseBody(for: url),
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    private func responseBody(for url: URL) -> String? {
        let artist = #"{"id":42,"foreignArtistId":"66666666-7777-8888-9999-aaaaaaaaaaaa","artistName":"Daft Punk","monitored":true}"#
        let group = "46b8f06d-ce21-491c-8f72-64cd56a88801"
        let term = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "term" }?.value
        switch url.path {
        case "/api/v1/artist/lookup" where term == "lidarr:66666666-7777-8888-9999-aaaaaaaaaaaa":
            switch url.host {
            case "existing.invalid": return "[\(artist)]"
            case "new.invalid": return #"[{"foreignArtistId":"66666666-7777-8888-9999-aaaaaaaaaaaa","artistName":"Daft Punk"}]"#
            default: return nil
            }
        case "/api/v1/artist/42":
            return artist
        case "/api/v1/album/lookup" where term == "lidarr:\(group)":
            let match = #"{"foreignAlbumId":"\#(group)","artist":\#(artist)}"#
            let other = #"{"foreignAlbumId":"1368f06d-ce21-491c-8f72-64cd56a88801","artist":\#(artist)}"#
            switch url.host {
            case "match.invalid": return "[\(other),\(match)]"
            case "ambiguous.invalid": return "[\(match),\(match)]"
            case "unrelated.invalid": return "[\(other)]"
            case "wrong-artist.invalid":
                return #"[{"foreignAlbumId":"\#(group)","artist":{"foreignArtistId":"22222222-2222-3333-4444-555555555555","artistName":"Unrelated"}}]"#
            case "missing.invalid": return "[]"
            default: return nil
            }
        default: return nil
        }
    }
}
