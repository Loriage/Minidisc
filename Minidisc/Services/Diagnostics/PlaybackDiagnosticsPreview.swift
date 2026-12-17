import AudioStreaming
import Foundation

extension PlaybackDiagnostics {
    nonisolated struct Preview: Sendable {
        let output: String?
        let source: SourceKind?
        let request: PlaybackRequestDiagnostics?
        let issues: [Issue]

        init(snapshot: Event?, source: SourceKind?, request: PlaybackRequestDiagnostics?, issues: [Issue]) {
            self.source = source
            self.request = request
            self.issues = issues
            switch snapshot {
            case .streamingEngineSnapshot(let sample):
                let mode = sample.outputMode == .renderer ? "Renderer" : "RemoteIO"
                output = switch sample.route {
                case .standard: mode
                case .bluetoothA2DP: "\(mode) · Bluetooth"
                case .airPlay: "\(mode) · AirPlay"
                case .carPlay: "\(mode) · CarPlay"
                }
            case .engineSnapshot(let sample):
                output = sample.airPlay ? "AVPlayer · AirPlay" : "AVPlayer"
            default:
                output = nil
            }
        }

        /// Local to this session. Keep all identifying information out of diagnostic events.
        struct Media: Equatable, Sendable {
            let id: String
            let title: String
            let artist: String?

            init(id: String, title: String, artist: String? = nil) {
                self.id = id
                self.title = title
                self.artist = artist
            }

            init(_ song: DisplayableSong) {
                self.init(id: song.id, title: song.title, artist: song.artist)
            }
        }

        struct Issue: Identifiable, Sendable {
            let id: Int
            let date: Date
            let problem: Problem
            let media: Media?
            let source: SourceKind?
            let detail: LocalizedStringResource?
            let latestEvent: String
            var count: Int
            let isError: Bool

            /// Timing belongs to the most recent attempt, not to the grouping key.
            static func detail(for event: Event) -> LocalizedStringResource? {
                switch event {
                case .operationFailed(_, let failure) where failure.resume != nil:
                    guard let elapsed = failure.resume?.elapsed, elapsed >= 1, elapsed < Double(Int.max) else {
                        return "Playback stopped because the saved position couldn’t be confirmed."
                    }
                    let duration = Duration.seconds(elapsed.rounded()).formatted(.units(allowed: [.seconds], width: .abbreviated))
                    return "Playback stopped after \(duration) without confirming the saved position."
                case .audioSession(.interruptionBegan(routeDisconnected: false)):
                    return "Playback was interrupted by the system."
                case .operationFailed(_, let failure), .serverProbeCompleted(_, _, _, .some(let failure)):
                    switch failure.kind {
                    case .mediaUnavailable: return "This music is unavailable. Check your connection or downloads in Minidisc."
                    case .audioUnavailable: return "Audio output is unavailable."
                    case .decoding: return "The server returned an unexpected response."
                    case .subsonic: return "The server returned an API-level error."
                    case .http where failure.status == 429: return "Too many requests. Please wait before trying again."
                    case .http where failure.status == 401: return "Authentication failed."
                    case .timeout: return "The operation timed out. Please check your connection and try again."
                    default: return Self.networkDetail(failure.codes)
                    }
                case .engineFailure(let failure, _), .boundaryFailed(_, let failure):
                    return Self.networkDetail(failure)
                default: return nil
                }
            }

            private static func networkDetail(_ failure: AudioEngineFailure) -> LocalizedStringResource? {
                guard let url = failure.codes.first(where: { $0.domain == .url }) else { return nil }
                switch URLError.Code(rawValue: url.value) {
                case .timedOut: return "The operation timed out. Please check your connection and try again."
                case .cannotFindHost, .dnsLookupFailed: return "DNS resolution failed or local network access denied."
                case .cannotConnectToHost: return "The server is not accepting connections. Check the port and whether your server is running."
                default: return nil
                }
            }
        }

        /// Group by a readable diagnosis and a safe code, ignoring item IDs and retry numbers.
        struct Problem: Equatable, Sendable {
            let title: LocalizedStringResource
            let code: String?

            private init(_ title: LocalizedStringResource, _ code: String? = nil) {
                self.title = title
                self.code = code
            }

            init?(_ event: Event) {
                switch event {
                case .health(_, .clockStopped, _), .networkRecovery(.progressStalled):
                    self.init("Playback stalled")
                case .health(_, .startupNotProgressing, _), .preparation(_, .delayed, _):
                    self.init("Slow playback start")
                case .health(_, .queueHandoffDelayed, _):
                    self.init("Track change delayed")
                case .boundaryFailed(_, let failure):
                    self.init("Track change failed", failure.codes.first.map { String($0.value) })
                case .seekCompleted(_, let target, _, _, _):
                    if let position = Self.position(target) {
                        self.init("Couldn’t jump to \(position)")
                    } else {
                        self.init("Seek failed")
                    }
                case .engineFailure(let failure, _):
                    self.init(failure)
                case .engineSnapshot(let snapshot):
                    if snapshot.trigger == .stalled {
                        self.init("Playback stalled")
                    } else {
                        self.init(snapshot.itemFailure.codes.isEmpty ? snapshot.playerFailure : snapshot.itemFailure)
                    }
                case .playbackStateChanged(.error), .engineStateChanged(.error):
                    self.init("Playback failed")
                case .operationFailed(_, let failure):
                    self.init(failure)
                case .streamProbe(_, let result):
                    self.init("Stream check failed", result.status.map { "HTTP \($0)" })
                case .serverProbeCompleted(_, _, _, let failure):
                    guard let failure, failure.kind != .cancelled else { return nil }
                    self.init("Server check failed", failure.status.map { String($0) })
                case .networkRecovery(.sourceRefreshFailed), .networkRecovery(.retryBudgetExhausted):
                    self.init("Reconnection failed")
                case .audioSession(.interruptionBegan(let disconnected)):
                    self.init(disconnected ? "Audio output changed" : "Playback interrupted")
                case .audioSession:
                    self.init("Audio service unavailable")
                case .cache(.failed(let code)):
                    self.init("Cache write failed", String(code))
                case .application(.launchFailed(_, let code)):
                    self.init("App launch failed", String(code))
                default: return nil
                }
            }

            private init?(_ failure: AudioEngineFailure) {
                if let url = failure.codes.first(where: { $0.domain == .url }) {
                    switch URLError.Code(rawValue: url.value) {
                    case .cancelled: return nil
                    case .timedOut: self.init("Connection Timed Out")
                    case .notConnectedToInternet: self.init("Offline")
                    default: self.init("Network error", String(url.value))
                    }
                } else if failure.isMediaServicesReset {
                    self.init("Audio service unavailable")
                } else {
                    self.init("Playback failed", failure.codes.first.map { String($0.value) })
                }
            }

            private init?(_ failure: PlaybackDiagnosticFailure) {
                switch failure.kind {
                case .cancelled: return nil
                case .http: self.init("Server Error", failure.status.map { "HTTP \($0)" })
                case .subsonic: self.init("Server Error", failure.status.map { "Subsonic \($0)" })
                case .timeout: self.init("Connection Timed Out")
                case .offline: self.init("Offline")
                case .audioUnavailable: self.init("Audio service unavailable")
                case .seekFailed:
                    if let resume = failure.resume, let position = Self.position(resume.target) {
                        self.init("Couldn’t resume at \(position)")
                    } else {
                        self.init("Seek failed")
                    }
                case .redirectBlocked: self.init("Connection Blocked")
                case .configuration: self.init("Configuration Error")
                default: self.init(failure.codes)
                }
            }

            private static func position(_ seconds: TimeInterval) -> String? {
                guard seconds >= 0, seconds < Double(Int.max) else { return nil }
                return Duration.seconds(seconds.rounded()).formatted(.time(pattern: .minuteSecond))
            }
        }
    }
}
