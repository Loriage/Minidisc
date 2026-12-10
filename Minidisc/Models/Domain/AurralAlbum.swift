import Foundation

nonisolated struct AurralAlbumSource: Sendable {
    let releaseID: String?
    let title: String?
    let cover: String?
    let credit: AurralReleaseGroup.Credit?
    let libraryAlbum: AurralLibraryAlbum?

    static func catalog(id: String, title: String?, cover: String?, credit: AurralReleaseGroup.Credit? = nil) -> Self {
        Self(releaseID: id, title: title, cover: cover, credit: credit, libraryAlbum: nil)
    }

    static func library(_ album: AurralLibraryAlbum) -> Self {
        let group = album.releaseGroupMbid.flatMap { UUID(uuidString: $0) != nil ? $0 : nil }
        return Self(releaseID: group, title: album.albumName, cover: nil, credit: nil, libraryAlbum: album)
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

    var id: String { "aurral:\(scope):track:\(trackID)" }
    var albumKey: String { "aurral:\(scope):album:\(albumID)" }
}

nonisolated enum AurralAlbumRequestState: Equatable, Sendable {
    case canRequest, requested
    case inLibrary(albumID: String)
}
