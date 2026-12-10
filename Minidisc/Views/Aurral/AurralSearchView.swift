import SwiftUI

struct AurralSearchView: View {
    let client: AurralClient
    let user: AurralUser
    let onRequest: () async -> Void
    @Environment(\.appContainer) private var container
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var kind: AurralSearchItem.Kind
    @State private var results: [AurralSearchItem] = []
    @State private var selected: AurralSearchItem?
    @State private var sending = false
    @State private var searching = false
    @State private var error: String?

    private struct Search: Hashable {
        let text: String
        let kind: AurralSearchItem.Kind
    }

    init(client: AurralClient, user: AurralUser, onRequest: @escaping () async -> Void) {
        self.client = client
        self.user = user
        self.onRequest = onRequest
        _kind = State(initialValue: user.canRequestAlbums ? .album : .artist)
    }

    private var input: Search { .init(text: query.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind) }

    var body: some View {
        VStack {
            if user.canRequestAlbums && user.canRequestArtists {
                Picker("Search", selection: $kind) {
                    Text("Albums").tag(AurralSearchItem.Kind.album)
                    Text("Artists").tag(AurralSearchItem.Kind.artist)
                }.pickerStyle(.segmented).padding(.horizontal)
            }
            if let error {
                EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                               action: .init(label: "Retry") { Task { await search(input) } })
            } else if searching || sending {
                LoadingStateView()
            } else if input.text.isEmpty {
                ContentUnavailableView { Label { Text("Request music", tableName: "Aurral") } icon: { Image(systemName: "magnifyingglass") } }
            } else if results.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                ScrollView {
                    LazyVGrid(columns: AurralArtwork.columns, spacing: MinidiscSpacing.l) {
                        ForEach(results) { item in
                            Button { selected = item } label: {
                                AurralCatalogCell(grid: true, name: item.displayName, detail: item.artistName) {
                                    AurralSearchArtwork(item: item, client: client)
                                        .overlay(alignment: .topTrailing) {
                                            if item.inLibrary {
                                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, .green).padding(6)
                                            }
                                        }
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(item.inLibrary || !item.canRequest)
                            .accessibilityValue(item.inLibrary ? Text("In library or requested", tableName: "Aurral") : Text(""))
                        }
                    }.padding(MinidiscSpacing.l)
                }
            }
        }
        .navigationTitle(Text("Request music", tableName: "Aurral"))
        .navigationBarTitleDisplayModeInline()
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { dismiss() }.tint(.primary).disabled(sending)
                    .accessibilityIdentifier("aurral.search.close")
            }
        }
        .interactiveDismissDisabled(sending)
        .task(id: input) { await search(input) }
        .alert(Text("Request music", tableName: "Aurral"), isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { item in
            Button("Cancel", role: .cancel) {}
            Button { Task { await submit(item) } } label: { Text("Request", tableName: "Aurral") }
        } message: { item in Text(verbatim: item.displayName) }
    }

    private func search(_ request: Search) async {
        results = []
        error = nil
        searching = !request.text.isEmpty
        guard searching else { return }
        defer { if !Task.isCancelled, request == input { searching = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let page = try await client.search(request.text, kind: request.kind)
            if !Task.isCancelled, input == request { results = page }
        } catch { if !Task.isCancelled, input == request { self.error = error.localizedDescription } }
    }

    private func submit(_ item: AurralSearchItem) async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        do {
            try await client.request(item)
            container?.toastService.showSuccess(String(localized: "Request sent", table: "Aurral"))
            dismiss()
            await onRequest()
        } catch { self.error = error.localizedDescription }
    }
}
