import SwiftUI

@MainActor @Observable
final class AurralPlaylistDiscovery {
    private(set) var madeForYou: [AurralBrowsePlaylist] = []
    private(set) var community: [AurralBrowsePlaylist] = []
    private(set) var editorial: AurralPlaylistShelf?
    private(set) var isLoading = false
    private(set) var error: String?
    private var revision = 0

    func load(using client: AurralClient) async {
        revision += 1
        let current = revision
        isLoading = true
        error = nil
        async let personal: Void = fetch(current, client.madeForYouPlaylists) { madeForYou = $0 }
        async let genres: Void = fetch(current, client.playlistShelf) { editorial = $0 }
        async let shared: Void = fetch(current, client.communityPlaylists) { community = $0 }
        _ = await (personal, genres, shared)
        if current == revision { isLoading = false }
    }

    private func fetch<Value: Sendable>(_ current: Int, _ request: () async throws -> Value,
                                        apply: @MainActor (Value) -> Void) async {
        do {
            let value = try await request()
            if current == revision, !Task.isCancelled { apply(value) }
        } catch {
            if current == revision, !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

struct AurralPlaylistDiscoveryView: View {
    let client: AurralClient
    let discovery: AurralPlaylistDiscovery
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var cardWidth: CGFloat { dynamicTypeSize.isAccessibilitySize ? 260 : 160 }

    var body: some View {
        shelf(.init("Made for you", table: "Aurral"), items: discovery.madeForYou, card: playlistCard)
        shelf(.init("Your genres", table: "Aurral"), items: discovery.editorial?.forYou ?? [], card: playlistCard)
        shelf(.init("Community", table: "Aurral"), items: discovery.community, card: playlistCard)
        if let categories = discovery.editorial?.browse, !categories.isEmpty {
            let title = LocalizedStringResource("Browse", table: "Aurral")
            let previewLimit = 12
            VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                MinidiscCarouselHeaderLink(title, itemCount: categories.count, visibleLimit: previewLimit) {
                    AurralCatalogGrid(items: categories, width: cardWidth) { categoryCard($0, asRow: false) }
                        .navigationTitle(Text(title))
                        .navigationBarTitleDisplayModeInline()
                }
                MinidiscPagedRows(items: Array(categories.prefix(previewLimit))) { categoryCard($0, asRow: true) }
            }
            .buttonStyle(.plain)
        }
        if discovery.isLoading {
            ProgressView().frame(maxWidth: .infinity)
        } else if let error = discovery.error {
            VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                Text(verbatim: error).foregroundStyle(.secondary)
                Button("Retry") { Task { await discovery.load(using: client) } }
            }
            .padding(.horizontal, MinidiscSpacing.l)
        }
    }

    @ViewBuilder
    private func shelf<Item: Identifiable, Card: View>(_ title: LocalizedStringResource, items: [Item],
                                                        @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        if !items.isEmpty {
            MinidiscShelf {
                MinidiscCarouselHeaderLink(title, itemCount: items.count) {
                    AurralCatalogGrid(items: items, width: cardWidth, card: card)
                        .navigationTitle(Text(title))
                        .navigationBarTitleDisplayModeInline()
                }
            } content: {
                ForEach(items.prefix(MinidiscCarouselMetrics.previewLimit)) { item in
                    card(item).frame(width: cardWidth, alignment: .leading)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func categoryCard(_ category: AurralPlaylistShelf.Category, asRow: Bool) -> some View {
        NavigationLink {
            AurralCatalogGrid(items: category.playlists, width: cardWidth, card: playlistCard)
                .navigationTitle(Text(verbatim: category.name))
                .navigationBarTitleDisplayModeInline()
        } label: {
            let cover = AurralCatalogArtwork(source: category.playlists.first?.artworkUrl, symbol: "square.grid.2x2", client: client)
            if asRow {
                MinidiscShelfRowLabel(title: category.name, subtitle: nil) { cover }
            } else {
                AurralCatalogCell(grid: true, name: category.name, detail: nil) { cover }
            }
        }
    }

    private func playlistCard(_ playlist: AurralBrowsePlaylist) -> some View {
        NavigationLink {
            AurralBrowsePlaylistView(playlist: playlist, client: client, canAccessPlaylists: true)
        } label: {
            AurralCatalogCell(grid: true, name: playlist.name, detail: playlist.subtitle()) {
                AurralCatalogArtwork(source: playlist.artworkUrl, symbol: "music.note.list", client: client)
            }
        }
        .buttonStyle(.plain)
    }
}
