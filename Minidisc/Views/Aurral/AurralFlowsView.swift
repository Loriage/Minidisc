import SwiftUI

struct AurralFlowsView: View {
    private enum Editor: Identifiable {
        case create(templateID: String?), edit(AurralFlow)
        var id: String {
            switch self {
            case .create(let templateID): "create/" + (templateID ?? "")
            case .edit(let flow): "edit/" + flow.id
            }
        }
    }

    let client: AurralClient
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var flows: [AurralFlow]?
    @State private var templates: [AurralFlowTemplate]?
    @State private var discovery = AurralPlaylistDiscovery()
    @State private var templateError: String?
    @State private var revision = 0
    @State private var editor: Editor?
    @State private var deleting: AurralFlow?
    @State private var error: String?
    @State private var pending = false
    @State private var queued: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: MinidiscSpacing.xl) {
                if let error { retryMessage(error) }
                if let flows {
                    if flows.isEmpty {
                        ContentUnavailableView {
                            Label { Text("No Flows yet", tableName: "Aurral") } icon: { Image(systemName: "music.note.list") }
                        } actions: {
                            Button { editor = .create(templateID: nil) } label: { Text("Create Flow", tableName: "Aurral") }
                        }
                    } else {
                        shelf(.init("Your Flows", table: "Aurral"), items: flows) { flow in
                            flowCard(flow)
                        }
                    }
                    if let templates {
                        let suggestions = templates.filter { template in
                            !flows.contains { flow in
                                if let preset = flow.discoverPresetId { return preset == template.id }
                                return flow.name.caseInsensitiveCompare(template.name) == .orderedSame
                            }
                        }
                        if !suggestions.isEmpty {
                            shelf(.init("Suggested Flows", table: "Aurral"), items: suggestions) { template in
                                Button { editor = .create(templateID: template.id) } label: {
                                    AurralCatalogCell(grid: true, name: template.name, detail: template.description) {
                                        AurralCatalogArtwork(source: template.artworkUrl, symbol: "music.note.list", client: client)
                                    }
                                }
                            }
                        }
                    }
                    if let templateError { retryMessage(templateError) }
                } else if error == nil {
                    ProgressView().frame(maxWidth: .infinity)
                }
                AurralPlaylistDiscoveryView(client: client, discovery: discovery)
            }
            .padding(.vertical, MinidiscSpacing.l)
        }
        .scrollBounceBehavior(.always, axes: .vertical)
        .disabled(pending)
        .navigationTitle("Flows")
        .navigationBarTitleDisplayModeInline()
        .toolbar {
            Button { editor = .create(templateID: nil) } label: {
                Label { Text("Create Flow", tableName: "Aurral") } icon: { Image(systemName: "plus") }
            }
        }
        .task { await loadPage() }
        .refreshable { await loadPage() }
        .sheet(item: $editor) { selection in
            NavigationStack {
                switch selection {
                case .create(let id):
                    AurralCreateFlow(client: client, templates: templates, templateID: id) { await reload() }
                case .edit(let flow): AurralEditFlow(client: client, flow: flow) { await reload() }
                }
            }
        }
        .alert(Text("Delete Flow?", tableName: "Aurral"), isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { flow in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { mutate { try await client.deleteFlow(id: flow.id) } }
        } message: { flow in Text(verbatim: flow.name) }
    }

    private func shelf<Item: Identifiable, Card: View>(_ title: LocalizedStringResource, items: [Item],
                                                        @ViewBuilder card: @escaping (Item) -> Card) -> some View {
        MinidiscShelf {
            MinidiscCarouselHeader(title, showsChevron: false)
                .accessibilityAddTraits(.isHeader)
        } content: {
            ForEach(items) { item in
                card(item).frame(width: dynamicTypeSize.isAccessibilitySize ? 260 : 160, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
    }

    private func flowCard(_ flow: AurralFlow) -> some View {
        var artwork = client.baseURL.appending(components: "api", "playlists", "artwork", flow.id)
            .appending(queryItems: [URLQueryItem(name: "w", value: "512")])
        if let revision = flow.artworkRevision {
            artwork.append(queryItems: [URLQueryItem(name: "v", value: String(revision))])
        }
        let schedule = flow.enabled ? String(localized: "Scheduled", table: "Aurral")
                                    : String(localized: "Schedule paused", table: "Aurral")
        return ZStack(alignment: .topTrailing) {
            Button { editor = .edit(flow) } label: {
                VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                    AurralCatalogCell(grid: true, name: flow.name, detail: schedule) {
                        AurralCatalogArtwork(source: artwork.absoluteString, symbol: "music.note.list", client: client)
                    }
                    if queued == flow.id {
                        Text("Generation queued", tableName: "Aurral").font(.minidiscCaption).foregroundStyle(.secondary)
                    }
                }
            }
            Menu {
                Button { editor = .edit(flow) } label: { Label("Edit", systemImage: "pencil") }
                Button { mutate { try await client.setEnabled(!flow.enabled, id: flow.id) } } label: {
                    Text(flow.enabled ? "Pause schedule" : "Enable schedule", tableName: "Aurral")
                }
                Button {
                    mutate {
                        try await client.generateFlow(id: flow.id)
                        queued = flow.id
                    }
                } label: { Text("Generate now", tableName: "Aurral") }
                Button("Delete", role: .destructive) { deleting = flow }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .background(.regularMaterial, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Flow actions", tableName: "Aurral"))
            .accessibilityHint(Text(verbatim: flow.name))
        }
    }

    private func retryMessage(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
            Text(verbatim: message)
            Button("Retry") { Task { await reload() } }
        }
        .padding(.horizontal, MinidiscSpacing.l)
    }

    private func loadPage() async {
        async let flowData: Void = reload()
        async let playlists: Void = discovery.load(using: client)
        _ = await (flowData, playlists)
    }

    private func reload() async {
        revision += 1
        let current = revision
        async let availableTemplates = client.templates()
        do {
            let updated = try await client.flows()
            guard current == revision, !Task.isCancelled else { return }
            flows = updated
            error = nil
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            self.error = error.localizedDescription
        }
        do {
            let updated = try await availableTemplates
            guard current == revision, !Task.isCancelled else { return }
            templates = updated
            templateError = nil
        } catch {
            guard current == revision, !Task.isCancelled else { return }
            templateError = error.localizedDescription
        }
    }

    private func mutate(_ action: @escaping @MainActor () async throws -> Void) {
        guard !pending else { return }
        pending = true
        Task {
            defer { pending = false }
            do {
                try await action()
                await reload()
            } catch { self.error = error.localizedDescription }
        }
    }
}

private struct AurralCreateFlow: View {
    let client: AurralClient
    let onSave: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var templates: [AurralFlowTemplate]?
    @State private var selection: String?
    @State private var name = ""
    @State private var error: String?
    @State private var saving = false

    init(client: AurralClient, templates: [AurralFlowTemplate]?, templateID: String?, onSave: @escaping () async -> Void) {
        self.client = client
        self.onSave = onSave
        _templates = State(initialValue: templates)
        _selection = State(initialValue: templateID ?? templates?.first?.id)
    }

    var body: some View {
        Form {
            Section {
                if let templates {
                    ForEach(templates) { item in
                        Button {
                            selection = item.id
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(verbatim: item.name)
                                    if let detail = item.description { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if selection == item.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityAddTraits(selection == item.id ? .isSelected : [])
                    }
                    if templates.isEmpty { Text("No templates available", tableName: "Aurral") }
                } else if error == nil { ProgressView() }
            } header: { Text("Template", tableName: "Aurral") }
            TextField("Name", text: $name, prompt: Text(verbatim: templates?.first { $0.id == selection }?.name ?? ""))
            if let error {
                Text(verbatim: error)
                if templates == nil { Button("Retry") { Task { await loadTemplates() } } }
            }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationTitle(Text("Create Flow", tableName: "Aurral"))
        .navigationBarTitleDisplayModeInline()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    guard let selection, !saving else { return }
                    saving = true
                    Task {
                        defer { saving = false }
                        do {
                            try await client.createFlow(name: name, templateID: selection)
                            dismiss()
                            await onSave()
                        } catch { self.error = error.localizedDescription }
                    }
                } label: { Text("Create", tableName: "Aurral") }
                .disabled(selection == nil || saving)
            }
        }
        .task { if templates == nil { await loadTemplates() } }
    }

    private func loadTemplates() async {
        do {
            templates = try await client.templates()
            selection = templates?.first?.id
            error = nil
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct AurralEditFlow: View {
    let client: AurralClient
    let flow: AurralFlow
    let onSave: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @State private var name: String
    @State private var size: Int
    @State private var days: Set<Int>
    @State private var time: Date
    @State private var saving = false
    @State private var error: String?

    private static let clock: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    init(client: AurralClient, flow: AurralFlow, onSave: @escaping () async -> Void) {
        self.client = client
        self.flow = flow
        self.onSave = onSave
        _name = State(initialValue: flow.name)
        _size = State(initialValue: flow.size)
        _days = State(initialValue: Set(flow.scheduleDays))
        let parts = flow.scheduleTime.split(separator: ":").compactMap { Int($0) }
        let date = Self.clock.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: parts.first, minute: parts.last))
        _time = State(initialValue: date ?? Date(timeIntervalSinceReferenceDate: 0))
    }

    var body: some View {
        Form {
            TextField("Name", text: $name)
            LabeledContent {
                TextField("Tracks", value: $size, format: .number)
                    .keyboardType(.numberPad).multilineTextAlignment(.trailing)
            } label: { Text("Tracks") }
            Section {
                ForEach(0..<7) { index in
                    let day = (calendar.firstWeekday - 1 + index) % 7
                    Toggle(calendar.weekdaySymbols[day], isOn: Binding(
                        get: { days.contains(day) },
                        set: { if $0 { days.insert(day) } else { days.remove(day) } }
                    ))
                }
                DatePicker(selection: $time, displayedComponents: .hourAndMinute) {
                    Text("Server time", tableName: "Aurral")
                }.environment(\.timeZone, .gmt)
            } header: { Text("Schedule", tableName: "Aurral") }
            if let error { Text(verbatim: error) }
        }
        .disabled(saving)
        .interactiveDismissDisabled(saving)
        .navigationTitle(Text(verbatim: flow.name))
        .navigationBarTitleDisplayModeInline()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }.disabled(saving || days.isEmpty || size < 1 || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        let hhmm = String(format: "%02d:%02d", Self.clock.component(.hour, from: time), Self.clock.component(.minute, from: time))
        let changes = AurralFlowEdit(name: name.trimmingCharacters(in: .whitespacesAndNewlines), size: size,
                                     scheduleDays: days.sorted(), scheduleTime: hhmm)
        Task {
            defer { saving = false }
            do {
                try await client.editFlow(id: flow.id, changes: changes)
                dismiss()
                await onSave()
            } catch { self.error = error.localizedDescription }
        }
    }
}
