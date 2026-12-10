import SwiftUI

struct AurralArtistShortcut: View {
    let name: String
    let mbid: String?
    let client: AurralClient
    @State private var artist: AurralArtist?
    @State private var user: AurralUser?
    @State private var error: String?
    @State private var busy = false
    @State private var revision = 0

    var body: some View {
        Group {
            if let artist, let user {
                AurralArtistDetailView(artist: artist, client: client, user: user)
            } else if let user, mbid.flatMap(UUID.init(uuidString:)) == nil {
                AurralArtistPicker(name: name, client: client, user: user)
            } else {
                Group {
                    if let error {
                        EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                                       action: .init(label: "Retry") { revision += 1 })
                    } else if let user {
                        ContentUnavailableView {
                            Label { Text(verbatim: name) } icon: { Image(systemName: "music.mic") }
                        } description: {
                            Text("Not in the Aurral library", tableName: "Aurral")
                        } actions: {
                            if user.canRequestArtists, let mbid {
                                Button { Task { await add(mbid) } } label: { Text("Add to Aurral", tableName: "Aurral") }
                                    .buttonStyle(.borderedProminent).disabled(busy)
                            }
                        }
                    } else { LoadingStateView() }
                }
                .navigationTitle(Text("Manage in Aurral", tableName: "Aurral"))
                .navigationBarTitleDisplayModeInline()
            }
        }
        .task(id: revision) {
            do {
                error = nil
                let account = try await client.user()
                if let mbid, UUID(uuidString: mbid) != nil { artist = try await client.libraryArtist(mbid: mbid) }
                user = account
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func add(_ id: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            artist = try await client.addArtist(mbid: id, name: name)
            NotificationCenter.default.post(name: .aurralLibraryDidChange, object: client)
        } catch { self.error = error.localizedDescription }
    }
}

private struct AurralArtistPicker: View {
    let client: AurralClient
    let user: AurralUser
    @State private var query: String
    @State private var library: [AurralArtist]?
    @State private var results: [AurralSearchItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var revision = 0

    init(name: String, client: AurralClient, user: AurralUser) {
        self.client = client
        self.user = user
        _query = State(initialValue: name)
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List {
            let local = (library ?? []).filter { !term.isEmpty && $0.artistName.localizedStandardContains(term) }
            if !local.isEmpty {
                Section("Library") {
                    ForEach(local) { item in
                        NavigationLink { AurralArtistDetailView(artist: item, client: client, user: user) } label: {
                            CoverCardMetadata(title: item.artistName, subtitle: item.mbid ?? item.id)
                        }
                    }
                }
            }
            if let error {
                Text(verbatim: error)
                Button("Retry") { revision += 1 }
            } else if loading {
                ProgressView()
            } else {
                let known = Set(local.compactMap { $0.mbid?.lowercased() })
                let choices = results.filter { !known.contains($0.id.lowercased()) && UUID(uuidString: $0.id) != nil }
                if !choices.isEmpty {
                    Section("Artists") {
                        ForEach(choices) { item in
                            NavigationLink {
                                AurralArtistShortcut(name: item.displayName, mbid: item.id, client: client)
                            } label: {
                                CoverCardMetadata(title: item.displayName, subtitle: item.disambiguation ?? item.id)
                            }
                        }
                    }
                } else if local.isEmpty && !term.isEmpty { ContentUnavailableView.search(text: term) }
            }
        }
        .searchable(text: $query)
        .navigationTitle(Text("Manage in Aurral", tableName: "Aurral"))
        .navigationBarTitleDisplayModeInline()
        .task(id: Search(term: term, revision: revision)) {
            let text = term
            error = nil
            results = []
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                if library == nil { library = try await client.artists() }
                guard !text.isEmpty else { return }
                try await Task.sleep(for: .milliseconds(300))
                let page = try await client.search(text, kind: .artist)
                try Task.checkCancellation()
                results = page
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private struct Search: Equatable { let term: String; let revision: Int }
}
