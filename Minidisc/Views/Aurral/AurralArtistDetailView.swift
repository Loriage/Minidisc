import SwiftUI

struct AurralArtistDetailView: View {
    let artist: AurralArtist
    let client: AurralClient
    let user: AurralUser
    var addToLibrary: (() async throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appContainer) private var container
    @State private var albums: [AurralLibraryAlbum]?
    @State private var catalog: AurralArtistCatalog?
    @State private var playlists: [AurralArtistPlaylist] = []
    @State private var catalogError: String?
    @State private var playlistsError: String?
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
                                        albumCount: catalog?.releases(in: .albums).count ?? (mbid == nil ? artist.statistics?.albumCount ?? albums?.count : nil)) {
                    AurralArtistArtwork(artist: artist, client: client)
                }
                .padding(.horizontal, MinidiscSpacing.l)
                if let addToLibrary {
                    if user.canRequestArtists {
                        Button {
                            Task {
                                guard !pending else { return }
                                pending = true
                                defer { pending = false }
                                do { try await addToLibrary() } catch { actionError = error.localizedDescription }
                            }
                        } label: { Label { Text("Add to Aurral", tableName: "Aurral") } icon: { Image(systemName: "plus") } }
                        .buttonStyle(.bordered).tint(.minidiscAccent).disabled(pending)
                        .padding(.horizontal, MinidiscSpacing.l)
                    }
                } else if let mbid, user.canChangeMonitoring || user.canRequestAlbums {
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
                    .padding(.horizontal, MinidiscSpacing.l)
                }
                if let message = catalogError ?? error ?? playlistsError {
                    VStack(alignment: .leading) {
                        Text(verbatim: message).font(.minidiscCaption).foregroundStyle(.secondary)
                        Button("Retry") { Task { await refresh() } }
                    }.padding(.horizontal, MinidiscSpacing.l)
                }
                if mbid != nil, catalog == nil && catalogError == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                AurralArtistSections(name: artist.artistName, catalog: catalog, playlists: playlists,
                                     library: albums ?? [], client: client, canRequestAlbums: user.canRequestAlbums, canMonitor: user.canChangeMonitoring,
                                     pending: pending) { album in
                    Task { await toggle(album.id, to: album.monitored != true) }
                }
                if albums?.isEmpty == true && (mbid == nil || catalog?.isEmpty == true) && playlists.isEmpty && playlistsError == nil {
                    ContentUnavailableView("No results", systemImage: "music.mic")
                }
            }
            .padding(.vertical, MinidiscSpacing.l)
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
                        if addToLibrary == nil && user.canDeleteArtist {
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
        .task(id: artist.id) { await refresh() }
        .refreshable { await refresh() }
    }

    private func action(_ title: LocalizedStringKey, icon: String) -> some View {
        Label { Text(title, tableName: "Aurral") } icon: { Image(systemName: icon) }
            .frame(maxWidth: .infinity).padding(.vertical, MinidiscSpacing.s)
    }

    private func refresh() async {
        async let owned: Void = load()
        async let details: Void = loadCatalog()
        async let featuring: Void = loadPlaylists()
        _ = await (owned, details, featuring)
    }

    private func loadCatalog() async {
        guard let mbid else { return }
        do {
            let result = try await client.artistCatalog(mbid: mbid, name: artist.artistName)
            try Task.checkCancellation()
            catalog = result
            catalogError = nil
            if result.topTracks.isEmpty {
                let tracks = try await client.popularTracks(mbid: mbid, name: artist.artistName)
                try Task.checkCancellation()
                catalog?.topTracks = tracks
            }
            if result.similar.isEmpty {
                let artists = try await client.relatedArtists(mbid: mbid, name: artist.artistName)
                try Task.checkCancellation()
                catalog?.similar = artists
            }
        } catch { if !Task.isCancelled { catalogError = error.localizedDescription } }
    }

    private func loadPlaylists() async {
        guard let mbid else { return }
        do {
            let result = try await client.artistPlaylists(mbid: mbid, name: artist.artistName)
            try Task.checkCancellation()
            playlists = result
            playlistsError = nil
        } catch { if !Task.isCancelled { playlistsError = error.localizedDescription } }
    }

    private func load() async {
        guard addToLibrary == nil else { albums = []; return }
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
