import Foundation

nonisolated struct AurralReleaseGroup: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let date: String?
    let type: String?
    let secondaryTypes: [String]?
    let coverUrl: String?
    let credits: [Credit]?

    struct Credit: Decodable {
        struct Artist: Decodable { let id: String?; let name: String? }
        let name: String?
        let artist: Artist?
    }

    enum CodingKeys: String, CodingKey {
        case id, title, coverUrl
        case date = "first-release-date", type = "primary-type", secondaryTypes = "secondary-types", credits = "artist-credit"
    }

    var year: String? { date.map { String($0.prefix(4)) } }

    static func requestTitle(for type: String?) -> LocalizedStringResource {
        switch type?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "single": .init("Request single", table: "Aurral")
        case "ep": .init("Request EP", table: "Aurral")
        default: .init("Request album", table: "Aurral")
        }
    }

    enum Category: String, Decodable, CaseIterable {
        case albums, singles, compilations

        var title: LocalizedStringResource {
            switch self {
            case .albums: "Albums"
            case .singles: .init("Singles and EPs", table: "Aurral")
            case .compilations: .init("Compilations", table: "Aurral")
            }
        }
    }

    var category: Category? {
        if type == "Compilation" || secondaryTypes?.contains("Compilation") == true { return .compilations }
        switch type {
        case "Album": return .albums
        case "Single", "EP": return .singles
        default: return nil
        }
    }
}

nonisolated struct AurralArtistCatalog: Decodable, Sendable {
    struct Track: Decodable, Identifiable {
        let id: String
        let title: String
        let album: String?
        let albumMbid: String?
        let trackMbid: String?
        let artworkUrl: String?
        let durationMS: Int?
        enum CodingKeys: String, CodingKey {
            case id, title, album, albumMbid, trackMbid, artworkUrl
            case durationMS = "duration_ms"
        }
    }

    struct RelatedArtist: Decodable, Identifiable {
        let id: String
        let name: String
        let image: String?
    }

    let id: String
    let releases: [AurralReleaseGroup]
    let appearances: [AurralReleaseGroup]
    let hasMoreAppearances: Bool?
    var topTracks: [Track]
    var similar: [RelatedArtist]
    let genres: [String]

    enum CodingKeys: String, CodingKey {
        case releases = "release-groups", appearances = "appears-on-release-groups"
        case hasMoreAppearances = "appears-on-has-more"
        case id, topTracks, similar, genres
    }

    var isEmpty: Bool {
        releases.isEmpty && appearances.isEmpty && topTracks.isEmpty && similar.isEmpty
            && genres.isEmpty
    }

    func releases(in category: AurralReleaseGroup.Category) -> [AurralReleaseGroup] {
        let all = releases.filter { $0.category == category }
        let studio = all.filter { ($0.secondaryTypes ?? []).allSatisfy { $0 == "Compilation" } }
        return (studio.isEmpty ? all : studio).sorted { ($0.date ?? "") > ($1.date ?? "") }
    }
}

nonisolated struct AurralArtistPlaylist: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let curator: String?
    let artworkUrl: String?
    let provider: String
}
