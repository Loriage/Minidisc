import Foundation

nonisolated struct AurralActivityJob: Decodable, Identifiable, Sendable {
    enum Issue { case review, missing }
    enum Action: String { case approve, deny, search }

    let id: String
    let status: String
    let trackName: String
    let artistName: String?
    let albumName: String?
    let albumMbid: String?
    let playlistType: String?
    let playlistId: String?
    let error: String?
    let monitored: Bool?
    let upgradeForJobId: String?
    let createdAt: Int64?

    var issue: Issue? {
        switch status {
        case "blocked": .review
        case "failed" where monitored != false && upgradeForJobId == nil: .missing
        default: nil
        }
    }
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
        let sorted = jobs.filter { $0.issue != nil }.sorted {
            if $0.createdAt != $1.createdAt { return ($0.createdAt ?? 0) > ($1.createdAt ?? 0) }
            return $0.id < $1.id
        }
        func key(_ job: AurralActivityJob) -> ID {
            if job.issue == .review, let id = job.albumMbid, !id.isEmpty {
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
