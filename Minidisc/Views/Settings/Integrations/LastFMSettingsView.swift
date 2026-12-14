import SwiftUI

struct LastFMSettingsView: View {
    @Bindable var service: LastFMService
    @Environment(\.openURL) private var openURL
    @State private var apiKey = ""
    @State private var secret = ""
    @State private var authorization: LastFMAuthorization?
    @State private var busy = false
    @State private var message: String?
    @State private var confirmDisconnect = false

    var body: some View {
        Form {
            IntegrationAboutSection(
                title: Text("About Last.fm", tableName: "LastFM"),
                summary: Text("Last.fm keeps a history of the music you listen to. Minidisc can scrobble your plays and show the current track on your Last.fm profile.", tableName: "LastFM"),
                linkLabel: Text("Visit Last.fm →", tableName: "LastFM"),
                url: MinidiscURLs.lastFM
            )
            if service.isLoading {
                ProgressView()
            } else if service.failedToLoad {
                Text("Couldn’t read your Last.fm account from Keychain.", tableName: "LastFM")
                Button {
                    Task { await service.loadPersistedState() }
                } label: {
                    Text("Try again", tableName: "LastFM")
                }
            } else {
                if let username = service.username {
                    LabeledContent {
                        Text(verbatim: username)
                    } label: {
                        Text("Account", tableName: "LastFM")
                    }
                }
                if let authorization {
                    approvalSection(authorization)
                } else if service.username == nil {
                    credentialsSection
                } else if service.requiresReauthorization {
                    Section {
                        actionButton(Text("Reconnect to Last.fm", tableName: "LastFM")) {
                            try await authorize(keys: nil)
                        }
                    } footer: {
                        Text("Your session is no longer valid. Reconnect to resume syncing.", tableName: "LastFM")
                    }
                }
                if let message {
                    Text(message).foregroundStyle(.red)
                }
                if service.username != nil {
                    sharingSection
                    if service.pendingCount > 0 { queueSection }
                    Button(role: .destructive) {
                        confirmDisconnect = true
                    } label: {
                        Text("Disconnect Last.fm", tableName: "LastFM")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .disabled(busy)
        .navigationTitle(Text(verbatim: "Last.fm"))
        .alert(Text("Disconnect Last.fm?", tableName: "LastFM"), isPresented: $confirmDisconnect) {
            Button(role: .cancel) { } label: { Text("Cancel", tableName: "LastFM") }
            Button(role: .destructive) {
                perform {
                    try await service.disconnect()
                    clearCredentials()
                }
            } label: {
                Text("Disconnect", tableName: "LastFM")
            }
        } message: {
            Text("This removes your credentials and any unsent scrobbles from this device.", tableName: "LastFM")
        }
    }

    private var credentialsSection: some View {
        Section {
            Link(destination: URL(string: "https://www.last.fm/api/account/create")!) {
                Text("Get a Last.fm API key", tableName: "LastFM")
            }
            TextField(text: $apiKey) { Text("API key", tableName: "LastFM") }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("lastfm.apiKey")
            SecureField(text: $secret) { Text("Shared secret", tableName: "LastFM") }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("lastfm.secret")
            actionButton(Text("Connect to Last.fm", tableName: "LastFM")) {
                try await authorize(keys: keys)
            }
            .disabled(keys.apiKey.isEmpty || keys.secret.isEmpty)
            .accessibilityIdentifier("lastfm.connect")
        } footer: {
            Text("Use your own API key and shared secret. Authorize Minidisc on Last.fm, then return here. Your credentials are saved in Keychain.", tableName: "LastFM")
        }
    }

    private var keys: LastFMKeys {
        LastFMKeys(apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                   secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func approvalSection(_ pending: LastFMAuthorization) -> some View {
        Section {
            Text("Approve access on Last.fm, then finish connecting here.", tableName: "LastFM")
            actionButton(Text("Finish connecting", tableName: "LastFM")) {
                try await service.finishAuthorization(pending)
                clearCredentials()
            }
            Link(destination: pending.url) { Text("Open Last.fm again", tableName: "LastFM") }
            Button {
                authorization = nil
                message = nil
            } label: {
                Text("Cancel", tableName: "LastFM")
            }
        }
    }

    private var sharingSection: some View {
        Section {
            Toggle(isOn: $service.scrobblingEnabled) {
                Text("Scrobble tracks", tableName: "LastFM")
            }
            Toggle(isOn: $service.nowPlayingEnabled) {
                Text("Share Now Playing", tableName: "LastFM")
            }
        } footer: {
            Text("Scrobbling adds your plays to Last.fm. Leave it off if your music server already scrobbles there. Now Playing shares the current track while you listen.", tableName: "LastFM")
        }
    }

    private var queueSection: some View {
        Section {
            LabeledContent {
                Text(service.pendingCount, format: .number)
            } label: {
                Text("Pending scrobbles", tableName: "LastFM")
            }
            if !service.requiresReauthorization {
                actionButton(Text("Sync now", tableName: "LastFM")) {
                    await service.flushOfflineQueue()
                }
            }
        } footer: {
            Text("Minidisc retries when you’re online. Turning off scrobbling clears pending plays.", tableName: "LastFM")
        }
    }

    private func actionButton(_ title: Text, action: @escaping @MainActor () async throws -> Void) -> some View {
        Button {
            perform(action)
        } label: {
            HStack {
                title
                if busy {
                    Spacer()
                    ProgressView().controlSize(.small)
                }
            }
        }
        .disabled(!service.isOnline)
    }

    private func authorize(keys: LastFMKeys?) async throws {
        let pending = try await service.beginAuthorization(keys: keys)
        authorization = pending
        openURL(pending.url)
    }

    private func clearCredentials() {
        authorization = nil
        apiKey = ""
        secret = ""
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                try await action()
            } catch LastFMError.api(14) {
                message = String(localized: "Approve access on Last.fm first, then try again.", table: "LastFM")
            } catch LastFMError.api(4), LastFMError.api(15) {
                authorization = nil
                message = String(localized: "Authorization expired. Connect again to start over.", table: "LastFM")
            } catch LastFMError.api(10), LastFMError.api(13), LastFMError.api(26) {
                authorization = nil
                message = String(localized: "Check your Last.fm API key and shared secret.", table: "LastFM")
            } catch is MinidiscError {
                authorization = nil
                message = String(localized: "Couldn’t update your Last.fm account in Keychain.", table: "LastFM")
            } catch {
                message = String(localized: "Couldn’t reach Last.fm. Try again later.", table: "LastFM")
            }
        }
    }
}
