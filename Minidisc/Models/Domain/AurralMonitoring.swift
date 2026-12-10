import Foundation

nonisolated struct AurralMonitorRules: Codable, Equatable, Sendable {
    var catalog: String
    var sinceYear: Int?
    var latestCount: Int
    var newReleases: Bool
    var types: [String]
    var extraTypes: [String]
    var edition: String
    var topTracks: Int
}

nonisolated struct AurralMonitoring: Decodable, Equatable, Sendable {
    var monitored: Bool
    var useDefault: Bool
    var rules: AurralMonitorRules?
    let defaultRules: AurralMonitorRules

    var canSave: Bool {
        guard monitored && !useDefault else { return true }
        guard let rules, !rules.types.isEmpty else { return false }
        return (rules.catalog != "none" || rules.newReleases || rules.topTracks > 0)
            && (rules.catalog != "since" || rules.sinceYear != nil)
    }

    struct Payload: Encodable {
        let monitored: Bool
        let useDefault: Bool?
        let rules: AurralMonitorRules?
    }

    var payload: Payload {
        Payload(monitored: monitored, useDefault: monitored ? useDefault : nil,
                rules: monitored && !useDefault ? rules : nil)
    }
}

nonisolated struct AurralMonitoringPlan: Decodable, Sendable {
    struct Entry: Decodable {
        let title: String
        let reason: String?
    }
    let releases: [Entry]?
    let topTracks: [Entry]?
    let skipped: [Entry]?
    let skippedTracks: [Entry]?
    let topTracksError: String?
}

nonisolated struct AurralExclusion: Decodable, Identifiable, Sendable {
    let id: Int
    let title: String
}

nonisolated struct AurralReleaseGroup: Decodable, Identifiable, Sendable {
    let id: String
    let title: String
    let date: String?
    enum CodingKeys: String, CodingKey {
        case id, title
        case date = "first-release-date"
    }
}

extension Notification.Name {
    static let aurralLibraryDidChange = Notification.Name("minidisc.aurralLibraryDidChange")
}
