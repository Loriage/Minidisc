import SwiftUI

struct AurralBrowsePlaylistView: View {
    let playlist: AurralBrowsePlaylist
    let client: AurralClient
    let canSave: Bool

    @State private var detail: AurralBrowsePlaylistDetail?
    @State private var loadError: String?
    @State private var saveError: String?
    @State private var saving = false
    @State private var added = false

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MinidiscSpacing.l) {
                HStack(alignment: .top, spacing: MinidiscSpacing.m) {
                    AurralCatalogArtwork(source: playlist.artworkUrl, symbol: "music.note.list", client: client)
                        .frame(width: 120, height: 120)
                        .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
                    VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                        Text(verbatim: playlist.name).font(.minidiscDetailTitle)
                        if let subtitle = playlist.subtitle {
                            Text(verbatim: subtitle).font(.minidiscCaption).foregroundStyle(.secondary)
                        }
                        if detail?.libraryPlaylistId != nil || added {
                            Label { Text("Already in library", tableName: "Aurral") } icon: { Image(systemName: "checkmark.circle") }
                                .font(.minidiscCaption).foregroundStyle(.secondary)
                        }
                    }
                }
                if let detail {
                    if let description = detail.description, !description.isEmpty {
                        Text(verbatim: description).foregroundStyle(.secondary)
                    }
                    if canSave, detail.libraryPlaylistId == nil, !added {
                        Button {
                            Task { await save() }
                        } label: {
                            HStack {
                                if saving { ProgressView() } else { Image(systemName: "plus") }
                                Text("Add to Aurral library", tableName: "Aurral")
                            }
                            .frame(maxWidth: .infinity).padding(.vertical, MinidiscSpacing.s)
                        }
                        .buttonStyle(.bordered).tint(.minidiscAccent).disabled(saving)
                    }
                    Text("Tracks").font(.minidiscShelfTitle)
                    if detail.tracks.isEmpty {
                        Text("No tracks.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(detail.tracks.enumerated()), id: \.offset) { index, track in
                        HStack(spacing: MinidiscSpacing.m) {
                            Text(verbatim: "\(index + 1)").monospacedDigit().foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                                Text(verbatim: track.trackName).font(.minidiscCellTitle)
                                Text(verbatim: track.artistName).font(.minidiscCaption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if let duration = track.durationMs, duration > 0 {
                                Text(Duration.milliseconds(duration).formatted(.time(pattern: .minuteSecond)))
                                    .font(.minidiscCaption).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        if index < detail.tracks.count - 1 { Divider() }
                    }
                } else if let loadError {
                    Text(verbatim: loadError).foregroundStyle(.secondary)
                    Button("Retry") { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(MinidiscSpacing.l)
        }
        .navigationTitle(Text(verbatim: playlist.name))
        .navigationBarTitleDisplayModeInline()
        .task { await load() }
        .alert("Error", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") {}
        } message: { Text(verbatim: saveError ?? "") }
    }

    private func load() async {
        loadError = nil
        do { detail = try await client.browsePlaylist(playlist) }
        catch { if !UserFacingError.isCancellation(error) { loadError = error.localizedDescription } }
    }

    private func save() async {
        guard !saving, !added else { return }
        saving = true
        defer { saving = false }
        do {
            try await client.saveBrowsePlaylist(playlist)
            added = true
        } catch { if !UserFacingError.isCancellation(error) { saveError = error.localizedDescription } }
    }
}
