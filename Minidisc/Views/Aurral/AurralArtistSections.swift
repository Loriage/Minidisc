import SwiftUI

struct AurralArtistSections: View {
    let name: String
    let catalog: AurralArtistCatalog?
    let playlists: [AurralBrowsePlaylist]
    let discography: AurralArtistDiscography
    let availability: AurralLibraryAvailability
    let client: AurralClient
    let trackAvailabilityLoaded: Bool
    let canRequestAlbums: Bool
    let canMonitor: Bool
    let canAccessPlaylists: Bool
    let pending: Bool
    let toggle: (AurralAlbumSource, AurralLibraryAvailability.Monitoring?) -> Void

    @Environment(\.appContainer) private var container
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var side: CGFloat { dynamicTypeSize.isAccessibilitySize ? 260 : 160 }

    var body: some View {
        if let catalog {
            shelf(.init("Popular", table: "Aurral"), items: catalog.topTracks) { track, style in
                let source = availability.source(for: track, artist: name)
                let card = catalogLabel(style: style, title: track.title, subtitle: trackSubtitle(track), inLibrary: source != nil) {
                    AurralCatalogArtwork(source: track.artworkUrl, symbol: "music.note", client: client)
                }
                if let source {
                    Button { Task { await play(track, from: source) } } label: { card }
                        .accessibilityHint(Text("Play"))
                } else if let album = track.albumMbid, !album.isEmpty {
                    NavigationLink {
                        AurralAlbumDetailView(source: .catalog(id: album, title: track.album, cover: track.artworkUrl),
                                              client: client, canRequest: canRequestAlbums, selectedTrackID: track.trackMbid)
                    } label: { card }
                    .disabled(!trackAvailabilityLoaded)
                } else { card }
            }
        }
        ForEach(AurralReleaseGroup.Category.allCases, id: \.self) { category in
            shelf(category.title, items: discography.sections[category] ?? [], style: .rows) { entry, style in
                switch entry {
                case let .catalog(release, album):
                    catalogRelease(release, album: album, style: style)
                case let .library(album):
                    releaseCard(style: style, title: album.albumName, subtitle: album.releaseDate.map { String($0.prefix(4)) },
                                source: .library(album), libraryAlbum: album, inLibrary: album.isComplete) {
                        AurralAlbumArtwork(albumID: album.id, client: client)
                    }
                }
            }
        }
        if let catalog {
            appearances(catalog)
            shelf(.init("Fans also like", table: "Aurral"), items: catalog.similar, width: MinidiscCarouselMetrics.artistArtwork) { artist, _ in
                NavigationLink {
                    AurralArtistShortcut(name: artist.name, mbid: artist.id, client: client)
                } label: {
                    VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                        Color.clear.aspectRatio(1, contentMode: .fit)
                            .overlay { AurralCatalogArtwork(source: artist.image, symbol: "music.mic", client: client) }
                            .clipShape(Circle())
                        CoverCardMetadata(title: artist.name)
                    }
                }
            }
        }
        shelf(.init("Featuring \(name)", table: "Aurral"), items: playlists) { playlist, _ in
            NavigationLink {
                AurralBrowsePlaylistView(playlist: playlist, client: client, canAccessPlaylists: canAccessPlaylists)
            } label: {
                AurralCatalogCell(grid: true, name: playlist.name, detail: playlist.curator) {
                    AurralCatalogArtwork(source: playlist.artworkUrl, symbol: "music.note.list", client: client)
                }
            }
        }
        if let catalog { tags(catalog.genres) }
    }

    private func play(_ track: AurralArtistCatalog.Track, from source: AurralTrackSource) async {
        guard let container else { return }
        do {
            try await container.playerService.play(preparingQueue: { [client, name] in
                try await client.playbackQueue(for: track, artist: name, source: source)
            })
        } catch {
            if !UserFacingError.isCancellation(error) { container.toastService.showError(UserFacingError.from(error).displayMessage) }
        }
    }

    private func appearances(_ catalog: AurralArtistCatalog) -> some View {
        let mbid = catalog.hasMoreAppearances == true ? catalog.id : nil
        let next: AurralNextCatalogPage<AurralReleaseGroup>? = mbid.map { id in
            { items in
                let page = try await client.moreAppearances(mbid: id, excluding: items.map(\.id))
                await availability.loadAlbums(page.items.map(\.id), client: client)
                return (page.items, page.hasMore)
            }
        }
        return shelf(.init("Appears on", table: "Aurral"), items: catalog.appearances, style: .rows, nextPage: next) { release, style in
            catalogRelease(release, album: discography.libraryByRelease[release.id.lowercased()], style: style, showArtist: true)
        }
    }

    private func catalogRelease(_ release: AurralReleaseGroup, album: AurralLibraryAlbum?,
                                style: AurralShelfStyle, showArtist: Bool = false) -> some View {
        releaseCard(style: style, title: release.title, subtitle: showArtist ? release.credits?.first?.name ?? release.year : release.year,
                    source: .catalog(id: release.id, title: release.title, cover: release.coverUrl,
                                     credit: release.credits?.first, releaseType: album?.releaseType ?? release.type),
                    libraryAlbum: album, inLibrary: availability.releaseIsComplete(releaseID: release.id, album: album)) {
            if release.coverUrl == nil, let album {
                AurralAlbumArtwork(albumID: album.id, client: client)
            } else {
                AurralCatalogArtwork(source: release.coverUrl, symbol: "opticaldisc", client: client)
            }
        }
    }

    private func releaseCard<Cover: View>(style: AurralShelfStyle, title: String, subtitle: String?, source: AurralAlbumSource,
                                          libraryAlbum: AurralLibraryAlbum?, inLibrary: Bool,
                                          @ViewBuilder cover: @escaping () -> Cover) -> some View {
        let progress = libraryAlbum?.trackProgress.map { String(localized: "\($0) tracks") }
        let metadata = [subtitle, progress].compactMap { $0 }.joined(separator: " · ")
        let layout = style == .covers ? AnyLayout(VStackLayout(alignment: .leading, spacing: MinidiscSpacing.xs))
                          : AnyLayout(HStackLayout(spacing: MinidiscSpacing.s))
        return layout {
            NavigationLink {
                AurralAlbumDetailView(source: source, client: client, canRequest: canRequestAlbums)
            } label: {
                catalogLabel(style: style, title: title, subtitle: metadata, inLibrary: inLibrary, cover: cover)
            }
            let monitoring = availability.albumMonitoring(releaseID: source.releaseID, libraryAlbum: libraryAlbum)
            if canMonitor && (monitoring != nil || (canRequestAlbums && source.releaseID != nil)) {
                let monitored = monitoring?.monitored == true
                Button { toggle(source, monitoring) } label: {
                    Label(monitored ? "Stop monitoring" : "Monitor", systemImage: monitored ? "bookmark.fill" : "bookmark")
                        .labelStyle(.iconOnly)
                        .font(.body.weight(.medium))
                        .foregroundStyle(Color.minidiscAccent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityHint(Text(verbatim: title))
                .accessibilityAddTraits(monitored ? .isSelected : [])
                .accessibilityIdentifier("aurral.album-monitor.\(source.releaseID ?? libraryAlbum?.id ?? title)")
                .disabled(pending)
            }
        }
    }

    @ViewBuilder
    private func catalogLabel<Cover: View>(style: AurralShelfStyle, title: String, subtitle: String?, inLibrary: Bool,
                                          @ViewBuilder cover: @escaping () -> Cover) -> some View {
        if style == .covers {
            AurralCatalogCell(grid: true, name: title, detail: subtitle, inLibrary: inLibrary, cover: cover)
        } else {
            MinidiscShelfRowLabel(title: title, subtitle: subtitle, inLibrary: inLibrary, cover: cover)
        }
    }

    @ViewBuilder
    private func shelf<Item: Identifiable, Card: View>(_ title: LocalizedStringResource, items: [Item],
                                                       style: AurralShelfStyle = .covers, width: CGFloat? = nil,
                                                       nextPage: AurralNextCatalogPage<Item>? = nil,
                                                       @ViewBuilder card: @escaping (Item, AurralShelfStyle) -> Card) -> some View {
        if !items.isEmpty {
            let width = width ?? side
            let limit = style == .rows ? 12 : MinidiscCarouselMetrics.previewLimit
            let preview = Array(items.prefix(limit))
            let header = MinidiscCarouselHeaderLink(title, itemCount: items.count, visibleLimit: limit, hasMore: nextPage != nil) {
                AurralCatalogGrid(items: items, width: width, nextPage: nextPage) { card($0, .covers) }
                    .navigationTitle(Text(title))
                    .navigationBarTitleDisplayModeInline()
            }
            Group {
                if style == .rows {
                    VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                        header
                        MinidiscPagedRows(items: preview) { card($0, .rows) }
                    }
                } else {
                    MinidiscShelf { header } content: {
                        ForEach(preview) { item in
                            card(item, .covers).frame(width: width, alignment: .leading)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func tags(_ genres: [String]) -> some View {
        if !genres.isEmpty {
            MinidiscShelf {
                MinidiscCarouselHeader("Tags", showsChevron: false)
            } content: {
                ForEach(genres, id: \.self) { tag in
                    Text(verbatim: tag).font(.minidiscCaption).padding(.horizontal, MinidiscSpacing.m)
                        .padding(.vertical, MinidiscSpacing.s).background(.quaternary, in: Capsule())
                }
            }
        }
    }

    private func trackSubtitle(_ track: AurralArtistCatalog.Track) -> String? {
        let duration = track.durationMS.map { Duration.seconds($0 / 1000).formatted(.time(pattern: .minuteSecond)) }
        return [track.album, duration].compactMap { $0 }.joined(separator: " · ")
    }
}

private enum AurralShelfStyle { case covers, rows }

typealias AurralNextCatalogPage<Item> = ([Item]) async throws -> ([Item], Bool)

struct AurralCatalogGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    let width: CGFloat
    var nextPage: AurralNextCatalogPage<Item>? = nil
    @ViewBuilder let card: (Item) -> Card
    @State private var more: [Item] = []
    @State private var finished = false
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: width), spacing: MinidiscSpacing.m)],
                      alignment: .leading, spacing: MinidiscSpacing.l) {
                ForEach(items + more) { card($0) }
            }
            if let nextPage, !finished {
                if let error {
                    Text(verbatim: error).foregroundStyle(.secondary)
                    Button("Retry") { self.error = nil; retry += 1 }
                } else {
                    ProgressView().task(id: PageKey(count: more.count, retry: retry)) {
                        do {
                            let current = items + more
                            var seen = Set(current.map(\.id))
                            let (page, hasMore) = try await nextPage(current)
                            try Task.checkCancellation()
                            let fresh = page.filter { seen.insert($0.id).inserted }
                            more += fresh
                            finished = fresh.isEmpty || !hasMore
                        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
                    }
                }
            }
        }
        .contentMargins(.horizontal, MinidiscSpacing.l, for: .scrollContent)
        .buttonStyle(.plain)
    }

    private struct PageKey: Equatable { let count: Int; let retry: Int }
}
