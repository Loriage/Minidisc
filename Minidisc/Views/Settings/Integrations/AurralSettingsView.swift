import SwiftUI

struct AurralSettingsView: View {
    let settings: AurralSettings
    @Environment(\.appContainer) private var container
    @State private var address = ""
    @State private var apiKey = ""
    @State private var headers: [CustomHeaderEntry] = []
    @State private var editingExternal = false
    @State private var busy = false
    @State private var connected = false
    @State private var feedback: String?
    @State private var username: String?
    @State private var version: String?
    @State private var statusError: String?
    @State private var confirmDisconnect = false
    @State private var loaded = false

    private var client: AurralClient? { settings.client(for: container?.serverState.activeConnectionVersion) }
    private var automatic: Bool { settings.externalURL == nil && client != nil }

    var body: some View {
        Form {
            Section {
                Text("Add Aurral as a music server to use its requests and Flows automatically. To use a separate Aurral instance, connect it here with a personal API key.", tableName: "Aurral")
                    .font(.minidiscCaption).foregroundStyle(.secondary)
                Link(destination: URL(string: "https://aurral.org")!) {
                    Text("Learn about Aurral →", tableName: "Aurral")
                }.font(.minidiscCaption)
            }
            instanceSection
            if !automatic || editingExternal { headersSection }
            if let client { statusSection(client) }
        }
        .navigationTitle("Aurral")
        .navigationBarTitleDisplayModeInline()
        .task {
            guard !loaded else { return }
            do {
                if let account = try await settings.savedAccount() {
                    address = account.url.absoluteString
                    apiKey = account.key
                    headers = (account.headers ?? [:]).sorted { $0.key < $1.key }.map { CustomHeaderEntry(key: $0.key, value: $0.value) }
                }
            } catch { feedback = error.localizedDescription }
            loaded = true
        }
        .task(id: client.map(ObjectIdentifier.init)) { await refreshStatus() }
        .refreshable { await refreshStatus() }
        .alert(Text("Disconnect Aurral?", tableName: "Aurral"), isPresented: $confirmDisconnect) {
            Button("Disconnect", role: .destructive) { Task { await disconnect() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Minidisc will forget this instance and its API key.", tableName: "Aurral") }
    }

    private var instanceSection: some View {
        Section {
            if automatic, let client {
                LabeledContent("Server") { Text(verbatim: client.baseURL.absoluteString) }
                if !editingExternal {
                    Button {
                        Task {
                            busy = true
                            await refreshStatus()
                            connected = statusError == nil
                            busy = false
                        }
                    } label: { Text("Test connection", tableName: "Aurral") }
                    .disabled(busy)
                }
                Toggle(isOn: $editingExternal) { Text("Use another instance", tableName: "Aurral") }
            }
            if !automatic || editingExternal {
                TextField("", text: $address, prompt: Text(verbatim: "https://aurral.example.com"))
                    .textContentType(.URL).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel(Text("Server URL"))
                    .accessibilityIdentifier("aurral.settings.url")
                SecureField("API key", text: $apiKey)
                    .textContentType(.password).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("aurral.settings.api-key")
                Button {
                    Task { await connect() }
                } label: {
                    HStack {
                        Text(settings.externalURL == nil ? "Connect" : "Test and Update")
                        if busy { Spacer(); ProgressView().controlSize(.small) }
                    }
                }
                .disabled(!loaded || busy || address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("aurral.settings.connect")
            }
            if let feedback {
                Label(feedback, systemImage: "exclamationmark.triangle").font(.minidiscCaption).foregroundStyle(.orange)
            } else if connected {
                Label("Connected.", systemImage: "checkmark.circle").font(.minidiscCaption).foregroundStyle(.green)
            }
        } header: { Text("Instance") }
    }

    private var headersSection: some View {
        Section {
            DisclosureGroup("Custom Headers") {
                ForEach($headers) { $row in
                    CustomHeaderRowView(key: $row.key, value: $row.value, onRemove: { headers.removeAll { $0.id == row.id } })
                }
                Button { headers.append(CustomHeaderEntry()) } label: { Label("Add Header", systemImage: "plus") }
            }
        }
    }

    private func statusSection(_ client: AurralClient) -> some View {
        Section("Status") {
            LabeledContent("Version", value: version ?? "—")
            LabeledContent("Username", value: username ?? "—")
            if let statusError { Label(statusError, systemImage: "exclamationmark.triangle").font(.minidiscCaption).foregroundStyle(.orange) }
            NavigationLink {
                AurralView(client: client).id(ObjectIdentifier(client)).navigationBarTitleDisplayModeInline()
            } label: {
                Text("Requests and Flows", tableName: "Aurral")
            }
            if settings.externalURL != nil {
                Button("Disconnect", role: .destructive) { confirmDisconnect = true }.disabled(busy)
            }
        }
    }

    private func refreshStatus() async {
        version = nil
        username = nil
        statusError = nil
        guard let client else { return }
        do {
            async let fetchedVersion = client.serverVersion()
            async let fetchedAccount = client.currentUser()
            let status = try await (fetchedVersion, fetchedAccount)
            guard !Task.isCancelled, self.client === client else { return }
            version = status.0
            username = status.1.username
        } catch { if !Task.isCancelled, self.client === client { statusError = error.localizedDescription } }
    }

    private func connect() async {
        guard !busy else { return }
        busy = true
        connected = false
        feedback = nil
        defer { busy = false }
        do {
            var values: [String: String] = [:]
            for row in headers {
                let key = row.key.trimmingCharacters(in: .whitespaces)
                let value = row.value.trimmingCharacters(in: .whitespaces)
                if !key.isEmpty || !value.isEmpty { values[key] = value }
            }
            try await settings.connect(url: address, apiKey: apiKey, headers: values)
            connected = true
        } catch { feedback = error.localizedDescription }
    }

    private func disconnect() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await settings.disconnect()
            address = ""
            apiKey = ""
            headers = []
            editingExternal = false
            connected = false
            feedback = nil
        } catch { feedback = error.localizedDescription }
    }
}
