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
    let scope: String
    let albumID: Int
    let trackID: Int

    // Older saved queues contain file-stream references without a route.
    enum Route: String, Codable { case file = "file-stream", recording = "stream" }
    var route: Route?
    var streamRoute: Route { route ?? .file }

    var id: String {
        let kind = streamRoute == .file ? "track" : "recording"
        return "aurral:\(scope):\(kind):\(trackID)"
    }
    var albumKey: String { "aurral:\(scope):album:\(albumID)" }

    func song(title: String, artist: String?, album: String?, durationMS: Int?, format: String?,
              discNumber: Int? = nil, trackNumber: Int? = nil) -> DisplayableSong {
        DisplayableSong(id: id, title: title, artist: artist, albumId: nil, albumName: album, artistId: nil, genre: nil,
                        duration: Double(durationMS ?? 0) / 1000, discNumber: discNumber, trackNumber: trackNumber,
                        isDownloaded: false, coverArtId: albumKey, audioFormat: format?.uppercased(),
                        replayGainTrackGain: nil, replayGainTrackPeak: nil, replayGainAlbumGain: nil, replayGainAlbumPeak: nil,
                        replayGainBaseGain: nil, replayGainFallbackGain: nil, aurralFile: self)
    }
}

nonisolated enum AurralAlbumRequestState: Equatable, Sendable {
    case canRequest, requested
    case inLibrary(albumID: String)
}
