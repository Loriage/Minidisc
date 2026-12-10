import SwiftUI

struct AurralActivityDetailSheet: View {
    let item: AurralActivityItem
    let pendingID: String?
    let error: String?
    let resolve: (AurralActivityJob, AurralActivityJob.Action) -> Void

    var body: some View {
        ActivityDetailSheetContent(title: item.title) {
            if !item.subtitle.isEmpty { Text(verbatim: item.subtitle) }
            if item.first.issue == .review {
                HStack(spacing: MinidiscSpacing.xs) {
                    Label { Text("Needs review", tableName: "Aurral") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                    Text("·")
                    Text("\(item.jobs.count) tracks")
                }
                .foregroundStyle(.orange)
                .accessibilityElement(children: .combine)
            }
        } content: {
            if let error {
                ActivityStatusBanner(title: Text("Error"), messages: [error])
            }
            if item.first.issue == .review {
                VStack(spacing: 0) {
                    ForEach(item.jobs) { job in
                        if job.id != item.first.id { Divider() }
                        AurralReviewRow(job: job, pendingID: pendingID) { resolve(job, $0) }
                    }
                }
            } else {
                let job = item.first
                ActivityStatusBanner(title: Text("Missing", tableName: "Aurral"),
                                     messages: [job.error].compactMap { $0 }.filter { !$0.isEmpty })
                if pendingID == job.id {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Button { resolve(job, .search) } label: {
                        Label { Text("Search again", tableName: "Aurral") } icon: { Image(systemName: "arrow.clockwise") }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, MinidiscSpacing.s)
                    }
                    .buttonStyle(.bordered)
                    .tint(.minidiscAccent)
                    .disabled(pendingID != nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct AurralReviewRow: View {
    let job: AurralActivityJob
    let pendingID: String?
    let resolve: (AurralActivityJob.Action) -> Void

    private let actionSize: CGFloat = 48
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let reasons = AurralReviewReason.parse(job.error)
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: MinidiscSpacing.xs))
        layout {
            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                Text(verbatim: job.trackName).font(.minidiscCellTitle).foregroundStyle(.primary)
                if let first = reasons.first {
                    if reasons.count == 1 {
                        Text(verbatim: first.description)
                    } else {
                        Button {
                            expanded.toggle()
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: MinidiscSpacing.xs) {
                                Text(verbatim: first.description)
                                if !expanded {
                                    Text("·")
                                    Text("\(reasons.count - 1) more", tableName: "Aurral")
                                }
                                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("aurral.review.reasons.\(job.id)")
                        if expanded {
                            ForEach(reasons.indices.dropFirst(), id: \.self) { index in
                                Text(verbatim: reasons[index].description)
                            }
                        }
                    }
                }
            }
            .font(.minidiscCaption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 0) {
                if pendingID == job.id {
                    ProgressView().frame(width: 2 * actionSize, height: actionSize)
                } else {
                    Button(role: .destructive) { resolve(.deny) } label: {
                        icon("Reject", symbol: "minus.circle").foregroundStyle(.red)
                    }
                    .accessibilityIdentifier("aurral.review.reject.\(job.id)")
                    Button { resolve(.approve) } label: {
                        icon("Approve", symbol: "checkmark.circle").foregroundStyle(Color.minidiscAccent)
                    }
                    .accessibilityIdentifier("aurral.review.approve.\(job.id)")
                }
            }
            .buttonStyle(.plain)
            .disabled(pendingID != nil)
        }
        .padding(.vertical, MinidiscSpacing.xs)
    }

    private func icon(_ title: LocalizedStringKey, symbol: String) -> some View {
        Label { Text(title, tableName: "Aurral") } icon: { Image(systemName: symbol) }
            .labelStyle(.iconOnly)
            .font(.title3)
            .frame(width: actionSize, height: actionSize)
            .contentShape(Rectangle())
            .accessibilityHint(Text(verbatim: job.trackName))
    }
}
