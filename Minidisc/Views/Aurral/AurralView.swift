import SwiftUI

struct AurralView: View {
    let client: AurralClient
    @Environment(\.appContainer) private var container
    @AppStorage("minidisc.aurralLibraryGrid") private var grid = true
    @AppStorage("minidisc.aurralArtistSort") private var sort: ArtistSort = .name
    @State private var artists: [AurralArtist]?
    @State private var user: AurralUser?
    @State private var error: String?
    @State private var searching = false
    @State private var revision = 0

    private var online: Bool { container?.serverState.isOnline != false }
    private var sortedArtists: [AurralArtist] {
        (artists ?? []).sorted {
            if sort == .albumCount {
                let left = $0.statistics?.albumCount ?? 0, right = $1.statistics?.albumCount ?? 0
                if left != right { return left > right }
            }
            return $0.artistName.localizedStandardCompare($1.artistName) == .orderedAscending
        }
    }

    var body: some View {
        Group {
            if let artists, !artists.isEmpty {
                ScrollView {
                    if grid {
                        LazyVGrid(columns: AurralArtwork.columns, spacing: MinidiscSpacing.l) {
                            artistLinks
                        }
                    } else {
                        LazyVStack(alignment: .leading, spacing: MinidiscSpacing.s) { artistLinks }
                    }
                }
                .contentMargins(.horizontal, MinidiscSpacing.l, for: .scrollContent)
                .disabled(!online)
                .safeAreaInset(edge: .top, spacing: 0) {
                    if !online { Label("You're Offline", systemImage: "wifi.slash") }
                    else if let error { Text(verbatim: error).foregroundStyle(.secondary) }
                }
            } else if !online {
                ContentUnavailableView("You're Offline", systemImage: "wifi.slash")
            } else if let error {
                EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                               action: .init(label: "Retry") { Task { await reload() } })
            } else if artists == nil {
                LoadingStateView()
            } else {
                EmptyStateView(systemImage: "music.mic", title: "No Artists Yet")
            }
        }
        .navigationTitle("Aurral")
        .toolbar {
            if artists?.isEmpty == false {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button(grid ? "List view" : "Grid view", systemImage: grid ? "list.bullet" : "square.grid.2x2") { grid.toggle() }
                    Menu {
                        Picker("Sort By", selection: $sort) {
                            ForEach(ArtistSort.allCases, id: \.self) { option in
                                Label(LocalizedStringKey(option.label), systemImage: option.systemImage).tag(option)
                            }
                        }
                    } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
                }
            }
            if online {
                ToolbarItemGroup(placement: .primaryAction) {
                    if user?.canManageFlows == true {
                        NavigationLink { AurralFlowsView(client: client) } label: { Label("Flows", systemImage: "waveform.path") }
                    }
                    NavigationLink { AurralActivityView(client: client) } label: { Label("Activity", systemImage: "waveform.path.ecg") }
                    if let user, user.canRequestAlbums || user.canRequestArtists {
                        Button { searching = true } label: {
                            Label { Text("Request music", tableName: "Aurral") } icon: { Image(systemName: "plus") }
                        }
                    }
                }
            }
        }
        .sheet(isPresented: $searching) {
            if let user {
                NavigationStack { AurralSearchView(client: client, user: user, onRequest: reload) }
            }
        }
        .task(id: online) { await reload() }
        .refreshable { await reload() }
    }

    private var artistLinks: some View {
        ForEach(sortedArtists) { artist in
            NavigationLink {
                AurralArtistAlbumsView(artist: artist, client: client)
            } label: {
                let count = artist.statistics?.albumCount.map {
                    $0 == 1 ? String(localized: "1 album") : String.localizedStringWithFormat(String(localized: "%lld albums"), $0)
                }
                AurralCatalogCell(grid: grid, name: artist.artistName, detail: count) {
                    AurralArtistArtwork(artist: artist, client: client)
                }
            }.buttonStyle(.plain)
        }
    }

    private func reload() async {
        revision += 1
        let current = revision
        guard online else { return }
        error = nil
        do {
            async let list = client.artists()
            let account = try await client.user()
            guard current == revision, !Task.isCancelled else { return }
            user = account
            let loaded = try await list
            guard current == revision, !Task.isCancelled else { return }
            artists = loaded
        } catch { if current == revision, !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct AurralArtistAlbumsView: View {
    let artist: AurralArtist
    let client: AurralClient
    @State private var albums: [AurralLibraryAlbum]?
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                               action: .init(label: "Retry") { Task { await load() } })
            } else if let albums {
                if albums.isEmpty { EmptyStateView(systemImage: "opticaldisc", title: "No Albums") }
                else {
                    List(albums) { album in
                        AurralCatalogCell(grid: false, name: album.albumName, detail: album.releaseDate.map { String($0.prefix(4)) }) {
                            AurralAlbumArtwork(albumID: album.id, client: client)
                        }
                    }.listStyle(.plain)
                }
            } else { LoadingStateView() }
        }
        .navigationTitle(Text(verbatim: artist.artistName))
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            albums = try await client.albums(for: artist.id)
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct AurralActivityView: View {
    let client: AurralClient
    @State private var requests: [AurralRequest]?
    @State private var error: String?

    var body: some View {
        Group {
            if let error {
                EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                               action: .init(label: "Retry") { Task { await load() } })
            } else if let requests {
                if requests.isEmpty {
                    ContentUnavailableView { Label { Text("No requests yet", tableName: "Aurral") } icon: { Image(systemName: "waveform.path.ecg") } }
                } else {
                    List(requests) { item in
                        VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                            Text(verbatim: item.title).font(.minidiscCellTitle)
                            if let subtitle = item.subtitle { Text(verbatim: subtitle).font(.minidiscCaption) }
                            Text(verbatim: item.statusLabel ?? item.status).font(.minidiscCaption).foregroundStyle(.secondary)
                        }
                    }.listStyle(.plain)
                }
            } else { LoadingStateView() }
        }
        .navigationTitle("Activity")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do { requests = try await client.requests(); error = nil }
        catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}
