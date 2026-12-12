import SwiftUI

struct CoverCardMetadata: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    var subtitle: String? = nil
    var detail: String? = nil
    var titleColor: Color = .primary
    var secondaryColor: Color = .secondary
    var inLibrary = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            LibraryPresenceTitle(title: title, inLibrary: inLibrary)
                .font(.minidiscCellTitle)
                .foregroundStyle(titleColor)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let subtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle)
                    .font(.minidiscCaption)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
            }

            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.minidiscCaption2)
                    .foregroundStyle(secondaryColor)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.tail)
            }
        }
        .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
    }
}

struct LibraryPresenceTitle: View {
    let title: String
    let inLibrary: Bool

    var body: some View {
        if inLibrary {
            HStack(spacing: MinidiscSpacing.xs) {
                Text(verbatim: title)
                Image(systemName: "checkmark.circle")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.green)
                    .fixedSize()
                    .accessibilityLabel(Text("Already in library", tableName: "Aurral"))
            }
            .accessibilityElement(children: .combine)
        } else {
            Text(verbatim: title)
        }
    }
}
