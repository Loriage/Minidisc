import AudioStreaming
import Foundation

/// AudioStreaming does not expose AVPlayer access logs or buffered ranges. Report only
/// observed transport values, without inventing those measurements or including source URLs.
nonisolated struct StreamingEngineDiagnosticSnapshot: Sendable, Equatable {
    let token: AudioEnginePlaybackToken
    let state: AudioEngineState
    let position: Double
    let duration: Double
    let renderedFrames: Int
    let intended: Bool
    let seeking: Bool
    let queued: Bool
    let overlapping: Bool
    let route: AudioPlaybackRoute
    let outputMode: AudioPlayerOutputMode

    var description: String {
        "engine=AudioStreaming version=26.12.1 item=\(token.rawValue) state=\(state) position=\(position) duration=\(duration) rendered-frames=\(renderedFrames) intent-play=\(intended) seeking=\(seeking) queued=\(queued) overlap=\(overlapping) airplay=\(route == .airPlay) route=\(route) output=\(outputMode) pcm-hz=44100"
    }
}
