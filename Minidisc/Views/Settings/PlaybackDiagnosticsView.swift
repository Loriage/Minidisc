import SwiftSonic
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PlaybackDiagnosticsView: View {
    @Environment(\.appContainer) private var container
    @State private var preview: PlaybackDiagnostics.Preview?
    @State private var showReport = false
    @State private var reportRevision = 0

    var body: some View {
        VStack(spacing: 0) {
            Picker("Playback Diagnostics", selection: $showReport) {
                Text("Summary").tag(false)
                Text("Text Report").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            if showReport, let container {
                PlaybackDiagnosticsReport(export: DiagnosticsExport(container: container))
                    .id(reportRevision)
            } else {
                summary
                    .refreshable { refresh() }
                    .onAppear(perform: refresh)
                    .onChange(of: container?.playerState.currentTrack?.id) { refresh() }
                    .onChange(of: container?.playerState.currentRadio?.id) { refresh() }
                    .onChange(of: container?.playerState.playbackState) { refresh() }
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("Playback Diagnostics")
        .navigationBarTitleDisplayModeInline()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    if showReport { reportRevision += 1 } else { refresh() }
                }
            }
        }
    }

    private var summary: some View {
        Form {
            if let container, let preview {
                PlaybackDiagnosticsDetails(container: container, preview: preview)

                Section {
                    LabeledContent("Status") {
                        Text(playbackStatus(container.playerState))
                    }
                    if let output = preview.output {
                        LabeledContent("Audio output", value: output)
                    }
                    LabeledContent("Network") {
                        networkLabel(.init(container.serverState.networkPathEvent))
                    }
                    PlaybackDiagnosticsServer(container: container)
                }

                Section("Recent issues") {
                    if preview.issues.isEmpty {
                        Label("No issues this session.", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(preview.issues) { issue in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 6) {
                                if let detail = issue.detail {
                                    Text(detail)
                                        .font(.subheadline)
                                }
                                Text("Latest event")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Text(verbatim: issue.latestEvent)
                                    .font(.caption.monospaced())
                                    .textSelection(.enabled)
                            }
                        } label: {
                            issueRow(issue)
                        }
                    }
                }

                Section {
                    ShareLink(item: DiagnosticsExport(container: container),
                              preview: SharePreview("Playback Diagnostics")) {
                        Label("Share Diagnostics", systemImage: "square.and.arrow.up")
                    }
                } footer: {
                    Text("The detailed report excludes song metadata, credentials, and full URLs.")
                }
            }
        }
        .formStyle(.grouped)
    }

    private func refresh() {
        preview = container?.playbackDiagnostics.preview()
    }

    private func playbackStatus(_ state: PlayerState) -> LocalizedStringResource {
        if !state.isPlaybackAvailable { return "Reconnect to resume" }
        switch state.waitingReason {
        case .reconnecting: return "Reconnecting…"
        case .buffering: return "Buffering"
        case .loading: return "Loading"
        case nil: break
        }
        return switch state.playbackState {
        case .idle: "Stopped"
        case .loading: "Loading"
        case .playing: "Playing"
        case .paused: "Paused"
        case .error: "Playback failed"
        }
    }

    private func networkLabel(_ path: PlaybackDiagnostics.NetworkPath) -> Text {
        if !path.isOnline { return Text("Offline") }
        if path.interfaces.contains(.wifi) { return Text(verbatim: "Wi-Fi") }
        if path.interfaces.contains(.cellular) { return Text("Cellular") }
        if path.interfaces.contains(.wiredEthernet) { return Text(verbatim: "Ethernet") }
        return Text("Online")
    }

    private func issueRow(_ issue: PlaybackDiagnostics.Preview.Issue) -> some View {
        Label {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(issue.problem.title)
                    if let media = issue.media {
                        Text(verbatim: [media.title, media.artist].compactMap { $0 }.joined(separator: " · "))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 6) {
                        Text(issue.date, format: .dateTime.hour().minute().second())
                        if let source = issue.source {
                            Text(verbatim: "·")
                            Text(source.label)
                        }
                        if let code = issue.problem.code { Text(verbatim: "· \(code)") }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                if issue.count > 1 {
                    Spacer()
                    Text(verbatim: "×\(issue.count)")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } icon: {
            Image(systemName: issue.isError ? "exclamationmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(issue.isError ? Color.red : Color.orange)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Reading the timeline and previous launches can involve several MiB of disk I/O.
nonisolated struct DiagnosticsExport: Transferable {
    let container: AppContainer

    @concurrent func text() async throws -> String {
        let context = await container.playbackDiagnosticsContext
        try Task.checkCancellation()
        return container.playbackDiagnostics.makeReport(context: context)
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .utf8PlainText) { item in
            Data((try await item.text()).utf8)
        }
    }
}
