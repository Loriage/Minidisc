import SwiftUI

struct AurralHistoryView: View {
    let client: AurralClient
    @State private var entries: [AurralHistoryPage.Entry] = []
    @State private var nextOffset: Int? = 0
    @State private var loading = false
    @State private var failure: (offset: Int, message: String)?

    var body: some View {
        Group {
            if entries.isEmpty {
                ScrollView {
                    if let failure, !loading {
                        EmptyStateView(
                            systemImage: "exclamationmark.triangle",
                            title: .init(String(localized: "Couldn't Load History", table: "Aurral")),
                            subtitle: .init(failure.message),
                            action: .init(label: "Retry") { Task { await load() } }
                        )
                        .containerRelativeFrame(.vertical)
                    } else if loading || nextOffset == 0 {
                        LoadingStateView().containerRelativeFrame(.vertical)
                    } else {
                        EmptyStateView(
                            systemImage: "clock.arrow.circlepath",
                            title: .init(String(localized: "No History Yet", table: "Aurral")),
                            subtitle: .init(String(localized: "Your requests and downloads will appear here.", table: "Aurral"))
                        )
                        .containerRelativeFrame(.vertical)
                    }
                }
                .scrollBounceBehavior(.always)
            } else {
                List {
                    if let failure, failure.offset == 0 { retry(failure) }
                    ForEach(entries) { entry in
                        historyRow(entry)
                    }
                    if let nextOffset {
                        if let failure, failure.offset == nextOffset {
                            retry(failure)
                        } else {
                            ProgressView()
                                .frame(maxWidth: .infinity)
                                .task(id: nextOffset) { await load(offset: nextOffset) }
                        }
                    }
                }
                .listStyle(.plain)
            }
        }
        .navigationTitle(Text("History", tableName: "Aurral"))
        .navigationBarTitleDisplayModeInline()
        .task { await load() }
        .refreshable { await load() }
    }

    private func retry(_ failure: (offset: Int, message: String)) -> some View {
        HStack {
            Text(verbatim: failure.message).font(.minidiscCaption).foregroundStyle(.secondary)
            Spacer()
            if loading {
                ProgressView()
            } else {
                Button("Retry") { Task { await load(offset: failure.offset) } }
            }
        }
    }

    private func historyRow(_ entry: AurralHistoryPage.Entry) -> some View {
        VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
            Text(verbatim: entry.displayTitle).font(.minidiscCellTitle).lineLimit(2)
            if let subtitle = entry.displaySubtitle, !subtitle.isEmpty {
                Text(verbatim: subtitle).font(.minidiscCaption).lineLimit(2)
            }
            HStack(spacing: MinidiscSpacing.s) {
                Label {
                    Text(LocalizedStringKey(entry.statusLabel ?? entry.status.capitalized), tableName: "Aurral")
                } icon: {
                    switch entry.status {
                    case "completed", "available": Image(systemName: "checkmark.circle").foregroundStyle(.green)
                    case "failed": Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    case "cancelled": Image(systemName: "xmark.circle")
                    default: Image(systemName: "clock")
                    }
                }
                Spacer(minLength: 0)
                if let date = entry.date {
                    Text(date.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .font(.minidiscCaption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, MinidiscSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    private func load(offset: Int = 0) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let page = try await client.history(offset: offset)
            guard !Task.isCancelled else { return }
            if offset == 0 { entries.removeAll() }
            var seen = Set(entries.map(\.id))
            entries.append(contentsOf: page.items.filter { seen.insert($0.id).inserted })
            let end = offset + page.items.count
            nextOffset = end < page.total && !page.items.isEmpty ? end : nil
            failure = nil
        } catch {
            guard !Task.isCancelled else { return }
            failure = (offset, error.localizedDescription)
        }
    }
}
