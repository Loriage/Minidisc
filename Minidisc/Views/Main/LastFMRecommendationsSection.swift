import SwiftUI
import SwiftSonic

struct LastFMRecommendationsSection: View {
    @Environment(\.appContainer) private var container
    let recommendations: LastFMRecommendations
    let scope: LastFMRecommendations.Scope
    private let size = MinidiscCarouselMetrics.artistArtwork

    var body: some View {
        let artists = recommendations.artists(for: scope, localArtists: container?.localMusic.catalog.artists ?? [])
        if !artists.isEmpty { shelf(artists) }
    }

    private func shelf(_ artists: [LastFMRecommendations.Artist]) -> some View {
        MinidiscShelf {
            MinidiscCarouselHeader(.init("Artists for You on Last.fm", table: "LastFM"), showsChevron: false)
                .accessibilityAddTraits(.isHeader)
        } content: {
            ForEach(artists.prefix(MinidiscCarouselMetrics.previewLimit)) { artist in
                artistLink(artist)
                    .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func artistLink(_ artist: LastFMRecommendations.Artist) -> some View {
        if let match = artist.libraryArtist, let group = container?.localMusic.catalog.groups[match.id] {
            NavigationLink {
                LocalMusicCollectionView(group: group, category: .artists)
            } label: {
                libraryPortrait(match)
            }
        } else if let match = artist.libraryArtist, !LocalMusicCatalog.isCollectionID(match.id) {
            Button {
                NotificationCenter.default.post(name: .minidiscNavigateToArtist, object: nil, userInfo: [
                    "artistId": match.id, "artistName": match.name, "coverArtId": match.coverArt ?? match.id
                ])
            } label: {
                libraryPortrait(match)
            }
        } else {
            Link(destination: artist.url) {
                ArtistPortraitCell(name: artist.name, size: size) {
                    ExternalCoverView(url: artist.image) {
                        ArtistPlaceholderView(name: artist.name, size: size)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: "arrow.up.right.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.primary, .background)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityHint(Text("Open on Last.fm", tableName: "LastFM"))
        }
    }

    private func libraryPortrait(_ artist: ArtistID3) -> some View {
        ArtistPortraitCell(name: artist.name, size: size) {
            CoverArtView(id: artist.coverArt ?? artist.id, size: Int(size * 2), placeholderSystemImage: "person.fill")
        }
    }
}
