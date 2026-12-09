import SwiftUI

struct AurralView: View {
    let client: AurralClient
    @Environment(\.appContainer) private var container
    @State private var user: AurralUser?
    @State private var requests: [AurralRequest]?
    @State private var error: String?
    private var online: Bool { container?.serverState.isOnline ?? true }

    var body: some View {
        List {
            if !online {
                ContentUnavailableView { Label { Text("Offline", tableName: "Aurral") } icon: { Image(systemName: "wifi.slash") } }
            } else {
                if let user {
                    Section {
                        if user.canRequestAlbums || user.canRequestArtists {
                            NavigationLink {
                                AurralSearchView(client: client, user: user, onRequest: reload)
                            } label: {
                                Label { Text("Request music", tableName: "Aurral") } icon: { Image(systemName: "magnifyingglass") }
                            }
                        }
                        if user.canManageFlows {
                            NavigationLink {
                                AurralFlowsView(client: client)
                            } label: { Label("Flows", systemImage: "waveform.path") }
                        }
                    }
                }
                Section {
                    if let requests {
                        ForEach(requests) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: item.title)
                                if let subtitle = item.subtitle { Text(verbatim: subtitle).font(.subheadline) }
                                Text(verbatim: item.statusLabel ?? item.status).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if requests.isEmpty { Text("No requests yet", tableName: "Aurral").foregroundStyle(.secondary) }
                    } else if error == nil { ProgressView() }
                    if let error {
                        Text(verbatim: error)
                        Button("Retry") { Task { await reload() } }
                    }
                } header: { Text("Requests", tableName: "Aurral") }
            }
        }
        .navigationTitle("Aurral")
        .task(id: online) { if online { await reload() } }
        .refreshable { if online { await reload() } }
    }

    private func reload() async {
        error = nil
        do {
            user = try await client.user()
            requests = try await client.requests()
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

private struct AurralSearchView: View {
    let client: AurralClient
    let user: AurralUser
    let onRequest: () async -> Void
    @State private var query = ""
    @State private var kind: AurralSearchItem.Kind
    @State private var results: [AurralSearchItem] = []
    @State private var selected: AurralSearchItem?
    @State private var submitted: Set<String> = []
    @State private var busy = false
    @State private var searching = false
    @State private var searchError: String?
    @State private var requestError: String?

    init(client: AurralClient, user: AurralUser, onRequest: @escaping () async -> Void) {
        self.client = client
        self.user = user
        self.onRequest = onRequest
        _kind = State(initialValue: user.canRequestAlbums ? .album : .artist)
    }

    private struct Search: Hashable {
        let text: String
        let kind: AurralSearchItem.Kind
    }

    private var search: Search { Search(text: query.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind) }

    var body: some View {
        List {
            if user.canRequestAlbums && user.canRequestArtists {
                Picker("Search", selection: $kind) {
                    Text("Albums").tag(AurralSearchItem.Kind.album)
                    Text("Artists").tag(AurralSearchItem.Kind.artist)
                }.pickerStyle(.segmented)
            }
            if searching { ProgressView() }
            if let searchError { Text(verbatim: searchError) }
            if let requestError { Text(verbatim: requestError) }
            if !search.text.isEmpty, !searching, results.isEmpty, searchError == nil {
                ContentUnavailableView.search(text: query)
            }
            ForEach(results) { item in
                let added = submitted.contains(item.type.rawValue + item.id) || item.inLibrary
                Button {
                    selected = item
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(verbatim: item.displayName).foregroundStyle(.primary)
                            if let artist = item.artistName { Text(verbatim: artist).font(.caption).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        if added { Image(systemName: "checkmark") }
                        else if item.canRequest { Image(systemName: "plus.circle") }
                    }
                }
                .disabled(added || !item.canRequest || busy)
                .accessibilityValue(added ? Text("In library or requested", tableName: "Aurral") : Text(""))
            }
        }
        .navigationTitle(Text("Request music", tableName: "Aurral"))
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .task(id: search) {
            let input = search
            results = []
            searchError = nil
            searching = !input.text.isEmpty
            guard searching else { return }
            do {
                try await Task.sleep(for: .milliseconds(300))
                let page = try await client.search(input.text, kind: input.kind)
                try Task.checkCancellation()
                results = page
            } catch { if !Task.isCancelled { searchError = error.localizedDescription } }
            if !Task.isCancelled { searching = false }
        }
        .alert(Text("Request music", tableName: "Aurral"), isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { item in
            Button("Cancel", role: .cancel) {}
            Button { submit(item) } label: { Text("Request", tableName: "Aurral") }
        } message: { item in Text(verbatim: item.displayName) }
    }

    private func submit(_ item: AurralSearchItem) {
        guard !busy else { return }
        busy = true
        requestError = nil
        Task {
            defer { busy = false }
            do {
                try await client.request(item)
                submitted.insert(item.type.rawValue + item.id)
                await onRequest()
            } catch { requestError = error.localizedDescription }
        }
    }
}
