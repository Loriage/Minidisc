import Foundation

nonisolated struct AurralLibraryAlbumPage: Decodable {
    let items: [Item]
    let hasMore: Bool

    struct Item: Decodable {
        let id: Int
        let artistId: Int
        let title: String
        let albumArtist: String?
        let mbid: String?
        let releaseGroupMbid: String?
        let releaseDate: String?
        let monitored: Bool?
        let available: Bool?
        let trackCount: Int?
        let availableTrackCount: Int?
        let metadata: Metadata?

        struct Metadata: Decodable {
            let albumType: String?
            let releaseType: String?
            let tags: Tags?
            let trackListComplete: Bool?

            struct Tags: Decodable {
                let releaseType: String?

                enum CodingKeys: String, CodingKey { case releaseType, releasetype }

                init(from decoder: Decoder) throws {
                    guard let values = try? decoder.container(keyedBy: CodingKeys.self) else {
                        releaseType = nil
                        return
                    }
                    let key: CodingKeys = values.contains(.releaseType) ? .releaseType : .releasetype
                    releaseType = (try? values.decode(String.self, forKey: key))
                        ?? (try? values.decode([String].self, forKey: key))?.first
                }
            }

            var primaryType: String? {
                [albumType, releaseType, tags?.releaseType].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
            }

            var category: AurralReleaseGroup.Category? {
                guard let type = primaryType else { return nil }
                switch type.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "single", "ep": return .singles
                default: return .albums
                }
            }
        }

        func album(for artist: AurralArtist) -> AurralLibraryAlbum {
            AurralLibraryAlbum(id: String(id), albumName: title, artistMbid: artist.mbid, artistName: albumArtist ?? artist.artistName,
                               mbid: mbid, releaseGroupMbid: releaseGroupMbid, monitored: monitored, releaseDate: releaseDate,
                               statistics: .init(trackCount: trackCount, trackFileCount: availableTrackCount), available: available,
                               trackListComplete: metadata?.trackListComplete, libraryCategory: metadata?.category, releaseType: metadata?.primaryType)
        }
    }
}

nonisolated struct AurralArtistDiscography {
    enum Entry: Identifiable {
        case catalog(AurralReleaseGroup, AurralLibraryAlbum?)
        case library(AurralLibraryAlbum)

        var id: String {
            switch self {
            case let .catalog(release, _): "catalog-" + release.id
            case let .library(album): "library-" + album.id
            }
        }

        var album: AurralLibraryAlbum? {
            switch self {
            case let .catalog(_, album): album
            case let .library(album): album
            }
        }

        var releaseID: String? {
            switch self {
            case let .catalog(release, _): release.id
            case let .library(album): AurralAlbumSource.library(album).releaseID
            }
        }

        var category: AurralReleaseGroup.Category {
            switch self {
            case let .catalog(release, album):
                if release.category == .compilations { return .compilations }
                return album?.libraryCategory ?? release.category ?? .albums
            case let .library(album): return album.libraryCategory ?? .albums
            }
        }

        var date: String {
            switch self {
            case let .catalog(release, album): release.date ?? album?.releaseDate ?? ""
            case let .library(album): album.releaseDate ?? ""
            }
        }
    }

    let sections: [AurralReleaseGroup.Category: [Entry]]
    let libraryByRelease: [String: AurralLibraryAlbum]

    init(catalog: AurralArtistCatalog?, library: [AurralLibraryAlbum]) {
        let byRelease = Dictionary(library.flatMap { album in album.catalogIDs.map { ($0, album) } },
                                   uniquingKeysWith: { first, _ in first })
        libraryByRelease = byRelease
        var entries: [Entry] = []
        var represented = Set<String>()
        var catalogIDs = Set<String>()
        for category in AurralReleaseGroup.Category.allCases {
            for release in catalog?.releases(in: category) ?? [] {
                let id = release.id.lowercased()
                guard catalogIDs.insert(id).inserted else { continue }
                let album = byRelease[id]
                if let album, !represented.insert(album.id).inserted { continue }
                entries.append(.catalog(release, album))
            }
        }
        for album in library where represented.insert(album.id).inserted {
            entries.append(.library(album))
        }
        sections = Dictionary(grouping: entries.sorted {
            $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date
        }, by: \.category)
    }
}
