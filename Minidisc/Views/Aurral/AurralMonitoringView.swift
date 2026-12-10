import SwiftUI

struct AurralMonitoringView: View {
    let mbid: String
    let client: AurralClient
    let onSave: (Bool) -> Void
    @State private var initial: AurralMonitoring?
    @State private var error: String?

    var body: some View {
        Group {
            if let initial {
                AurralMonitoringEditor(mbid: mbid, client: client, initial: initial, onSave: onSave)
            } else if let error {
                EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                               action: .init(label: "Retry") { Task { await load() } })
            } else { LoadingStateView() }
        }
        .navigationTitle(Text("Monitoring settings", tableName: "Aurral"))
        .navigationBarTitleDisplayModeInline()
        .task { await load() }
    }

    private func load() async {
        do {
            var state = try await client.monitoring(mbid: mbid)
            state.rules = state.rules ?? state.defaultRules
            initial = state
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct AurralMonitoringEditor: View {
    let mbid: String
    let client: AurralClient
    let initial: AurralMonitoring
    let onSave: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: AurralMonitoring
    @State private var plan: AurralMonitoringPlan?
    @State private var previewed: AurralMonitoring?
    @State private var previewError: String?
    @State private var previewRevision = 0
    @State private var exclusions: [AurralExclusion] = []
    @State private var exclusionsError: String?
    @State private var saveError: String?
    @State private var busy = false

    init(mbid: String, client: AurralClient, initial: AurralMonitoring, onSave: @escaping (Bool) -> Void) {
        self.mbid = mbid
        self.client = client
        self.initial = initial
        self.onSave = onSave
        _draft = State(initialValue: initial)
    }

    private struct PreviewInput: Equatable {
        let draft: AurralMonitoring
        let revision: Int
    }

    var body: some View {
        Form {
            Section {
                Toggle("Monitored", isOn: $draft.monitored)
                if draft.monitored {
                    Toggle(isOn: $draft.useDefault) { Text("Use server defaults", tableName: "Aurral") }
                }
            }
            if draft.monitored {
                if !draft.useDefault, let rules = Binding($draft.rules) { ruleFields(rules) }
                Section {
                    if !draft.canSave {
                        Text("Choose releases or top tracks to monitor.", tableName: "Aurral")
                    } else if let previewError {
                        Text(verbatim: previewError)
                        Button("Retry") { previewRevision += 1 }
                    } else if previewed == draft, let plan {
                        planRows(plan)
                    } else { ProgressView() }
                } header: { Text("Download preview", tableName: "Aurral") }
            }
            if !exclusions.isEmpty || exclusionsError != nil {
                Section {
                    if let exclusionsError {
                        Text(verbatim: exclusionsError)
                        Button("Retry") { Task { await loadExclusions() } }
                    }
                    ForEach(exclusions) { item in
                        HStack {
                            Text(verbatim: item.title)
                            Spacer()
                            Button { Task { await allow(item) } } label: { Text("Allow again", tableName: "Aurral") }
                        }
                    }
                } header: { Text("Excluded from monitoring", tableName: "Aurral") }
            }
            if let saveError { Text(verbatim: saveError).foregroundStyle(.secondary) }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(busy || draft == initial || !draft.canSave || (draft.monitored && previewed != draft))
            }
        }
        .disabled(busy)
        .task { await loadExclusions() }
        .task(id: PreviewInput(draft: draft, revision: previewRevision)) { await preview(draft) }
    }

    @ViewBuilder
    private func ruleFields(_ rules: Binding<AurralMonitorRules>) -> some View {
        Section {
            Picker(selection: rules.catalog) {
                ForEach(["all", "since", "latest", "none"], id: \.self) { Text(optionLabel($0), tableName: "Aurral").tag($0) }
            } label: { Text("Back catalogue", tableName: "Aurral") }
            if rules.wrappedValue.catalog == "since" {
                let year = Calendar(identifier: .gregorian).component(.year, from: Date())
                Picker(selection: rules.sinceYear) {
                    ForEach((1900...(year + 1)).reversed(), id: \.self) { Text(verbatim: String($0)).tag(Optional($0)) }
                } label: { Text("Since year", tableName: "Aurral") }
                .onAppear { if rules.wrappedValue.sinceYear == nil { rules.wrappedValue.sinceYear = year } }
            } else if rules.wrappedValue.catalog == "latest" {
                Stepper(value: rules.latestCount, in: 1...10) {
                    LabeledContent { Text(rules.wrappedValue.latestCount.formatted()) } label: { Text("Latest releases", tableName: "Aurral") }
                }
            }
            Toggle(isOn: rules.newReleases) { Text("New releases", tableName: "Aurral") }
            Stepper(value: rules.topTracks, in: 0...50) {
                LabeledContent { Text(rules.wrappedValue.topTracks.formatted()) } label: { Text("Top tracks", tableName: "Aurral") }
            }
        }
        Section {
            ForEach(["album", "ep", "single"], id: \.self) { selectionRow($0, selection: rules.types) }
            ForEach(["live", "compilation", "soundtrack", "remix", "demo", "dj-mix", "mixtape/street"], id: \.self) {
                selectionRow($0, selection: rules.extraTypes)
            }
            Picker(selection: rules.edition) {
                ForEach(["standard", "expanded"], id: \.self) { Text(optionLabel($0), tableName: "Aurral").tag($0) }
            } label: { Text("Edition", tableName: "Aurral") }
        } header: { Text("Release types", tableName: "Aurral") }
    }

    private func selectionRow(_ value: String, selection: Binding<[String]>) -> some View {
        Toggle(isOn: Binding(get: { selection.wrappedValue.contains(value) }, set: { enabled in
            if enabled { selection.wrappedValue.append(value) }
            else { selection.wrappedValue.removeAll { $0 == value } }
        })) { Text(optionLabel(value), tableName: "Aurral") }
    }

    private func optionLabel(_ value: String) -> LocalizedStringKey {
        switch value {
        case "all": "Everything"
        case "since": "Since a year"
        case "latest": "Latest releases"
        case "none": "None"
        case "album": "Albums"
        case "ep": "EPs"
        case "single": "Singles"
        case "live": "Live recordings"
        case "compilation": "Compilations"
        case "soundtrack": "Soundtracks"
        case "remix": "Remixes"
        case "demo": "Demos"
        case "dj-mix": "DJ mixes"
        case "mixtape/street": "Mixtapes"
        case "standard": "Standard"
        default: "Expanded"
        }
    }

    @ViewBuilder
    private func planRows(_ plan: AurralMonitoringPlan) -> some View {
        let downloads = (plan.releases ?? []) + (plan.topTracks ?? [])
        if downloads.isEmpty { Text("Nothing to download now", tableName: "Aurral") }
        ForEach(downloads.indices, id: \.self) { i in Text(verbatim: downloads[i].title) }
        let skipped = (plan.skipped ?? []) + (plan.skippedTracks ?? [])
        if !skipped.isEmpty {
            DisclosureGroup {
                ForEach(skipped.indices, id: \.self) { i in
                    VStack(alignment: .leading) {
                        Text(verbatim: skipped[i].title)
                        if let reason = skipped[i].reason {
                            Text(skipReason(reason), tableName: "Aurral").font(.minidiscCaption).foregroundStyle(.secondary)
                        }
                    }
                }
            } label: { Text("Skipped", tableName: "Aurral") }
        }
        if let message = plan.topTracksError { Text(verbatim: message).foregroundStyle(.secondary) }
    }

    private func skipReason(_ raw: String) -> LocalizedStringKey {
        switch raw {
        case "complete", "in_library": "Already in library"
        case "covered": "Covered by another release"
        case "excluded": "Excluded from monitoring"
        case "unmonitored": "Not monitored"
        case "metadata_unavailable": "Tracklist unavailable"
        case "on_release": "Included on a release above"
        case "queued": "Already queued"
        default: "Skipped"
        }
    }

    private func preview(_ value: AurralMonitoring) async {
        previewed = nil
        previewError = nil
        guard value.monitored && value.canSave else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = try await client.previewMonitoring(value, mbid: mbid)
            try Task.checkCancellation()
            plan = result
            previewed = value
        } catch { if !Task.isCancelled { previewError = error.localizedDescription } }
    }

    private func loadExclusions() async {
        do {
            exclusions = try await client.exclusions(mbid: mbid)
            exclusionsError = nil
        } catch { if !Task.isCancelled { exclusionsError = error.localizedDescription } }
    }

    private func allow(_ item: AurralExclusion) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.allowAgain(item)
            exclusions.removeAll { $0.id == item.id }
            previewed = nil
            previewRevision += 1
            exclusionsError = nil
        } catch { exclusionsError = error.localizedDescription }
    }

    private func save() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await client.saveMonitoring(draft, mbid: mbid)
            onSave(draft.monitored)
            dismiss()
        } catch { saveError = error.localizedDescription }
    }
}
