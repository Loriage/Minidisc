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
                        ContentUnavailableView {
                            Label { Text("Nothing needs your attention", tableName: "Aurral") } icon: { Image(systemName: "checkmark.circle") }
                        }
                    }
                } else {
                    let items = AurralActivityItem.group(jobs)
                    List {
                        section(.init("Needs review", table: "Aurral"), items: items.filter { $0.first.issue == .review })
                        section(.init("Missing", table: "Aurral"), items: items.filter { $0.first.issue == .missing })
                    }
                    .listStyle(.plain)
                }
            } else {
                LoadingStateView()
            }
        }
        .navigationTitle("Activity")
        .navigationBarTitleDisplayModeInline()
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
            NavigationStack {
                List {
                    if let actionError {
                        Label(actionError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    ForEach(AurralActivityItem.group(jobs ?? []).first { $0.id == item.id }?.jobs ?? []) { job in
                        VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                            Text(verbatim: job.trackName).font(.minidiscCellTitle)
                            if let reason = job.error, !reason.isEmpty {
                                Text(verbatim: reason).font(.minidiscCaption).foregroundStyle(.secondary)
                            }
                            HStack {
                                if job.issue == .review {
                                    Button { Task { await resolve(job, .approve) } } label: { Text("Approve", tableName: "Aurral") }
                                    Button(role: .destructive) { Task { await resolve(job, .deny) } } label: { Text("Reject", tableName: "Aurral") }
                                } else {
                                    Button { Task { await resolve(job, .search) } } label: { Text("Search again", tableName: "Aurral") }
                                }
                                if pendingID == job.id { ProgressView() }
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(pendingID != nil)
                        .padding(.vertical, MinidiscSpacing.xs)
                    }
                }
                .navigationTitle(Text(verbatim: item.title))
                .navigationBarTitleDisplayModeInline()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { selected = nil } } }
            }
        }
    }

    private func state<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView { content().frame(maxWidth: .infinity).containerRelativeFrame(.vertical) }
            .scrollBounceBehavior(.always)
    }

    @ViewBuilder
    private func section(_ title: LocalizedStringResource, items: [AurralActivityItem]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    Button {
                        actionError = nil
                        selected = item
                    } label: {
                        HStack(spacing: MinidiscSpacing.m) {
                            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                                Text(verbatim: item.title).font(.minidiscCellTitle).lineLimit(2)
                                if !item.subtitle.isEmpty { Text(verbatim: item.subtitle).font(.minidiscCaption) }
                                if item.jobs.count > 1 {
                                    Label { Text("\(item.jobs.count) tracks") } icon: { Image(systemName: "exclamationmark.triangle.fill") }
                                        .font(.minidiscCaption).foregroundStyle(.orange)
                                } else if let reason = item.first.error, !reason.isEmpty {
                                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                                        .font(.minidiscCaption).foregroundStyle(.orange).lineLimit(2)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, MinidiscSpacing.xs)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } header: { Text(title) }
        }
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
            let result = try await client.activityJobs()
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
            if action != .search { await load() }
        } catch { actionError = error.localizedDescription }
    }
}
