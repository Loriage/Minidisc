import Foundation

nonisolated struct AurralAlbumSource: Sendable {
    let releaseID: String?
    let title: String?
    let cover: String?
    let credit: AurralReleaseGroup.Credit?
    let libraryAlbum: AurralLibraryAlbum?

    var releaseType: String?

    static func catalog(id: String, title: String?, cover: String?, credit: AurralReleaseGroup.Credit? = nil, releaseType: String? = nil) -> Self {
        Self(releaseID: id, title: title, cover: cover, credit: credit, libraryAlbum: nil, releaseType: releaseType)
    }

    static func library(_ album: AurralLibraryAlbum) -> Self {
        let group = album.releaseGroupMbid.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
        return Self(releaseID: group, title: album.albumName, cover: nil, credit: nil, libraryAlbum: album, releaseType: album.releaseType)
    }
}

nonisolated struct AurralAlbumTrack: Decodable, Sendable {
    struct Credit: Decodable { let name: String; let joinPhrase: String? }
    let mbid: String?
    let title: String
    let trackNumber: Int?
    let discNumber: Int?
    let discTitle: String?
    let length: Int?
    let credits: [Credit]?
    var streamPath: String?
    var streamFormat: String?

    var artistNames: String? { credits?.map { $0.name + ($0.joinPhrase ?? "") }.joined() }
}

nonisolated struct AurralFileReference: Codable, Hashable, Sendable {
    enum Route: String, Codable { case file = "file-stream", recording = "stream" }
    enum Source: Codable, Hashable, Sendable {
        case library(albumID: Int, trackID: Int, route: Route)
        case playlist(playlistID: String, jobID: String)
    }

    let scope: String
    let source: Source

    init(scope: String, source: Source) {
        self.scope = scope
        self.source = source
    }

    init(scope: String, albumID: Int, trackID: Int, route: Route = .file) {
        self.init(scope: scope, source: .library(albumID: albumID, trackID: trackID, route: route))
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        scope = try container.decode(String.self, forKey: .scope)
        if let source = try container.decodeIfPresent(Source.self, forKey: .source) {
            self.source = source
        } else {
            // Restore queues saved before playlists, including the original file-only format.
            enum LegacyKeys: CodingKey { case albumID, trackID, route }
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            source = .library(albumID: try legacy.decode(Int.self, forKey: .albumID),
                              trackID: try legacy.decode(Int.self, forKey: .trackID),
                              route: try legacy.decodeIfPresent(Route.self, forKey: .route) ?? .file)
        }
    }

    var id: String {
        switch source {
        case let .library(_, trackID, route):
            let kind = route == .file ? "track" : "recording"
            return "aurral:\(scope):\(kind):\(trackID)"
        case let .playlist(_, jobID):
            return "aurral:\(scope):job:\(jobID)"
        }
    }

    var albumKey: String? {
        guard case let .library(albumID, _, _) = source else { return nil }
        return "aurral:\(scope):album:\(albumID)"
    }

    private var artworkKey: String? {
        if case let .playlist(playlistID, _) = source { return "aurral:\(scope):playlist:\(playlistID)" }
        return albumKey
    }

    func song(title: String, artist: String?, album: String?, durationMS: Int?, format: String?,
              discNumber: Int? = nil, trackNumber: Int? = nil) -> DisplayableSong {
        DisplayableSong(id: id, title: title, artist: artist, albumId: nil, albumName: album, artistId: nil, genre: nil,
                        duration: Double(durationMS ?? 0) / 1000, discNumber: discNumber, trackNumber: trackNumber,
                        isDownloaded: false, coverArtId: artworkKey, audioFormat: format?.uppercased(),
                        replayGainTrackGain: nil, replayGainTrackPeak: nil, replayGainAlbumGain: nil, replayGainAlbumPeak: nil,
                        replayGainBaseGain: nil, replayGainFallbackGain: nil, aurralFile: self)
    }
}

nonisolated enum AurralAlbumRequestState: Equatable, Sendable {
    case canRequest, requested
    case inLibrary(albumID: String)
}
