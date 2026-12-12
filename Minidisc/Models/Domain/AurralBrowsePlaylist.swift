import Foundation

nonisolated struct AurralBrowsePlaylist: Decodable, Identifiable, Sendable {
    let playlistID: String
    let provider: String
    let name: String
    let curator: String?
    let artworkUrl: String?
    let trackCount: Int?

    var id: String { "\(provider):\(playlistID)" }

    enum CodingKeys: String, CodingKey {
        case playlistID = "id"
        case provider, name, curator, artworkUrl, trackCount
    }

    func subtitle(loadedCount: Int? = nil) -> String? {
        let tracks = (loadedCount ?? trackCount).map { String(localized: "\($0) tracks") }
        let parts = [provider == "community" ? curator : nil, tracks].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

nonisolated struct AurralPlaylistShelf: Decodable, Sendable {
    struct Category: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let group: String
        let playlists: [AurralBrowsePlaylist]
    }
    let forYou: [AurralBrowsePlaylist]
    let categories: [Category]

    var browse: [Category] {
        ["mood", "decade", "genre"].flatMap { group in
            categories.filter { $0.group == group && !$0.playlists.isEmpty }
        }
    }
}

nonisolated struct AurralBrowsePlaylistDetail: Decodable, Sendable {
    struct Track: Decodable, Sendable {
        let trackName: String
        let artistName: String
        let durationMs: Int?
    }
    let description: String?
    let tracks: [Track]
    let libraryPlaylistId: String?
}

nonisolated struct AurralPlaylistJob: Decodable, Sendable {
    let id: String
    let status: String
    let trackName: String
    let artistName: String?
    let albumName: String?
    let durationMs: Int?
    let streamFormat: String?
}

nonisolated struct AurralNoPlayableTracks: LocalizedError {
    var errorDescription: String? { String(localized: "There are no playable tracks in this selection.") }
}
