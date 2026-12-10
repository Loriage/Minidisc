import Foundation

nonisolated enum AurralReviewReason: Equatable {
    case durationUnavailable, partialTitle, partialArtist, missingArtist
    case shorter(Double), longer(Double)
    case other(String)

    static func parse(_ message: String?) -> [Self] {
        guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty else { return [] }
        let prefix = "downloaded file "
        guard message.hasPrefix(prefix) else { return [.other(message)] }

        let clauses = message.dropFirst(prefix.count).replacingOccurrences(of: " and ", with: ", ").components(separatedBy: ", ")
        var reasons: [Self] = []
        for clause in clauses {
            guard let reason = Self(clause: clause) else { return [.other(message)] }
            if reason == .partialTitle {
                reasons.insert(reason, at: 0)
            } else {
                reasons.append(reason)
            }
        }
        return reasons
    }

    private init?(clause: String) {
        switch clause {
        case "has no comparable length": self = .durationUnavailable
        case "has a title that only partly matches the requested track": self = .partialTitle
        case "has an artist tag that only partly matches the requested artist": self = .partialArtist
        case "has no artist tag": self = .missingArtist
        default:
            guard let match = clause.wholeMatch(of: /is ([0-9]+(?:\.[0-9]+)?)s (shorter|longer) than the requested track/),
                  let seconds = Double(match.1) else { return nil }
            self = match.2 == "shorter" ? .shorter(seconds) : .longer(seconds)
        }
    }

    var description: String {
        switch self {
        case .durationUnavailable: String(localized: "No comparable duration", table: "Aurral")
        case .partialTitle: String(localized: "Partial title match", table: "Aurral")
        case .partialArtist: String(localized: "Partial artist match", table: "Aurral")
        case .missingArtist: String(localized: "Missing artist tag", table: "Aurral")
        case .shorter(let seconds): String(localized: "\(seconds.formatted()) s shorter", table: "Aurral")
        case .longer(let seconds): String(localized: "\(seconds.formatted()) s longer", table: "Aurral")
        case .other(let text): text
        }
    }
}
