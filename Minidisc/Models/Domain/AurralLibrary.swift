import Foundation

nonisolated struct AurralArtist: Decodable, Identifiable, Sendable {
    struct Picture: Decodable {
        let image: String?
        let types: [String]?
    }

    let id: String
    let mbid: String?
    let artistName: String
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
    let id: String
    let albumName: String
    let releaseDate: String?
}
