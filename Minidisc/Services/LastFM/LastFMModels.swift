import Foundation

nonisolated struct LastFMKeys: Codable, Equatable, Sendable {
    let apiKey: String
    let secret: String
}

nonisolated struct LastFMSession: Codable, Equatable, Sendable {
    let keys: LastFMKeys
    let username: String
    let sessionKey: String
}

nonisolated struct LastFMDiscoveryAccount: Hashable, Sendable {
    let username: String
    let apiKey: String
}

nonisolated struct LastFMAuthorization: Sendable {
    let keys: LastFMKeys
    let token: String
    let url: URL

    init(keys: LastFMKeys, token: String) throws {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.last.fm"
        components.path = "/api/auth/"
        components.queryItems = [URLQueryItem(name: "api_key", value: keys.apiKey),
                                 URLQueryItem(name: "token", value: token)]
        guard !token.isEmpty, let url = components.url else { throw LastFMError.invalidResponse }
        self.keys = keys
        self.token = token
        self.url = url
    }
}

nonisolated struct LastFMTrack: Codable, Equatable, Sendable {
    let artist: String
    let title: String
    let album: String?
    let duration: Int
}

extension LastFMTrack {
    nonisolated init?(song: DisplayableSong) {
        let title = song.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, let artist = song.artist?.trimmingCharacters(in: .whitespacesAndNewlines),
              !artist.isEmpty, song.duration.isFinite, song.duration >= 0,
              let seconds = Int(exactly: song.duration.rounded()) else { return nil }

        // Local imports can use the file name as a placeholder when no title tag exists.
        if let file = song.localFile {
            if let hasTitle = song.hasEmbeddedTitle {
                guard hasTitle else { return nil }
            } else {
                let filename = URL(fileURLWithPath: file.relativePath).deletingPathExtension().lastPathComponent
                guard filename != song.title else { return nil }
            }
        }
        let album = song.albumName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(artist: artist, title: title, album: album?.isEmpty == true ? nil : album, duration: seconds)
    }
}
