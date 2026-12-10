import Foundation
import Testing
@testable import Minidisc

@Suite("Aurral requests and Flows")
struct AurralClientTests {
    private func client(account: Bool = false) -> AurralClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AurralProtocol.self]
        return AurralClient(baseURL: URL(string: "https://music.invalid/aurral")!,
                            credential: account ? .account(username: "user", password: "example") : .apiKey("personal"),
                            session: URLSession(configuration: config))
    }

    @Test func catalogRequestsUseTheRightMusicBrainzIdentifiers() async throws {
        let client = client(account: true)
        let user = try await client.user()
        #expect(user.canRequestAlbums && user.canRequestArtists)
        #expect(!user.canManageFlows)
        for kind in [AurralSearchItem.Kind.album, .artist] {
            let results = try await client.search("A & B", kind: kind)
            try await client.request(#require(results.first))
        }
        let history = try await client.requests()
        #expect(history.first?.status == "pending")
    }

    @Test func flowLifecyclePreservesUneditedRules() async throws {
        let client = client()
        let user = try await client.user()
        #expect(user.canManageFlows && !user.canRequestArtists)
        let templates = try await client.templates()
        #expect(templates.map(\.id) == ["weekly"])
        try await client.createFlow(name: "Morning", templateID: "weekly")
        let flows = try await client.flows()
        let flow = try #require(flows.first)
        #expect(flow.scheduleTime == "06:30")
        try await client.editFlow(id: flow.id, changes: .init(name: "Evening", size: 15, scheduleDays: [0, 4], scheduleTime: "18:30"))
        try await client.setEnabled(true, id: flow.id)
        try await client.generateFlow(id: flow.id)
        try await client.deleteFlow(id: flow.id)
    }

    @Test func libraryOpensAlbumsUsingTheInstanceArtistID() async throws {
        let client = client()
        let artists = try await client.artists()
        let artist = try #require(artists.first)
        #expect(artist.statistics?.albumCount == 2)
        #expect(artist.monitored == true)
        let albums = try await client.albums(for: artist.id)
        #expect(albums.first?.albumName == "Release")
        #expect(albums.first?.trackProgress == "7/9")
        #expect(albums.last?.trackProgress == nil)
        #expect(try await client.serverVersion() == "3.2.0")
    }

    @Test func deniedRequestSurfacesTheServerMessage() async throws {
        do {
            try await client().deleteFlow(id: "other")
            Issue.record("Deletion should require access")
        } catch {
            #expect(error.localizedDescription == "Flow not found")
        }
    }
}

private nonisolated final class AurralProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private func payload() -> NSDictionary {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while true {
                let read = stream.read(&buffer, maxLength: buffer.count)
                guard read > 0 else { break }
                data.append(buffer, count: read)
            }
        }
        return (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary ?? [:]
    }

    private func fixture(url: URL) -> (Int, String) {
        let path = url.path
        let method = request.httpMethod ?? ""
        let body = payload()
        if path == "/aurral/api/auth/login", method == "POST", body == ["username": "user", "password": "example"] {
            return (200, #"{"token":"session","user":{"role":"user","permissions":{"addArtist":true,"addAlbum":true}}}"#)
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Bearer session"
                || request.value(forHTTPHeaderField: "X-Api-Key") == "personal" else { return (401, "{}") }
        switch (method, path) {
        case ("GET", "/aurral/api/library/artists"):
            return (200, #"[{"id":"52","artistName":"Artist","monitored":true,"statistics":{"albumCount":2}}]"#)
        case ("GET", "/aurral/api/library/albums") where url.query == "artistId=52":
            return (200, #"[{"id":"9","albumName":"Release","statistics":{"trackFileCount":7,"trackCount":9}},{"id":"10","albumName":"Unknown tracks"}]"#)
        case ("GET", "/aurral/api/health/bootstrap"):
            return (200, #"{"appVersion":"3.2.0"}"#)
        case ("GET", "/aurral/api/auth/me") where request.value(forHTTPHeaderField: "X-Api-Key") == "personal":
            return (200, #"{"user":{"role":"user","permissions":{"accessPlaylists":true,"addArtist":false}}}"#)
        case ("GET", "/aurral/api/search"):
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard items.contains(.init(name: "q", value: "A & B")) else { break }
            if items.contains(.init(name: "scope", value: "artist")) {
                return (200, #"{"items":[{"type":"artist","id":"a","name":"Artist","inLibrary":false}]}"#)
            }
            if items.contains(.init(name: "scope", value: "album")) {
                return (200, #"{"items":[{"type":"album","id":"rg","title":"Album","artistName":"Artist","artistMbid":"a","inLibrary":false}]}"#)
            }
        case ("POST", "/aurral/api/library/artists") where body == ["foreignArtistId":"a","artistName":"Artist"]:
            return (201, "{}")
        case ("POST", "/aurral/api/library/albums/request") where body == ["artistName":"Artist","albumName":"Album","artistMbid":"a","albumMbid":"rg"]:
            return (200, "{}")
        case ("GET", "/aurral/api/requests"):
            return (200, #"[{"id":"job-1","title":"Album","status":"pending"}]"#)
        case ("GET", "/aurral/api/playlists/flow-templates"):
            return (200, #"{"templates":[{"id":"weekly","name":"Weekly","available":true},{"id":"hidden","name":"Hidden","available":false}]}"#)
        case ("POST", "/aurral/api/playlists/flows") where body == ["name":"Morning","templateId":"weekly"]:
            return (200, "{}")
        case ("GET", "/aurral/api/playlists/status"):
            return (200, #"{"flows":[{"id":"f","name":"Morning","size":20,"enabled":false,"scheduleTime":"06:30","scheduleDays":[1],"tags":["pop"]}]}"#)
        case ("PUT", "/aurral/api/playlists/flows/f") where body == ["name":"Evening","size":15,"scheduleDays":[0,4],"scheduleTime":"18:30"]:
            return (200, "{}")
        case ("PUT", "/aurral/api/playlists/flows/f/enabled") where body == ["enabled":true]:
            return (200, "{}")
        case ("POST", "/aurral/api/playlists/start/f"), ("DELETE", "/aurral/api/playlists/flows/f"):
            return (200, "{}")
        case ("DELETE", "/aurral/api/playlists/flows/other"):
            return (404, #"{"error":"Flow not found"}"#)
        default: break
        }
        return (422, #"{"error":"Unexpected request"}"#)
    }

    override func startLoading() {
        let url = request.url!
        let (status, json) = fixture(url: url)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
