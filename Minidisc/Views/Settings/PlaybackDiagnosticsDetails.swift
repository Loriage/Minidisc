import SwiftSonic
import SwiftUI

/// These details are for the on-device UI only. Never put them into the diagnostic timeline.
struct PlaybackDiagnosticsDetails: View {
    let container: AppContainer
    let preview: PlaybackDiagnostics.Preview

    private var player: PlayerState { container.playerState }

    var body: some View {
        if let station = player.currentRadio {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(station.name).font(.headline)
                        Text("Live Radio").foregroundStyle(.secondary).font(.subheadline)
                    }
                } icon: {
                    Image(systemName: "radio")
                }
            }
        } else if let track = player.currentTrack {
            Section {
                TrackDetails(track: track, container: container, preview: preview)
                    .id(track.id)
            }
        }
    }

    private struct TrackDetails: View {
        let track: DisplayableSong
        let container: AppContainer
        let preview: PlaybackDiagnostics.Preview
        @State private var expanded = false
        @State private var song: Song?
        @State private var loading = false

        var body: some View {
            DisclosureGroup(isExpanded: $expanded) {
                if let source = preview.source {
                    LabeledContent("Source") { Text(source.label) }
                }
                if preview.source == .remoteStream, let request = preview.request,
                   let quality = PlaybackDiagnosticsDetails.requestedQuality(request) {
                    LabeledContent("Requested quality", value: quality)
                }
                let player = container.playerState
                if player.queue.indices.contains(player.currentIndex), player.queue[player.currentIndex].id == track.id {
                    LabeledContent("Queue", value: "\(player.currentIndex + 1) / \(player.queue.count)")
                }
                if let genre = track.genre ?? song?.genre, !genre.isEmpty {
                    LabeledContent("Genre", value: genre)
                }
                if let year = song?.year, year > 0 {
                    LabeledContent("Year", value: String(year))
                }
                if let number = track.discNumber ?? song?.discNumber, number > 0 {
                    LabeledContent("Disc", value: String(number))
                }
                if let number = track.trackNumber ?? song?.track, number > 0 {
                    LabeledContent("Track", value: String(number))
                }
                if let gain = track.replayGainTrackGain, gain.isFinite {
                    LabeledContent("ReplayGain", value: "\(gain.formatted(.number.precision(.fractionLength(2)))) dB")
                }
                if loading {
                    ProgressView()
                } else if let song {
                    fileDetails(song)
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title).font(.headline)
                    if let artist = track.artist, !artist.isEmpty { Text(artist) }
                    if let album = track.albumName, !album.isEmpty { Text(album).foregroundStyle(.secondary) }
                    TimelineLabel(player: container.playerState, track: track)
                }
                .font(.subheadline)
                .padding(.vertical, 3)
            }
            .task(id: expanded && track.usesSubsonicID ? container.diagnosticsVersion : nil) {
                song = nil
                loading = false
                guard expanded, track.usesSubsonicID, let version = container.diagnosticsVersion else { return }
                loading = true
                let client = await container.diagnosticsClient(for: version)
                let result = try? await client?.getSong(id: track.id)
                guard !Task.isCancelled, container.diagnosticsVersion == version else { return }
                if result?.id == track.id { song = result }
                loading = false
            }
        }

        @ViewBuilder private func fileDetails(_ song: Song) -> some View {
            if track.audioFormat == nil, let suffix = song.suffix {
                LabeledContent("Format", value: suffix.uppercased())
            }
            if let rate = song.bitRate, rate > 0 {
                LabeledContent("Bitrate", value: "\(rate) kbps")
            }
            if let rate = song.samplingRate, rate > 0 {
                LabeledContent("Sample rate", value: "\(rate.formatted()) Hz")
            }
            if let depth = song.bitDepth, depth > 0 {
                LabeledContent("Bit depth", value: "\(depth) bit")
            }
            if let count = song.channelCount, count > 0 {
                LabeledContent("Channels", value: String(count))
            }
            if let size = song.size, size > 0 {
                LabeledContent("File size", value: Int64(size).formatted(.byteCount(style: .file)))
            }
        }
    }

    /// Keep position updates local to this label.
    private struct TimelineLabel: View {
        let player: PlayerState
        let track: DisplayableSong

        var body: some View {
            let duration = player.duration > 0 ? player.duration : track.duration
            let times = [PlaybackDiagnosticsDetails.time(player.position), duration > 0 ? PlaybackDiagnosticsDetails.time(duration) : nil]
                .compactMap { $0 }.joined(separator: " / ")
            Text(verbatim: [track.audioFormat?.uppercased(), times].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    static func time(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return nil }
        return Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }

    static func requestedQuality(_ request: PlaybackRequestDiagnostics) -> String? {
        guard request.transport == .http || request.transport == .https else { return nil }
        let format: String? = switch request.requestedFormat {
        case .raw: String(localized: "Original")
        case .serverDefault: String(localized: "Server default")
        case .other: nil
        default: request.requestedFormat.rawValue.uppercased()
        }
        guard let rate = request.maxBitRate, rate > 0 else { return format }
        return [format, "\(rate) kbps"].compactMap { $0 }.joined(separator: " · ")
    }
}

extension PlaybackDiagnostics.SourceKind {
    var label: LocalizedStringResource {
        switch self {
        case .localFile: "Local Files"
        case .download: "Downloaded"
        case .cache: "Stream cache"
        case .seekBuffer: "Seek buffer"
        case .remoteStream: "Streaming"
        case .liveStream: "Live Radio"
        }
    }
}

struct PlaybackDiagnosticsServer: View {
    let container: AppContainer
    @State private var expanded = false
    @State private var capabilities: ServerCapabilities?
    @State private var loading = false

    var body: some View {
        let player = container.playerState
        let state = container.serverState
        if let station = player.currentRadio {
            if let origin = Self.origin(station.streamUrl) {
                LabeledContent("Server", value: origin)
            }
        } else if let file = player.currentTrack?.aurralFile {
            if let client = container.aurralSettings.client(for: state.activeConnectionVersion),
               client.playbackScope == file.scope, let origin = Self.origin(client.baseURL.absoluteString) {
                LabeledContent("Aurral", value: origin)
            }
        } else if player.currentTrack?.isLocalFile != true, let server = state.activeServer {
            DisclosureGroup(isExpanded: $expanded) {
                if let origin = Self.origin(server.baseURL) {
                    LabeledContent("Server URL", value: origin)
                }
                if loading {
                    ProgressView()
                } else {
                    let version = [capabilities?.serverType, capabilities?.serverVersion ?? server.serverVersion]
                        .compactMap { $0 }.joined(separator: " ")
                    if !version.isEmpty {
                        LabeledContent("Version", value: version)
                    }
                    if let capabilities, !capabilities.apiVersion.isEmpty {
                        LabeledContent(capabilities.isOpenSubsonic ? "OpenSubsonic" : "Subsonic", value: capabilities.apiVersion)
                    } else if container.diagnosticsVersion != nil {
                        LabeledContent("API") { Text("Unavailable") }
                    }
                }
            } label: {
                LabeledContent("Server", value: Self.serverName(server))
            }
            .task(id: expanded ? container.diagnosticsVersion : nil) {
                capabilities = nil
                loading = false
                guard expanded, let version = container.diagnosticsVersion else { return }
                loading = true
                let client = await container.diagnosticsClient(for: version)
                let result = try? await client?.loadCapabilities()
                guard !Task.isCancelled, container.diagnosticsVersion == version else { return }
                capabilities = result
                loading = false
            }
        }
    }

    static func serverName(_ server: ServerSnapshot) -> String {
        let name = server.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.rangeOfCharacter(from: CharacterSet(charactersIn: "/@?#")) == nil else {
            return origin(server.baseURL) ?? "Subsonic"
        }
        return name
    }

    static func origin(_ address: String) -> String? {
        guard let url = URLComponents(string: address),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.percentEncodedHost, !host.isEmpty else { return nil }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
    }
}

private extension AppContainer {
    var diagnosticsVersion: ServerConnection.Version? {
        guard serverState.isOnline, let version = serverState.activeConnectionVersion,
              serverState.activeServer?.id == version.serverID else { return nil }
        return version
    }

    func diagnosticsClient(for version: ServerConnection.Version) async -> SwiftSonicClient? {
        guard let connection = try? await serverService.activeConnection(),
              connection.version == version, diagnosticsVersion == version, !Task.isCancelled else { return nil }
        return connection.makeSwiftSonicClient(requestTimeout: 5, retryPolicy: .none)
    }
}
