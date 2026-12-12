import SwiftUI

struct MinidiscPagedRows<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        let rowsPerPage = 4
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: MinidiscSpacing.l) {
                ForEach(Array(stride(from: 0, to: items.count, by: rowsPerPage)), id: \.self) { start in
                    let page = items[start..<min(start + rowsPerPage, items.count)]
                    VStack(spacing: 0) {
                        ForEach(page) { item in
                            row(item).padding(.vertical, MinidiscSpacing.xs)
                            if item.id != page.last?.id {
                                Divider().padding(.leading, shelfRowArtworkSize + MinidiscSpacing.l)
                            }
                        }
                    }
                    .containerRelativeFrame(.horizontal) { length, _ in length - MinidiscSpacing.s }
                }
            }
            .scrollTargetLayout()
        }
        .contentMargins(.horizontal, MinidiscSpacing.l, for: .scrollContent)
        .scrollTargetBehavior(.viewAligned)
    }
}

private let shelfRowArtworkSize: CGFloat = 52

struct MinidiscShelfRowLabel<Cover: View>: View {
    let title: String
    let subtitle: String?
    var inLibrary = false
    @ViewBuilder let cover: () -> Cover

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(spacing: MinidiscSpacing.l) {
            cover()
                .frame(width: shelfRowArtworkSize, height: shelfRowArtworkSize)
                .minidiscCoverStyle(cornerRadius: MinidiscCornerRadius.standard)
            VStack(alignment: .leading, spacing: 2) {
                LibraryPresenceTitle(title: title, inLibrary: inLibrary).font(.minidiscCellTitle)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle).font(.minidiscCellSubtitle).foregroundStyle(.secondary)
                }
            }
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}
