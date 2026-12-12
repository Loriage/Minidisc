import Foundation
import Testing
@testable import Minidisc

@Suite("Last.fm HTTP client")
nonisolated struct LastFMClientTests {
    private let keys = LastFMKeys(apiKey: "test-key", secret: "test-secret")
    private var session: LastFMSession {
        LastFMSession(keys: keys, username: "test-user", sessionKey: "session-key")
    }
    private let track = LastFMTrack(artist: "Mø & +", title: "Été=1?", album: "#1 / 🦊", duration: 193)

    private func client(_ body: String, status: Int = 200,
                        check: @Sendable @escaping (URLRequest) throws -> Void = { _ in }) -> LastFMClient {
        LastFMClient { request in
            let url = try #require(request.url)
            #expect(url.scheme == "https")
            #expect(url.host == "ws.audioscrobbler.com")
            #expect(url.path == "/2.0" || url.path == "/2.0/")
            #expect(request.value(forHTTPHeaderField: "User-Agent")?.contains("Minidisc") == true)
            #expect(!url.absoluteString.contains("test-secret"))
            #expect(!url.absoluteString.contains("session-key"))
            try check(request)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
            return (Data(body.utf8), response)
        }
    }

    @Test func signedTokenAndSessionExchange() async throws {
        let start = client(#"{"token":"temporary-token"}"#) { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.query == "api_key=test-key&api_sig=39bae77d40858d61e776b52ae9d3120a&format=json&method=auth.getToken")
        }
        let token = try await start.requestToken(keys: keys)
        #expect(token == "temporary-token")
        let finish = client(#"{"session":{"name":"test-user","key":"session-key","subscriber":0}}"#) { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.query == "api_key=test-key&api_sig=5bac44914c846592bff23975ed625082&format=json&method=auth.getSession&token=temporary-token")
        }
        let connected = try await finish.session(keys: keys, token: token)
        #expect(connected == session)
    }

    @Test func writesSignOriginalTextAndEscapeTheFormOnlyOnce() async throws {
        let nowPlaying = client(##"{"nowplaying":{"ignoredMessage":{"code":"0","#text":""}}}"##) { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.query == nil)
            let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(body.contains("api_sig=09c25573d38823672a3c689aebad8dcb"))
            #expect(body.contains("method=track.updateNowPlaying"))
            #expect(!body.contains("timestamp"))
            #expect(!body.contains("test-secret"))
        }
        try await nowPlaying.nowPlaying(track, session: session)
        let scrobble = client(#"{"scrobbles":{"@attr":{"accepted":1,"ignored":0},"scrobble":{"ignoredMessage":{"code":0}}}}"#) { request in
            #expect(request.httpMethod == "POST")
            #expect(request.url?.query == nil)
            #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/x-www-form-urlencoded") == true)
            let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
            #expect(body == "album=%231%20%2F%20%F0%9F%A6%8A&api_key=test-key&api_sig=1de3c1cbc2fdd85726a9719c9f3af27f" +
                    "&artist=M%C3%B8%20%26%20%2B&duration=193&format=json&method=track.scrobble&sk=session-key" +
                    "&timestamp=1760000000&track=%C3%89t%C3%A9%3D1%3F")
        }
        try await scrobble.scrobble(track, timestamp: 1_760_000_000, session: session)
    }

    @Test func publicReadNeedsOnlyTheAPIKey() async throws {
        let json = #"{"similartracks":{"track":[]}}"#
        let api = client(json) { request in
            #expect(request.httpMethod == "GET")
            #expect(request.url?.query == "api_key=test-key&artist=A%2BB&format=json&method=track.getSimilar&track=A%20%26%20B")
        }
        let data = try await api.get(method: "track.getSimilar", parameters: ["artist": "A+B", "track": "A & B"], apiKey: keys.apiKey)
        #expect(data == Data(json.utf8))
    }

    @Test func filteredSubmissionIsNotReportedAsAccepted() async throws {
        let api = client(#"{"scrobbles":{"@attr":{"accepted":0,"ignored":1},"scrobble":[{"ignoredMessage":{"code":"3"}}]}}"#)
        await #expect(throws: LastFMError.ignored(3)) {
            try await api.scrobble(track, timestamp: 100, session: session)
        }
    }

    @Test func inspectAPIErrorsRegardlessOfHTTPStatus() async throws {
        let pending = client(#"{"error":14,"message":"Not yet authorized"}"#)
        await #expect(throws: LastFMError.api(14)) {
            try await pending.session(keys: keys, token: "pending")
        }
        let revoked = client(#"{"error":"9"}"#, status: 403)
        await #expect(throws: LastFMError.api(9)) {
            try await revoked.nowPlaying(track, session: session)
        }
        let limited = client(#"{"error":29}"#, status: 429)
        await #expect(throws: LastFMError.api(29)) {
            try await limited.get(method: "track.getSimilar", parameters: [:], apiKey: keys.apiKey)
        }
    }

    @Test func malformedAndUnavailableResponsesAreNotSuccesses() async throws {
        let offline = client("Service temporarily unavailable", status: 503)
        await #expect(throws: LastFMError.http(503)) { try await offline.requestToken(keys: keys) }
        let invalid = client(#"{"session":{"name":"test-user","key":""}}"#)
        await #expect(throws: LastFMError.invalidResponse) {
            try await invalid.session(keys: keys, token: "temporary-token")
        }
        await #expect(throws: LastFMError.invalidResponse) {
            try await invalid.scrobble(track, timestamp: 100, session: session)
        }
    }
}
