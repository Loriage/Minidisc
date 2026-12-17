import AVFoundation
import Foundation

/// Based on the actual audio output, independent of any connected CarPlay scene.
nonisolated enum AudioPlaybackRoute: Sendable {
    case standard, bluetoothA2DP, airPlay, carPlay

    init?(outputs: [AudioRouteOutputSnapshot]) {
        // The session can briefly report no ports while changing routes.
        guard !outputs.isEmpty else { return nil }
        if outputs.contains(where: { $0.portType == .airPlay }) { self = .airPlay }
        else if outputs.contains(where: { $0.portType == .carAudio }) { self = .carPlay }
        else if outputs.contains(where: { $0.portType == .bluetoothA2DP }) { self = .bluetoothA2DP }
        else { self = .standard }
    }
}

nonisolated enum AudioEngineState: Equatable, Sendable {
    case buffering
    case playing
    case paused
    case stopped
    case error
}

/// Per-load identity rejects late callbacks, including when the same song is loaded again.
nonisolated struct AudioEnginePlaybackToken: Hashable, Sendable {
    let rawValue: UInt64

    init(rawValue: UInt64) {
        self.rawValue = rawValue
    }
}

/// Safe diagnostics copied before AVPlayer releases a failed item. Never retain userInfo,
/// localized descriptions, error-log URLs, headers, or server-provided comments.
nonisolated struct AudioEngineFailure: Sendable, Equatable {
    struct Code: Sendable, Equatable {
        enum Domain: String, Sendable {
            case avFoundation, url, coreMedia, osStatus, other

            init(_ domain: String) {
                self = switch domain {
                case "AVFoundationErrorDomain": .avFoundation
                case NSURLErrorDomain: .url
                case "CoreMediaErrorDomain": .coreMedia
                case NSOSStatusErrorDomain: .osStatus
                default: .other
                }
            }
        }

        let domain: Domain
        let value: Int

        init(domain: String, value: Int) {
            self.domain = Domain(domain)
            self.value = value
        }
    }

    let codes: [Code]

    init(error: (any Error)?, logCode: Code? = nil) {
        var codes: [Code] = []
        var current = error as NSError?
        // A malformed NSError can even contain a cycle in its underlying-error chain.
        for _ in 0..<5 {
            guard let error = current else { break }
            codes.append(Code(domain: error.domain, value: error.code))
            current = error.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        if let logCode, !codes.contains(logCode) { codes.append(logCode) }
        self.codes = codes
    }

    /// This invalidates the player objects, not the media URL. Network retries on the
    /// same objects cannot recover, even when a different track is selected.
    var isMediaServicesReset: Bool {
        codes.contains {
            $0.domain == .avFoundation && $0.value == AVError.Code.mediaServicesWereReset.rawValue
        }
    }

    var diagnosticMeaning: String {
        let labels = codes.compactMap { code -> String? in
            switch code.domain {
            case .avFoundation:
                switch AVError.Code(rawValue: code.value) {
                case .mediaServicesWereReset: return "media-services-reset"
                case .failedToLoadMediaData: return "media-data-load-failed"
                case .fileFormatNotRecognized: return "unrecognized-file-format"
                case .decoderNotFound: return "decoder-not-found"
                case .decodeFailed: return "decode-failed"
                default: return nil
                }
            case .url:
                switch URLError.Code(rawValue: code.value) {
                case .timedOut: return "request-timeout"
                case .notConnectedToInternet: return "no-internet-connection"
                case .networkConnectionLost: return "connection-lost"
                case .cannotFindHost, .dnsLookupFailed: return "host-resolution-failed"
                case .cannotConnectToHost: return "host-connection-failed"
                case .dataNotAllowed: return "cellular-data-not-allowed"
                case .internationalRoamingOff: return "roaming-disabled"
                case .secureConnectionFailed: return "tls-connection-failed"
                case .serverCertificateUntrusted, .serverCertificateHasBadDate,
                     .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid: return "certificate-validation-failed"
                case .badServerResponse: return "invalid-server-response"
                case .cancelled: return "request-cancelled"
                default: return nil
                }
            default: return nil
            }
        }
        return labels.isEmpty ? "unspecified" : labels.joined(separator: "+")
    }

    var diagnosticDescription: String {
        codes.isEmpty ? "unknown" : codes.map { "\($0.domain.rawValue):\($0.value)" }.joined(separator: ",")
    }
}

/// A standby item that the engine has already promoted to the active output.
///
/// The orchestration layer uses this snapshot to adopt the exact physical playback without
/// resolving the media URL again at the network-sensitive transition boundary.
nonisolated struct AudioEnginePromotedPlayback: Sendable, Equatable {
    let playbackToken: AudioEnginePlaybackToken
    let trackID: String
    let sourceURL: URL
    let sourceHeaders: [String: String]
    /// Wall-clock instant at which the incoming deck became audible.
    let startedAt: Date
    /// Current position in the promoted item, including any lead-in seek.
    let position: TimeInterval
    /// Audio from the promoted item that has already been heard during an overlap.
    let audibleDuration: TimeInterval
}

/// Everything known at a natural track boundary, captured before deck roles change.
nonisolated struct AudioEngineTrackEnd: Sendable, Equatable {
    let endedPlaybackToken: AudioEnginePlaybackToken
    let endedPosition: TimeInterval
    let promotedPlayback: AudioEnginePromotedPlayback?
}

/// Events an `AudioEngine` reports back. Called on the engine's callback thread; a consumer that is an
/// actor hops to its executor itself (as `PlayerService` does today).
nonisolated protocol AudioEngineDelegate: AnyObject, Sendable {
    func audioEngineDidChangeState(_ state: AudioEngineState, playbackToken: AudioEnginePlaybackToken)
    /// The current track finished on its own (end of file), not by a user stop/skip.
    func audioEngineDidReachEndOfTrack(_ transition: AudioEngineTrackEnd)
    func audioEngineDidError(_ failure: AudioEngineFailure, playbackToken: AudioEnginePlaybackToken)
}

/// Synchronous, internally locked audio engine. PlayerService owns queue and session orchestration.
/// volume controls user gain; ReplayGain uses a separate path.
nonisolated protocol AudioEngine: AnyObject, Sendable {
    var delegate: AudioEngineDelegate? { get set }

    /// Starts or adopts an item and returns the identity attached to all callbacks for that load.
    @discardableResult
    func play(trackID: String, url: URL, headers: [String: String]) -> AudioEnginePlaybackToken
    func pause()
    func resume()
    func stop()
    /// Disposes invalid system audio objects. Preserves volume and monotonically increasing
    /// playback tokens, but leaves playback stopped until the caller starts a fresh item.
    func resetAfterMediaServicesReset()
    /// Repositions the active deck and returns only after the engine confirms (or rejects) the seek.
    /// `false` also covers a deck transition that made the request stale while it was in flight.
    func seek(to seconds: Double) async -> Bool

    var volume: Float { get set }
    var progress: Double { get }
    /// Source duration when available, with metadata as a fallback. Parsing may refine it
    /// in either direction; consumers must not keep only the largest observed duration.
    var duration: Double { get }
    var isSeekable: Bool { get }
    /// True when idle and ready to start a source (the cold-restore path checks this).
    var isReady: Bool { get }

    func applyReplayGain(dB: Float)

    /// Prepares the next `play` target. A zero crossfade uses native sequential playback;
    /// a positive duration requests an overlap on routes that support it.
    /// A later `play` with the same stable track ID
    /// adopts the pre-buffered source; any other ID discards it.
    func preloadNext(
        trackID: String,
        url: URL,
        headers: [String: String],
        crossfadeDuration: Double,
        replayGainDB: Float
    )

    /// Removes upcoming audio, whether queued or prepared on a crossfade deck.
    func cancelPreload()

    /// Whether buffered entries can survive a path change using the engine's own reconnect logic.
    var preservesPreloadOnNetworkChange: Bool { get }

    /// Whether setPlaybackRoute adapts the prepared transition without discarding its source.
    var preservesPreloadOnAirPlayChange: Bool { get }

    /// AirPlay always uses sequential playback, even when a crossfade is requested.
    /// Engines that cannot preserve the preparation must cancel it here.
    func setPlaybackRoute(_ route: AudioPlaybackRoute)

    /// Supplies the initial library duration and later refinements for transition planning.
    /// Engines may replace the initial fallback once the source duration is known.
    func setTrackDuration(_ seconds: Double)
}

extension AudioEngine {
    nonisolated var preservesPreloadOnNetworkChange: Bool { false }
    nonisolated var preservesPreloadOnAirPlayChange: Bool { false }
}
