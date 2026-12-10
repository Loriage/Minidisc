import SwiftUI

struct ArtistDiscographyHeader<Cover: View>: View {
    let name: String
    let monitored: Bool?
    let albumCount: Int?
    var inLibrary = false
    @ViewBuilder let cover: () -> Cover

    var body: some View {
        HStack(alignment: .top, spacing: MinidiscSpacing.m) {
            cover()
                .frame(width: 120, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                LibraryPresenceTitle(title: name, inLibrary: inLibrary).font(.minidiscDetailTitle).lineLimit(3)
                if let monitored {
                    Label(monitored ? "Monitored" : "Not monitored",
                          systemImage: monitored ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(.secondary)
                }
                if let albumCount {
                    Text(albumCount == 1 ? "1 album" : "\(albumCount) albums")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.minidiscCaption)
            Spacer(minLength: 0)
        }
    }
}

struct DiscographyAlbumLabel<Cover: View>: View {
    let title: String
    let year: String?
    let trackProgress: String?
    @ViewBuilder let cover: () -> Cover

    var body: some View {
        HStack(spacing: MinidiscSpacing.m) {
            cover()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.minidiscCellTitle).lineLimit(1)
                HStack(spacing: MinidiscSpacing.xs) {
                    if let year { Text(verbatim: year) }
                    if let trackProgress {
                        if year != nil { Text("·") }
                        Text("\(trackProgress) tracks")
                    }
                }
                .font(.minidiscCaption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
