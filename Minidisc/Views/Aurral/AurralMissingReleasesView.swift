import SwiftUI

struct AurralMissingReleasesView: View {
    let artist: AurralArtist
    let mbid: String
    let client: AurralClient
    let onRequest: () async -> Void
    @Environment(\.appContainer) private var container
    @State private var releases: [AurralReleaseGroup]?
    @State private var selected: AurralReleaseGroup?
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        List {
            if let error {
                Text(verbatim: error).foregroundStyle(.secondary)
                if releases == nil { Button("Retry") { Task { await load() } } }
            }
            if let releases {
                if releases.isEmpty {
                    ContentUnavailableView { Label { Text("No missing releases", tableName: "Aurral") } icon: { Image(systemName: "opticaldisc") } }
                }
                ForEach(releases) { release in
                    Button { selected = release } label: {
                        HStack {
                            CoverCardMetadata(title: release.title, subtitle: release.date.map { String($0.prefix(4)) })
                            Image(systemName: "plus.circle").foregroundStyle(Color.minidiscAccent)
                        }
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            } else if error == nil { ProgressView() }
        }
        .navigationTitle(Text("Request an album", tableName: "Aurral"))
        .navigationBarTitleDisplayModeInline()
        .disabled(sending)
        .task { await load() }
        .alert(Text(AurralReleaseGroup.requestTitle(for: selected?.type)), isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { release in
            Button("Cancel", role: .cancel) {}
            Button { Task { await submit(release) } } label: { Text("Request", tableName: "Aurral") }
        } message: { release in Text(verbatim: release.title) }
    }

    private func load() async {
        do {
            releases = try await client.missingReleases(mbid: mbid, artistID: artist.id)
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func submit(_ release: AurralReleaseGroup) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        do {
            try await client.requestAlbum(id: release.id, title: release.title, artistMbid: mbid, artistName: artist.artistName)
            releases?.removeAll { $0.id == release.id }
            error = nil
            container?.toastService.showSuccess(String(localized: "Request sent", table: "Aurral"))
            await onRequest()
        } catch { self.error = error.localizedDescription }
    }
}
