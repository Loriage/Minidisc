import SwiftUI

struct ArtistDiscographyHeader<Cover: View, Details: View>: View {
    let name: String
    let monitored: Bool?
    @ViewBuilder let cover: () -> Cover
    @ViewBuilder let details: () -> Details

    var body: some View {
        HStack(alignment: .top, spacing: MinidiscSpacing.m) {
            cover()
                .frame(width: 120, height: 120)
                .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                Text(verbatim: name).font(.minidiscDetailTitle).lineLimit(3)
                if let monitored {
                    Label(monitored ? "Monitored" : "Not monitored",
                          systemImage: monitored ? "bookmark.fill" : "bookmark")
                        .foregroundStyle(.secondary)
                }
                details().foregroundStyle(.secondary)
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
