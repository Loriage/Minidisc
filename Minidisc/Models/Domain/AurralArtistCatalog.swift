import Foundation

nonisolated struct AurralReleaseGroup: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let date: String?
    let type: String?
    let secondaryTypes: [String]?
    let listenerCount: Int?
    let coverUrl: String?
    let credits: [Credit]?

    struct Credit: Decodable {
        struct Artist: Decodable { let id: String?; let name: String? }
        let name: String?
        let artist: Artist?
    }

    enum CodingKeys: String, CodingKey {
        case id, title, listenerCount, coverUrl
        case date = "first-release-date", type = "primary-type", secondaryTypes = "secondary-types", credits = "artist-credit"
    }

    var year: String? { date.map { String($0.prefix(4)) } }

    enum Category { case albums, singles, compilations }

    var category: Category? {
        if type == "Compilation" || secondaryTypes?.contains("Compilation") == true { return .compilations }
        switch type {
        case "Album": return .albums
        case "Single", "EP": return .singles
        default: return nil
        }
    }

    fileprivate var featuredRank: Int {
        guard secondaryTypes?.isEmpty != false else { return 3 }
        return ["Album", "EP", "Single"].firstIndex(of: type ?? "") ?? 3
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

    struct ExternalLink: Decodable {
        let type: String?
        let target: String
        var url: URL? {
            guard let url = URL(string: target), let scheme = url.scheme?.lowercased(),
                  ["http", "https"].contains(scheme), url.host != nil else { return nil }
            return url
        }
    }

    let id: String
    let releases: [AurralReleaseGroup]
    let appearances: [AurralReleaseGroup]
    let hasMoreAppearances: Bool?
    var topTracks: [Track]
    var similar: [RelatedArtist]
    let bio: String?
    let genres: [String]
    let links: [ExternalLink]

    enum CodingKeys: String, CodingKey {
        case releases = "release-groups", appearances = "appears-on-release-groups"
        case hasMoreAppearances = "appears-on-has-more"
        case id, topTracks, similar, bio, genres, links
    }

    var externalLinks: [ExternalLink] {
        var seen = Set<URL>()
        return links.filter { link in
            guard let url = link.url else { return false }
            return seen.insert(url).inserted
        }
    }

    var isEmpty: Bool {
        releases.isEmpty && appearances.isEmpty && topTracks.isEmpty && similar.isEmpty
            && (bio ?? "").isEmpty && genres.isEmpty && links.allSatisfy { $0.url == nil }
    }

    func releases(in category: AurralReleaseGroup.Category) -> [AurralReleaseGroup] {
        let all = releases.filter { $0.category == category }
        let studio = all.filter { ($0.secondaryTypes ?? []).allSatisfy { $0 == "Compilation" } }
        return (studio.isEmpty ? all : studio).sorted { ($0.date ?? "") > ($1.date ?? "") }
    }

    func featured(excluding ids: Set<String>) -> AurralReleaseGroup? {
        releases.filter { !ids.contains($0.id.lowercased()) }.min {
            if $0.featuredRank != $1.featuredRank { return $0.featuredRank < $1.featuredRank }
            if ($0.listenerCount ?? 0) != ($1.listenerCount ?? 0) {
                return ($0.listenerCount ?? 0) > ($1.listenerCount ?? 0)
            }
            return ($0.date ?? "") > ($1.date ?? "")
        }
    }
}

nonisolated struct AurralArtistPlaylist: Decodable, Identifiable, Sendable {
    let id: String
    let name: String
    let curator: String?
    let artworkUrl: String?
    let provider: String
}
