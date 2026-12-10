import SwiftUI

struct AurralArtistDetailView: View {
    let artist: AurralArtist
    let client: AurralClient
    let user: AurralUser
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appContainer) private var container
    @State private var albums: [AurralLibraryAlbum]?
    @State private var error: String?
    @State private var actionError: String?
    @State private var monitored: Bool?
    @State private var confirmingRemoval = false
    @State private var pending = false
    @State private var loadRevision = 0

    private var mbid: String? { artist.mbid.flatMap { UUID(uuidString: $0) == nil ? nil : $0 } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MinidiscSpacing.l) {
                ArtistDiscographyHeader(name: artist.artistName, monitored: monitored ?? artist.monitored,
                                        albumCount: artist.statistics?.albumCount ?? albums?.count) {
                    AurralArtistArtwork(artist: artist, client: client)
                }
                if let mbid, user.canChangeMonitoring || user.canRequestAlbums {
                    HStack(spacing: MinidiscSpacing.m) {
                        if user.canChangeMonitoring {
                            NavigationLink {
                                AurralMonitoringView(mbid: mbid, client: client) { value in
                                    monitored = value
                                    notifyChange()
                                    Task { await load() }
                                }
                            } label: { action("Monitoring", icon: "bookmark") }
                        }
                        if user.canRequestAlbums {
                            NavigationLink {
                                AurralMissingReleasesView(artist: artist, mbid: mbid, client: client) {
                                    notifyChange()
                                    await load()
                                }
                            } label: { action("Request an album", icon: "plus") }
                        }
                    }
                    .buttonStyle(.bordered)
                    .tint(.minidiscAccent)
                }
                VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                    Text("Albums").font(.minidiscShelfTitle)
                    if let error {
                        Text(verbatim: error).font(.minidiscCaption).foregroundStyle(.orange)
                        Button("Retry") { Task { await load() } }
                    } else if let albums {
                        if albums.isEmpty {
                            Text("No albums.").font(.minidiscCaption).foregroundStyle(.secondary)
                        }
                        LazyVStack(spacing: 0) {
                            ForEach(albums) { album in
                                albumRow(album)
                                if album.id != albums.last?.id { Divider() }
                            }
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity)
                    }
                }
            }
            .padding(MinidiscSpacing.l)
        }
        .navigationTitle(Text(verbatim: artist.artistName))
        .navigationBarTitleDisplayModeInline()
        .toolbar {
            if user.canDeleteArtist || mbid != nil {
                ToolbarItem(placement: .primaryAction) {
                    Menu("More options", systemImage: "ellipsis") {
                        if let mbid, let url = URL(string: "https://musicbrainz.org/artist/" + mbid) {
                            Link(destination: url) { Label("Open in MusicBrainz", systemImage: "arrow.up.right.square") }
                        }
                        if user.canDeleteArtist {
                            Button(role: .destructive) { confirmingRemoval = true } label: {
                                Label { Text("Remove from Aurral", tableName: "Aurral") } icon: { Image(systemName: "trash") }
                            }
                        }
                    }.tint(.primary).disabled(pending)
                }
            }
        }
        .alert("Remove \(artist.artistName)?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) { Task { await remove() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Aurral will keep the music files.", tableName: "Aurral") }
        .alert("Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK") {}
        } message: { Text(verbatim: actionError ?? "") }
        .task { await load() }
        .refreshable { await load() }
    }

    private func action(_ title: LocalizedStringKey, icon: String) -> some View {
        Label { Text(title, tableName: "Aurral") } icon: { Image(systemName: icon) }
            .frame(maxWidth: .infinity).padding(.vertical, MinidiscSpacing.s)
    }

    private func albumRow(_ album: AurralLibraryAlbum) -> some View {
        HStack(spacing: MinidiscSpacing.m) {
            DiscographyAlbumLabel(title: album.albumName, year: album.releaseDate.map { String($0.prefix(4)) },
                                  trackProgress: album.trackProgress) {
                AurralAlbumArtwork(albumID: album.id, client: client)
            }
            if user.canChangeMonitoring, let value = album.monitored {
                Button { Task { await toggle(album.id, to: !value) } } label: {
                    Image(systemName: value ? "bookmark.fill" : "bookmark")
                        .font(.title3).foregroundStyle(value ? Color.minidiscAccent : .secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(value ? "Stop monitoring" : "Monitor")
                .accessibilityHint(Text(verbatim: album.albumName))
                .disabled(pending)
            }
        }.padding(.vertical, MinidiscSpacing.s)
    }

    private func load() async {
        loadRevision += 1
        let current = loadRevision
        do {
            let fetched = try await client.albums(for: artist.id)
            guard !Task.isCancelled, current == loadRevision else { return }
            albums = fetched.sorted {
                if $0.releaseDate != $1.releaseDate { return ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
                return $0.albumName.localizedStandardCompare($1.albumName) == .orderedAscending
            }
            error = nil
        } catch { if !Task.isCancelled, current == loadRevision { self.error = error.localizedDescription } }
    }

    private func toggle(_ id: String, to value: Bool) async {
        guard !pending else { return }
        pending = true
        defer { pending = false }
        do {
            try await client.setAlbumMonitoring(value, id: id)
            loadRevision += 1
            if let index = albums?.firstIndex(where: { $0.id == id }) { albums?[index].monitored = value }
        } catch { actionError = error.localizedDescription }
    }

    private func remove() async {
        guard !pending else { return }
        pending = true
        defer { pending = false }
        do {
            let removal = try await client.deleteArtist(artist)
            if removal.remains == true {
                container?.toastService.show(String(localized: "The files were kept and the artist is still in the Aurral library.", table: "Aurral"))
            }
            notifyChange()
            dismiss()
        } catch { actionError = error.localizedDescription }
    }

    private func notifyChange() {
        NotificationCenter.default.post(name: .aurralLibraryDidChange, object: client)
    }
}
