import SwiftUI

struct AurralSettingsView: View {
    let settings: AurralSettings
    @Environment(\.appContainer) private var container
    @State private var address = ""
    @State private var apiKey = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text("Add Aurral as a music server to use its requests and Flows automatically. To use a separate Aurral instance, connect it here with a personal API key.", tableName: "Aurral")
            }
            if let client = settings.client(for: container?.serverState.activeConnectionVersion) {
                NavigationLink {
                    AurralView(client: client).id(ObjectIdentifier(client))
                } label: {
                    Text("Requests and Flows", tableName: "Aurral")
                }
            }
            if let url = settings.externalURL {
                Section {
                    Text(verbatim: url.absoluteString)
                    Button("Disconnect", role: .destructive) {
                        perform { try await settings.disconnect() }
                    }
                }
            } else {
                Section {
                    TextField("Server URL", text: $address)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField(text: $apiKey) { Text("API key", tableName: "Aurral") }
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Connect") {
                        perform {
                            try await settings.connect(url: address, apiKey: apiKey)
                            apiKey = ""
                        }
                    }
                    .disabled(address.isEmpty || apiKey.isEmpty)
                }
            }
            if busy { ProgressView() }
            if let error { Text(verbatim: error).foregroundStyle(.secondary) }
        }
        .disabled(busy)
        .navigationTitle("Aurral")
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do { try await action() } catch { self.error = error.localizedDescription }
        }
    }
}
