import SwiftUI

enum AurralArtwork {
    static let columns = [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: MinidiscSpacing.m)]

    static func placeholder(_ symbol: String) -> some View {
        Color.secondary.opacity(0.15)
            .overlay { Image(systemName: symbol).font(.title2).foregroundStyle(.secondary) }
    }
}

struct AurralCatalogCell<Cover: View>: View {
    let grid: Bool
    let name: String
    let detail: String?
    var inLibrary = false
    @ViewBuilder let cover: () -> Cover

    var body: some View {
        if grid {
            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                Color.clear.aspectRatio(1, contentMode: .fit)
                    .overlay { cover() }
                    .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
                CoverCardMetadata(title: name, subtitle: detail, inLibrary: inLibrary)
            }
        } else {
            HStack(spacing: MinidiscSpacing.m) {
                cover().frame(width: 48, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
                CoverCardMetadata(title: name, subtitle: detail, inLibrary: inLibrary)
            }
            .contentShape(Rectangle())
        }
    }
}

struct AurralArtistArtwork: View {
    let artist: AurralArtist
    let client: AurralClient
    var inLibrary = true
    @State private var libraryImage: UIImage?
    @State private var poster: URL?

    var body: some View {
        Group {
            if let libraryImage {
                Image(uiImage: libraryImage).resizable().scaledToFill()
            } else {
                AurralCatalogArtwork(source: poster?.absoluteString, symbol: "music.mic", client: client)
            }
        }
        .task(id: artist.id) {
            libraryImage = nil
            poster = nil
            if inLibrary, let data = try? await client.libraryArtistCover(artist.id),
               let image = UIImage(data: data), !Task.isCancelled {
                libraryImage = image
                return
            }
            guard !Task.isCancelled else { return }
            if let url = AurralArtist.poster(in: artist.images ?? []) {
                poster = url
            } else if let mbid = artist.mbid, !mbid.isEmpty {
                let url = try? await client.artistCover(mbid)
                if !Task.isCancelled { poster = url }
            }
        }
    }
}

struct AurralAlbumArtwork: View {
    let albumID: String
    let client: AurralClient
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { AurralArtwork.placeholder("opticaldisc") }
        }
        .task(id: albumID) {
            image = nil
            guard let data = try? await client.albumCover(albumID), !Task.isCancelled else { return }
            image = UIImage(data: data)
        }
    }
}

struct AurralSearchArtwork: View {
    let item: AurralSearchItem
    let client: AurralClient
    var body: some View {
        AurralCatalogArtwork(source: item.coverUrl ?? item.imageUrl,
                            symbol: item.type == .artist ? "music.mic" : "opticaldisc", client: client)
    }
}

struct AurralCatalogArtwork: View {
    let source: String?
    let symbol: String
    let client: AurralClient
    @State private var privateImage: UIImage?

    var body: some View {
        let url: URL? = source.flatMap { source in
            if source.hasPrefix("/api/") {
                return URL(string: String(source.dropFirst()), relativeTo: client.baseURL.appendingPathComponent(""))?.absoluteURL
            }
            guard let url = URL(string: source, relativeTo: client.baseURL.appendingPathComponent(""))?.absoluteURL,
                  let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return nil }
            return url
        }
        let isPrivate = url.map(client.isAPIArtwork) ?? false
        Group {
            if let privateImage { Image(uiImage: privateImage).resizable().scaledToFill() }
            else {
                ExternalCoverView(url: isPrivate ? nil : url) {
                    AurralArtwork.placeholder(symbol)
                }
            }
        }
        .task(id: url) {
            privateImage = nil
            guard isPrivate, let url, let data = try? await client.artwork(at: url), !Task.isCancelled else { return }
            privateImage = UIImage(data: data)
        }
    }
}
