import SwiftUI

struct AurralActivityView: View {
    let client: AurralClient
    @Environment(\.scenePhase) private var scenePhase
    @State private var jobs: [AurralActivityJob]?
    @State private var selected: AurralActivityItem?
    @State private var pendingID: String?
    @State private var actionError: String?
    @State private var loadError: String?
    @State private var revision = 0

    var body: some View {
        Group {
            if let loadError {
                state {
                    EmptyStateView(systemImage: "exclamationmark.triangle", title: "Couldn't Load Queue",
                                   subtitle: LocalizedStringKey(loadError), action: .init(label: "Retry") { Task { await load() } })
                }
            } else if let jobs {
                if jobs.isEmpty {
                    state {
                        EmptyStateView(
                            systemImage: "checkmark.circle",
                            title: "Queue Empty",
                            subtitle: "No downloads need review."
                        )
                    }
                } else {
                    List(AurralActivityItem.group(jobs)) { item in
                        reviewRow(item)
                    }
                    .listStyle(.plain)
                }
            } else {
                LoadingStateView()
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayModeInline()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink { AurralHistoryView(client: client) } label: {
                    Label { Text("History", tableName: "Aurral") } icon: { Image(systemName: "clock.arrow.circlepath") }
                }
                .accessibilityIdentifier("aurral.activity.history")
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await load()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                if pendingID == nil { await load() }
            }
        }
        .refreshable { await load() }
        .sheet(item: $selected, onDismiss: { actionError = nil }) { item in
            if let current = AurralActivityItem.group(jobs ?? []).first(where: { $0.id == item.id }) {
                AurralActivityDetailSheet(item: current, pendingID: pendingID, error: actionError) { job, action in
                    Task { await resolve(job, action) }
                }
            }
        }
    }

    private func state<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { content().frame(maxWidth: .infinity).containerRelativeFrame(.vertical) }
            .scrollBounceBehavior(.always)
    }

    private func reviewRow(_ item: AurralActivityItem) -> some View {
        Button {
            actionError = nil
            selected = item
        } label: {
            HStack(spacing: MinidiscSpacing.m) {
                VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                    Text(verbatim: item.title).font(.minidiscCellTitle).lineLimit(2)
                    if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.minidiscCaption) }
                    Label {
                        if item.jobs.count > 1 {
                            Text("\(item.jobs.count) tracks")
                        } else if let reason = item.first.error, !reason.isEmpty {
                            Text(verbatim: reason)
                        } else {
                            Text("Needs review", tableName: "Aurral")
                        }
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                    .font(.minidiscCaption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.vertical, MinidiscSpacing.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func updateJobs(_ updated: [AurralActivityJob]) {
        jobs = updated
        if let selected, !AurralActivityItem.group(updated).contains(where: { $0.id == selected.id }) {
            self.selected = nil
        }
    }

    private func load() async {
        revision += 1
        let current = revision
        do {
            let result = try await client.reviewJobs()
            guard current == revision, !Task.isCancelled else { return }
            updateJobs(result)
            loadError = nil
        } catch { if current == revision && !Task.isCancelled { loadError = error.localizedDescription } }
    }

    private func resolve(_ job: AurralActivityJob, _ action: AurralActivityJob.Action) async {
        guard pendingID == nil else { return }
        pendingID = job.id
        defer { pendingID = nil }
        actionError = nil
        do {
            try await client.resolve(job, action: action)
            revision += 1
            updateJobs((jobs ?? []).filter { $0.id != job.id })
            await load()
        } catch { actionError = error.localizedDescription }
    }
}
