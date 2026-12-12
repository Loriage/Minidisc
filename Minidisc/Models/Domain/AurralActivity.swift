import Foundation

nonisolated struct AurralHistoryPage: Decodable, Sendable {
    let items: [Entry]
    let total: Int

    struct Entry: Decodable, Identifiable, Sendable {
        let id: String
        let status: String
        let statusLabel: String?
        let title: String
        let subtitle: String?
        let artistName: String?
        let albumName: String?
        let trackName: String?
        let requestedAt: String?
        let completedAt: String?

        var displayTitle: String { text(trackName) ?? text(albumName) ?? title }
        var displaySubtitle: String? { text(artistName) ?? text(subtitle) }

        private func text(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return trimmed
        }

        var date: Date? {
            guard let value = completedAt ?? requestedAt else { return nil }
            return (try? Date(value, strategy: .iso8601)) ??
                (try? Date(value, strategy: .iso8601.time(includingFractionalSeconds: true)))
        }
    }
}

nonisolated struct AurralActivityJob: Decodable, Identifiable, Sendable {
    enum Action: String { case approve, deny }

    let id: String
    let status: String
    let trackName: String
    let artistName: String?
    let albumName: String?
    let albumMbid: String?
    let playlistType: String?
    let playlistId: String?
    let error: String?
    let createdAt: Int64?
}

nonisolated struct AurralActivityItem: Identifiable {
    enum ID: Hashable {
        case album(playlist: String?, release: String)
        case track(String)
    }

    let id: ID
    let first: AurralActivityJob
    let jobs: [AurralActivityJob]

    var title: String {
        if case .album = id, let album = first.albumName { return album }
        return first.trackName
    }

    var subtitle: String {
        if case .album = id { return first.artistName ?? "" }
        return [first.artistName, first.albumName].compactMap { $0 }.joined(separator: " · ")
    }

    static func group(_ jobs: [AurralActivityJob]) -> [Self] {
        let sorted = jobs.sorted {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return $0.id < $1.id
        }
        func key(_ job: AurralActivityJob) -> ID {
            if let id = job.albumMbid, !id.isEmpty {
                return .album(playlist: job.playlistType ?? job.playlistId, release: id)
            }
            return .track(job.id)
        }
        let groups = Dictionary(grouping: sorted, by: key)
        var seen = Set<ID>()
        return sorted.compactMap { job in
            let id = key(job)
            guard seen.insert(id).inserted, let tracks = groups[id] else { return nil }
            return Self(id: id, first: job, jobs: tracks)
        }
    }
}
