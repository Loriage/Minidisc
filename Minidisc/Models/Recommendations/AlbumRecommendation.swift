import Foundation

nonisolated struct AlbumRecommendation: Sendable, Equatable, Hashable {
    let id: String?
    let title: String
    let artistName: String
    let releaseDate: Date?
    let coverArtURL: URL?
    let inLibrary: Bool
    /// The credit order is not guaranteed by Fresh Releases.
    var artistMBIDs: Set<UUID> = []

    /// ListenBrainz identifies a fresh release by its MusicBrainz release group.
    var releaseGroupID: UUID? {
        id.flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
}
