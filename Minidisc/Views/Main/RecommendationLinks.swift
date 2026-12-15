import SwiftUI

enum RecommendationTarget: Hashable {
    case artist(SimilarArtistRecommendation)
    case release(AlbumRecommendation)

    var artistName: String {
        switch self {
        case .artist(let artist): artist.name
        case .release(let release): release.artistName
        }
    }
}

/// Shared actions for ListenBrainz artist recommendations and fresh releases.
struct RecommendationLinks: View {
    let target: RecommendationTarget
    let providers: [ExternalReleaseProvider]
    @Environment(\.appContainer) private var container

    private var albumTitle: String {
        if case .release(let release) = target { return release.title }
        return ""
    }

    private var lidarrIdentifier: String {
        switch target {
        case .artist: "artist.add-to-lidarr"
        case .release: "fresh-release.open-in-lidarr"
        }
    }

    private var aurralIdentifier: String {
        switch target {
        case .artist: "artist.manage-in-aurral"
        case .release: "fresh-release.open-in-aurral"
        }
    }

    var body: some View {
        VStack(spacing: MinidiscSpacing.s) {
            ForEach(providers) { provider in
                if let url = provider.buildURL(artistName: target.artistName, albumTitle: albumTitle) {
                    externalLink("View on \(provider.name)", url: url)
                }
            }

            if container?.lidarrSettings.isConnected == true {
                NavigationLink {
                    LidarrArtistShortcutView(target: target)
                } label: {
                    switch target {
                    case .artist:
                        linkLabel(Text("Add to Lidarr"), symbol: "plus")
                    case .release:
                        linkLabel(Text("Open Artist in Lidarr"), symbol: MainTab.lidarr.symbol)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(lidarrIdentifier)
            }

            if let container, container.serverState.isOnline,
               let client = container.aurralSettings.client(for: container.serverState.activeConnectionVersion) {
                NavigationLink {
                    aurralDestination(client: client).id(ObjectIdentifier(client))
                } label: {
                    switch target {
                    case .artist:
                        linkLabel(Text("Manage in Aurral", tableName: "Aurral"), symbol: MainTab.aurral.symbol)
                    case .release:
                        linkLabel(Text("Open in Aurral", tableName: "Aurral"), symbol: MainTab.aurral.symbol)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier(aurralIdentifier)
            }

            switch target {
            case .artist(let artist):
                if let mbid = artist.mbid {
                    if let url = URL(string: "https://listenbrainz.org/artist/\(mbid)/") {
                        externalLink("View on ListenBrainz", url: url, secondary: !providers.isEmpty)
                    }
                    if let url = URL(string: "https://musicbrainz.org/artist/\(mbid)") {
                        externalLink("View on MusicBrainz", url: url, secondary: !providers.isEmpty)
                    }
                }
            case .release(let release):
                if providers.isEmpty, let id = release.id,
                   let url = URL(string: "https://listenbrainz.org/release-group/\(id)") {
                    externalLink("View on ListenBrainz", url: url)
                }
            }
        }
    }

    @ViewBuilder
    private func aurralDestination(client: AurralClient) -> some View {
        switch target {
        case .artist(let artist):
            AurralArtistShortcut(name: artist.name, mbid: artist.mbid, client: client)
        case .release(let release):
            if let id = release.releaseGroupID {
                AurralAlbumShortcut(source: .catalog(
                    id: id.uuidString.lowercased(), title: release.title, cover: release.coverArtURL?.absoluteString,
                    credit: .init(name: release.artistName, artist: nil)
                ), client: client)
            } else {
                AurralArtistShortcut(name: release.artistName, mbid: nil, client: client)
            }
        }
    }

    private func externalLink(_ title: LocalizedStringKey, url: URL, secondary: Bool = false) -> some View {
        Button {
            ExternalLinkOpener.open(url)
        } label: {
            linkLabel(Text(title), symbol: "arrow.up.right", secondary: secondary)
        }
        .buttonStyle(.plain)
    }

    private func linkLabel(_ title: Text, symbol: String, secondary: Bool = false) -> some View {
        HStack {
            title
            Spacer(minLength: 0)
            Image(systemName: symbol)
        }
        .font(.minidiscCellTitle)
        .padding(MinidiscSpacing.m)
        .frame(maxWidth: .infinity)
        .background(secondary ? Color.secondary.opacity(0.08) : Color.minidiscAccent.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard, style: .continuous))
        .foregroundStyle(secondary ? Color.secondary : Color.minidiscAccent)
    }
}
