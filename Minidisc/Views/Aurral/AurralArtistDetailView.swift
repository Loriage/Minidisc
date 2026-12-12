import SwiftUI

struct AurralArtistDetailView: View {
    let artist: AurralArtist
    let client: AurralClient
    let user: AurralUser
    var addToLibrary: ((_ monitor: Bool) async throws -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.appContainer) private var container
    @State private var albums: [AurralLibraryAlbum]?
    @State private var catalog: AurralArtistCatalog?
    @State private var availability = AurralLibraryAvailability()
    @State private var loadedTrackQueue = false
    @State private var loadedAlbumMatches = false
    @State private var playlists: [AurralBrowsePlaylist] = []
    @State private var catalogError: String?
    @State private var playlistsError: String?
    @State private var error: String?
    @State private var actionError: String?
    @State private var monitored: Bool?
    @State private var showsMonitoringProgress = false
    @State private var confirmingRemoval = false
    @State private var needsMusicBrainzID = false
    @State private var pending = false
    @State private var loadRevision = 0

    private var mbid: String? { artist.mbid.flatMap { UUID(uuidString: $0) == nil ? nil : $0 } }
    private var isMonitored: Bool? { monitored ?? artist.monitored }

    var body: some View {
        let discography = AurralArtistDiscography(catalog: catalog, library: albums ?? [])
        ScrollView {
            VStack(alignment: .leading, spacing: MinidiscSpacing.l) {
                ArtistDiscographyHeader(name: artist.artistName, monitored: isMonitored) {
                    AurralArtistArtwork(artist: artist, client: client, inLibrary: addToLibrary == nil)
                } details: {
                    if albums != nil {
                        monitoredReleaseCounts(discography)
                    }
                }
                .padding(.horizontal, MinidiscSpacing.l)
                if let addToLibrary {
                    if user.canRequestArtists {
                        Button {
                            Task {
                                guard !pending else { return }
                                pending = true
                                defer { pending = false }
                                do { try await addToLibrary(false) } catch { actionError = error.localizedDescription }
                            }
                        } label: { action(.init("Add to Aurral", table: "Aurral"), icon: "plus") }
                        .buttonStyle(.bordered).tint(.minidiscAccent).disabled(pending)
                        .padding(.horizontal, MinidiscSpacing.l)
                    }
                } else if let mbid, user.canChangeMonitoring || user.canRequestAlbums {
                    HStack(spacing: MinidiscSpacing.m) {
                        if user.canChangeMonitoring {
                            let active = isMonitored == true
                            Button {
                                Task { await setArtistMonitoring(!active, mbid: mbid) }
                            } label: {
                                action(active ? "Monitored" : .init("Monitoring", table: "Aurral"),
                                       icon: active ? "bookmark.fill" : "bookmark", showsProgress: showsMonitoringProgress)
                            }
                            .accessibilityAddTraits(active ? .isSelected : [])
                            .accessibilityValue(Text("Loading"), isEnabled: showsMonitoringProgress)
                            .disabled(pending || isMonitored == nil || showsMonitoringProgress)
                        }
                        if user.canRequestAlbums {
                            NavigationLink {
                                AurralMissingReleasesView(artist: artist, mbid: mbid, client: client) {
                                    notifyChange()
                                    await load()
                                }
                            } label: { action(.init("Request an album", table: "Aurral"), icon: "plus") }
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
                                     discography: discography, availability: availability, client: client,
                                     trackAvailabilityLoaded: loadedTrackQueue && loadedAlbumMatches,
                                     canRequestAlbums: user.canRequestAlbums, canMonitor: user.canChangeMonitoring,
                                     canAccessPlaylists: user.canAccessPlaylists, pending: pending) { source, monitoring in
                    Task { await toggle(source, monitoring: monitoring) }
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
            ToolbarItem(placement: .primaryAction) {
                Menu("More options", systemImage: "ellipsis") {
                    Button(isMonitored == true ? "Stop monitoring" : "Monitor",
                           systemImage: isMonitored == true ? "bookmark.fill" : "bookmark") {
                        Task { await toggleMonitoringFromMenu() }
                    }
                    .accessibilityIdentifier("aurral.artist-monitor")
                    .disabled(showsMonitoringProgress)
                    if addToLibrary == nil, user.canChangeMonitoring, let mbid {
                        NavigationLink {
                            AurralMonitoringView(mbid: mbid, client: client, onSave: didChangeMonitoring)
                        } label: {
                            Label { Text("Monitoring settings", tableName: "Aurral") } icon: { Image(systemName: "slider.horizontal.3") }
                        }
                    }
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
        .alert("Remove \(artist.artistName)?", isPresented: $confirmingRemoval) {
            Button("Remove", role: .destructive) { Task { await remove() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Aurral will keep the music files.", tableName: "Aurral") }
        .alert(Text("MusicBrainz ID required", tableName: "Aurral"), isPresented: $needsMusicBrainzID) {
            Button { openURL(client.baseURL.appending(path: "library/artist").appending(component: artist.id)) } label: {
                Text("Open in Aurral", tableName: "Aurral")
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Link this artist to MusicBrainz in your Aurral library to enable monitoring.", tableName: "Aurral")
        }
        .alert("Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK") {}
        } message: { Text(verbatim: actionError ?? "") }
        .task(id: artist.id) { await refresh() }
        .refreshable { await refresh() }
    }

    private func monitoredReleaseCounts(_ discography: AurralArtistDiscography) -> some View {
        ForEach(AurralReleaseGroup.Category.allCases, id: \.self) { category in
            if let releases = discography.sections[category] {
                let count = availability.monitoredCount(for: releases)
                if count > 0 {
                    switch category {
                    case .albums: Text("\(count) monitored albums", tableName: "Aurral")
                    case .singles: Text("\(count) monitored singles/EPs", tableName: "Aurral")
                    case .compilations: Text("\(count) monitored compilations", tableName: "Aurral")
                    }
                }
            }
        }
    }

    private func action(_ title: LocalizedStringResource, icon: String, showsProgress: Bool = false) -> some View {
        Label { Text(title) } icon: {
            Image(systemName: icon)
                .opacity(showsProgress ? 0 : 1)
                .overlay {
                    if showsProgress {
                        ProgressView().controlSize(.small).tint(.secondary)
                    }
                }
        }
        .frame(maxWidth: .infinity).padding(.vertical, MinidiscSpacing.s)
    }

    private func refresh() async {
        async let owned: Void = load()
        async let details: Void = loadCatalog()
        async let featuring: Void = loadPlaylists()
        async let status: Void = loadArtistMonitoring()
        async let tracks: Void = loadAvailableTracks()
        _ = await (owned, details, featuring, status, tracks)
    }

    private func loadAvailableTracks() async {
        defer { if !Task.isCancelled { loadedTrackQueue = true } }
        let id = mbid ?? artist.id
        guard let tracks = try? await client.availableTracks(forArtist: id), !Task.isCancelled else { return }
        availability.updateTracks(tracks)
    }

    private func loadCatalog() async {
        defer { if !Task.isCancelled { loadedAlbumMatches = true } }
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
        if let catalog, !Task.isCancelled {
            let ids = (catalog.releases + catalog.appearances).map(\.id) + catalog.topTracks.compactMap(\.albumMbid)
            await availability.loadAlbums(ids, client: client)
        }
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
            let fetched = try await client.discographyAlbums(for: artist)
            guard !Task.isCancelled, current == loadRevision else { return }
            albums = fetched.sorted {
                if $0.releaseDate != $1.releaseDate { return ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
                return $0.albumName.localizedStandardCompare($1.albumName) == .orderedAscending
            }
            error = nil
        } catch { if !Task.isCancelled, current == loadRevision { self.error = error.localizedDescription } }
    }

    private func loadArtistMonitoring() async {
        guard addToLibrary == nil, user.canChangeMonitoring, let mbid, !pending, !showsMonitoringProgress else { return }
        let needsInitialStatus = isMonitored == nil
        if needsInitialStatus { showsMonitoringProgress = true }
        defer { if needsInitialStatus { showsMonitoringProgress = false } }
        let previous = monitored
        do {
            let state = try await client.monitoring(mbid: mbid)
            guard !Task.isCancelled, !pending, monitored == previous else { return }
            monitored = state.monitored
        } catch {
            if isMonitored == nil, !Task.isCancelled { actionError = error.localizedDescription }
        }
    }

    private func toggleMonitoringFromMenu() async {
        guard !pending, !showsMonitoringProgress else { return }
        guard user.canChangeMonitoring, addToLibrary == nil || user.canRequestArtists else {
            actionError = String(localized: "Your Aurral account does not have permission to monitor this artist.", table: "Aurral")
            return
        }
        guard let mbid else {
            needsMusicBrainzID = true
            return
        }
        if let addToLibrary {
            pending = true
            defer { pending = false }
            do { try await addToLibrary(true) } catch { actionError = error.localizedDescription }
        } else {
            await setArtistMonitoring(isMonitored != true, mbid: mbid)
        }
    }

    private func setArtistMonitoring(_ enabled: Bool, mbid: String) async {
        guard !pending, !showsMonitoringProgress else { return }
        pending = true
        showsMonitoringProgress = true
        defer {
            pending = false
            showsMonitoringProgress = false
        }
        do {
            try await client.setArtistMonitoring(enabled, mbid: mbid)
            didChangeMonitoring(enabled)
        } catch { actionError = error.localizedDescription }
    }

    private func didChangeMonitoring(_ enabled: Bool) {
        monitored = enabled
        notifyChange()
        Task { await load() }
    }

    private func toggle(_ source: AurralAlbumSource, monitoring: AurralLibraryAvailability.Monitoring?) async {
        guard user.canChangeMonitoring, !pending else { return }
        pending = true
        defer { pending = false }
        do {
            let enabled = monitoring?.monitored != true
            let id: String
            if let monitoring {
                id = monitoring.libraryID
                try await client.setAlbumMonitoring(enabled, id: id)
            } else {
                guard user.canRequestAlbums else { return }
                id = try await client.monitorCatalogAlbum(source)
            }
            loadRevision += 1
            if let index = albums?.firstIndex(where: { $0.id == id }) { albums?[index].monitored = enabled }
            availability.didSetMonitoring(enabled, libraryID: id, releaseID: source.releaseID)
            notifyChange()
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
