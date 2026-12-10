import SwiftUI

struct AurralArtistSections: View {
    let name: String
    let catalog: AurralArtistCatalog?
    let playlists: [AurralArtistPlaylist]
    let library: [AurralLibraryAlbum]
    let client: AurralClient
    let canRequestAlbums: Bool
    let canMonitor: Bool
    let pending: Bool
    let toggle: (AurralLibraryAlbum) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var side: CGFloat { dynamicTypeSize.isAccessibilitySize ? 260 : 160 }

    var body: some View {
        let albums = catalog?.releases(in: .albums) ?? []
        let singles = catalog?.releases(in: .singles) ?? []
        let compilations = catalog?.releases(in: .compilations) ?? []
        let visibleIDs = Set((albums + singles + compilations + (catalog?.appearances ?? [])).map { $0.id.lowercased() })
        let unmatched = library.filter { $0.catalogIDs.isDisjoint(with: visibleIDs) }
        let byRelease = Dictionary(library.flatMap { album in album.catalogIDs.map { ($0, album) } },
                                   uniquingKeysWith: { first, _ in first })

        if let catalog {
            shelf(.init("Popular", table: "Aurral"), items: catalog.topTracks) { track in
                let card = AurralCatalogCell(grid: true, name: track.title, detail: trackSubtitle(track)) {
                    AurralCatalogArtwork(source: track.artworkUrl, symbol: "music.note", client: client)
                }
                if let album = track.albumMbid {
                    NavigationLink {
                        AurralAlbumDetailView(source: .catalog(id: album, title: track.album, cover: track.artworkUrl),
                                              client: client, canRequest: canRequestAlbums, selectedTrackID: track.trackMbid)
                    } label: { card }
                } else { card }
            }
            if let pick = catalog.featured(excluding: Set(byRelease.keys)) {
                releases(.init("Featured", table: "Aurral"), [pick], library: byRelease)
            }
        }
        releases("Albums", albums, library: byRelease)
        releases(.init("Singles and EPs", table: "Aurral"), singles, library: byRelease)
        releases(.init("Compilations", table: "Aurral"), compilations, library: byRelease)
        shelf("Library", items: unmatched) { album in
            releaseCard(title: album.albumName, subtitle: album.releaseDate.map { String($0.prefix(4)) },
                        source: .library(album), libraryAlbum: album) {
                AurralAlbumArtwork(albumID: album.id, client: client)
            }
        }
        if let catalog {
            releases(.init("Appears on", table: "Aurral"), catalog.appearances, library: byRelease, showArtist: true,
                     moreAppearancesFor: catalog.hasMoreAppearances == true ? catalog.id : nil)
            shelf(.init("Fans also like", table: "Aurral"), items: catalog.similar, width: MinidiscCarouselMetrics.artistArtwork) { artist in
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
        shelf(.init("Featuring \(name)", table: "Aurral"), items: playlists) { playlist in
            let url = client.baseURL.appending(components: "discover", "playlists", playlist.provider, playlist.id)
            Link(destination: url) {
                AurralCatalogCell(grid: true, name: playlist.name, detail: playlist.curator) {
                    AurralCatalogArtwork(source: playlist.artworkUrl, symbol: "music.note.list", client: client)
                }
            }
        }
        if let catalog { about(catalog) }
    }

    private func releases(_ title: LocalizedStringResource, _ items: [AurralReleaseGroup],
                          library: [String: AurralLibraryAlbum], showArtist: Bool = false, moreAppearancesFor mbid: String? = nil) -> some View {
        let next: AurralNextCatalogPage<AurralReleaseGroup>? = mbid.map { id in
            { items in
                let page = try await client.moreAppearances(mbid: id, excluding: items.map(\.id))
                return (page.items, page.hasMore)
            }
        }
        return shelf(title, items: items, nextPage: next) { release in
            let owned = library[release.id.lowercased()]
            releaseCard(title: release.title, subtitle: showArtist ? release.credits?.first?.name ?? release.year : release.year,
                        source: .catalog(id: release.id, title: release.title, cover: release.coverUrl, credit: release.credits?.first),
                        libraryAlbum: owned) {
                if release.coverUrl == nil, let owned {
                    AurralAlbumArtwork(albumID: owned.id, client: client)
                } else {
                    AurralCatalogArtwork(source: release.coverUrl, symbol: "opticaldisc", client: client)
                }
            }
        }
    }

    private func releaseCard<Cover: View>(title: String, subtitle: String?, source: AurralAlbumSource,
                                          libraryAlbum: AurralLibraryAlbum?, @ViewBuilder cover: @escaping () -> Cover) -> some View {
        let progress = libraryAlbum?.trackProgress.map { String(localized: "\($0) tracks") }
        let metadata = [subtitle, progress].compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
            NavigationLink {
                AurralAlbumDetailView(source: source, client: client, canRequest: canRequestAlbums)
            } label: {
                AurralCatalogCell(grid: true, name: title, detail: metadata, cover: cover)
            }
            if let album = libraryAlbum, let monitored = album.monitored, canMonitor {
                Button { toggle(album) } label: {
                    Label(monitored ? "Stop monitoring" : "Monitor", systemImage: monitored ? "bookmark.fill" : "bookmark")
                        .font(.minidiscCaption).foregroundStyle(Color.minidiscAccent)
                        .frame(minHeight: 44)
                }
                .accessibilityHint(Text(verbatim: title))
                .disabled(pending)
            }
        }
    }

    @ViewBuilder
    private func shelf<Item: Identifiable, Card: View>(_ title: LocalizedStringResource, items: [Item],
                                                       width: CGFloat? = nil, nextPage: AurralNextCatalogPage<Item>? = nil,
                                                       @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        if !items.isEmpty {
            let width = width ?? side
            MinidiscShelf {
                MinidiscCarouselHeaderLink(title, itemCount: items.count, hasMore: nextPage != nil) {
                    AurralCatalogGrid(items: items, width: width, nextPage: nextPage, card: card)
                        .navigationTitle(Text(title))
                        .navigationBarTitleDisplayModeInline()
                }
            } content: {
                ForEach(Array(items.prefix(MinidiscCarouselMetrics.previewLimit))) { item in
                    card(item).frame(width: width, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func about(_ catalog: AurralArtistCatalog) -> some View {
        if let bio = catalog.bio, !bio.isEmpty {
            VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                MinidiscCarouselHeader("About", showsChevron: false)
                Text(verbatim: bio).padding(.horizontal, MinidiscSpacing.l)
            }
        }
        if !catalog.genres.isEmpty {
            MinidiscShelf {
                MinidiscCarouselHeader("Tags", showsChevron: false)
            } content: {
                ForEach(catalog.genres, id: \.self) { tag in
                    Text(verbatim: tag).font(.minidiscCaption).padding(.horizontal, MinidiscSpacing.m)
                        .padding(.vertical, MinidiscSpacing.s).background(.quaternary, in: Capsule())
                }
            }
        }
        let links = catalog.externalLinks
        if !links.isEmpty {
            MinidiscShelf {
                MinidiscCarouselHeader(.init("Links", table: "Aurral"), showsChevron: false)
            } content: {
                ForEach(links, id: \.target) { link in
                    if let url = link.url {
                        Link(destination: url) {
                            Label(link.type?.capitalized ?? url.host() ?? link.target, systemImage: "arrow.up.right.square")
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func trackSubtitle(_ track: AurralArtistCatalog.Track) -> String? {
        let duration = track.durationMS.map { Duration.seconds($0 / 1000).formatted(.time(pattern: .minuteSecond)) }
        return [track.album, duration].compactMap { $0 }.joined(separator: " · ")
    }
}

private typealias AurralNextCatalogPage<Item> = ([Item]) async throws -> ([Item], Bool)

private struct AurralCatalogGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    let width: CGFloat
    let nextPage: AurralNextCatalogPage<Item>?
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
