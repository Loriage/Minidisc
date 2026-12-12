import CryptoKit
import Foundation

nonisolated enum LastFMError: Error, Equatable {
    case api(Int)
    case http(Int)
    case invalidResponse
    case ignored(Int)
}

nonisolated protocol LastFMServing: Sendable {
    func requestToken(keys: LastFMKeys) async throws -> String
    func session(keys: LastFMKeys, token: String) async throws -> LastFMSession
    func nowPlaying(_ track: LastFMTrack, session: LastFMSession) async throws
    func scrobble(_ track: LastFMTrack, timestamp: Int, session: LastFMSession) async throws
}

nonisolated struct LastFMClient: LastFMServing {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private typealias Object = [String: Any]
    private let send: Transport

    // Neither the signed authorization URL nor a scrobble body should follow a redirect.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        send = { try await session.data(for: $0, delegate: NoRedirects()) }
    }

    init(send: @escaping Transport) {
        self.send = send
    }

    func get(method: String, parameters: [String: String], apiKey: String) async throws -> Data {
        try await request(method, parameters: parameters, apiKey: apiKey) { data, _ in data }
    }

    func requestToken(keys: LastFMKeys) async throws -> String {
        try await request("auth.getToken", apiKey: keys.apiKey, secret: keys.secret) { _, object in
            guard let token = object["token"] as? String, !token.isEmpty else { throw LastFMError.invalidResponse }
            return token
        }
    }

    func session(keys: LastFMKeys, token: String) async throws -> LastFMSession {
        try await request("auth.getSession", parameters: ["token": token], apiKey: keys.apiKey, secret: keys.secret) { _, object in
            guard let session = object["session"] as? Object,
                  let username = session["name"] as? String, !username.isEmpty,
                  let key = session["key"] as? String, !key.isEmpty else { throw LastFMError.invalidResponse }
            return LastFMSession(keys: keys, username: username, sessionKey: key)
        }
    }

    func nowPlaying(_ track: LastFMTrack, session: LastFMSession) async throws {
        try await submit(track, timestamp: nil, session: session)
    }

    func scrobble(_ track: LastFMTrack, timestamp: Int, session: LastFMSession) async throws {
        try await submit(track, timestamp: timestamp, session: session)
    }

    private func submit(_ track: LastFMTrack, timestamp: Int?, session: LastFMSession) async throws {
        var fields = ["artist": track.artist, "track": track.title, "sk": session.sessionKey]
        fields["album"] = track.album
        if track.duration > 0 { fields["duration"] = String(track.duration) }
        if let timestamp { fields["timestamp"] = String(timestamp) }
        let method = timestamp == nil ? "track.updateNowPlaying" : "track.scrobble"
        try await request(method, parameters: fields, apiKey: session.keys.apiKey, secret: session.keys.secret, post: true) { _, json in
            let result: Object?
            if timestamp == nil {
                result = json["nowplaying"] as? Object
            } else {
                let scrobbles = json["scrobbles"] as? Object
                let item = scrobbles?["scrobble"]
                result = (item as? Object) ?? (item as? [Object])?.first
            }
            // Even a 200 response may report that a particular track was filtered.
            guard let message = result?["ignoredMessage"] as? Object,
                  let code = Self.integer(message["code"]) else { throw LastFMError.invalidResponse }
            if code != 0 { throw LastFMError.ignored(code) }
        }
    }

    private static func integer(_ value: Any?) -> Int? {
        if let string = value as? String { return Int(string) }
        return value as? Int
    }

    private func request<Value: Sendable>(
        _ method: String, parameters: [String: String] = [:], apiKey: String, secret: String? = nil,
        post: Bool = false, parse: (Data, Object) throws -> Value
    ) async throws -> Value {
        var fields = parameters
        fields["method"] = method
        fields["api_key"] = apiKey
        if let secret {
            // Last.fm signs the unescaped UTF-8 pairs, before adding api_sig and format.
            let input = fields.sorted { $0.key < $1.key }.map { $0.key + $0.value }.joined() + secret
            fields["api_sig"] = Insecure.MD5.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        fields["format"] = "json"
        let encoded = fields.sorted { $0.key < $1.key }.map {
            Self.escape($0.key) + "=" + Self.escape($0.value)
        }.joined(separator: "&")
        let endpoint = "https://ws.audioscrobbler.com/2.0/"
        guard let url = URL(string: post ? endpoint : endpoint + "?" + encoded) else { throw LastFMError.invalidResponse }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("Minidisc/1.0 (https://github.com/Loriage/Minidisc)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if post {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(encoded.utf8)
        }
        let (data, response) = try await send(request)
        guard let http = response as? HTTPURLResponse else { throw LastFMError.invalidResponse }
        let json = try? JSONSerialization.jsonObject(with: data) as? Object
        if let error = json?["error"], let code = Self.integer(error) { throw LastFMError.api(code) }
        guard (200..<300).contains(http.statusCode) else { throw LastFMError.http(http.statusCode) }
        guard let json, json["error"] == nil else { throw LastFMError.invalidResponse }
        return try parse(data, json)
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved)!
    }
}
