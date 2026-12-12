import Foundation

nonisolated struct AurralArtist: Decodable, Identifiable, Sendable {
    struct Picture: Decodable {
        let image: String?
        let types: [String]?
    }

    let id: String
    let mbid: String?
    let artistName: String
    var monitored: Bool?
    struct Statistics: Decodable { let albumCount: Int? }
    let statistics: Statistics?
    let images: [Picture]?

    static func poster(in pictures: [Picture]) -> URL? {
        let picture = pictures.first { $0.types?.contains("Poster") == true } ?? pictures.first
        guard let source = picture?.image, let url = URL(string: source),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) else { return nil }
        return url
    }
}

nonisolated struct AurralLibraryAlbum: Decodable, Identifiable, Sendable {
    struct Statistics: Decodable {
        let trackCount: Int?
        let trackFileCount: Int?
    }

    let id: String
    let albumName: String
    let artistMbid: String?
    let artistName: String?
    let mbid: String?
    let releaseGroupMbid: String?
    var monitored: Bool?
    let releaseDate: String?
    let statistics: Statistics?

    let available: Bool?
    let trackListComplete: Bool?
    var libraryCategory: AurralReleaseGroup.Category?
    var releaseType: String?

    var catalogIDs: Set<String> { Set([mbid, releaseGroupMbid].compactMap { $0?.lowercased() }) }

    var isComplete: Bool {
        guard available != false, trackListComplete != false, let total = statistics?.trackCount, total > 0 else { return false }
        return (statistics?.trackFileCount ?? 0) >= total
    }

    var trackProgress: String? {
        guard let total = statistics?.trackCount, total > 0, let available = statistics?.trackFileCount else { return nil }
        return "\(available)/\(total)"
    }
}
