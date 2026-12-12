import SwiftUI

struct ActivityDetailSheetContent<Subtitle: View, Content: View>: View {
    let title: String
    @ViewBuilder let subtitle: () -> Subtitle
    @ViewBuilder let content: () -> Content

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: MinidiscSpacing.l) {
                HStack(alignment: .top, spacing: MinidiscSpacing.m) {
                    VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                        Text(verbatim: title)
                            .font(.minidiscDetailTitle)
                            .fixedSize(horizontal: false, vertical: true)
                        subtitle()
                            .font(.minidiscCaption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Button(role: .close) { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .tint(.primary)
                    .accessibilityLabel("Close")
                }
                content()
            }
            .padding(.horizontal, MinidiscSpacing.l)
            .padding(.top, MinidiscSpacing.xl)
            .padding(.bottom, MinidiscSpacing.l)
        }
    }
}

struct ActivityStatusBanner: View {
    let title: Text
    let messages: [String]
    var isWarning = true

    var body: some View {
        VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
            Label { title } icon: {
                Image(systemName: isWarning ? "exclamationmark.triangle.fill" : "info.circle.fill")
            }
            .font(.minidiscCellTitle.bold())
            .foregroundStyle(isWarning ? Color.orange : .secondary)

            ForEach(messages, id: \.self) { message in
                Text(verbatim: message)
                    .font(.minidiscCaption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(MinidiscSpacing.m)
        .background((isWarning ? Color.orange : .secondary).opacity(0.15),
                    in: RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
    }
}
