import SwiftUI

struct AurralAlbumShortcut: View {
    let source: AurralAlbumSource
    let client: AurralClient
    @State private var user: AurralUser?
    @State private var error: String?

    var body: some View {
        if let user {
            AurralAlbumDetailView(source: source, client: client, canRequest: user.canRequestAlbums)
        } else if let error {
            EmptyStateView(systemImage: "exclamationmark.triangle", title: LocalizedStringKey(error),
                           action: .init(label: "Retry") { self.error = nil })
        } else {
            LoadingStateView().task {
                do {
                    let account = try await client.user()
                    try Task.checkCancellation()
                    user = account
                } catch {
                    if !Task.isCancelled { self.error = error.localizedDescription }
                }
            }
        }
    }
}

struct AurralAlbumDetailView: View {
    let source: AurralAlbumSource
    let client: AurralClient
    let canRequest: Bool
    var selectedTrackID: String?

    @Environment(\.appContainer) private var container
    @State private var release: AurralReleaseGroup?
    @State private var tracks: [AurralAlbumTrack]?
    @State private var requestState: AurralAlbumRequestState?
    @State private var trackError: String?
    @State private var detailsError: String?
    @State private var statusError: String?
    @State private var confirming = false
    @State private var sending = false
    @State private var playing = false
    @State private var actionError: String?

    private var title: String { release?.title ?? source.title ?? String(localized: "Album") }
    private var requestTitle: LocalizedStringResource { AurralReleaseGroup.requestTitle(for: source.releaseType ?? release?.type) }
    private var credit: AurralReleaseGroup.Credit? {
        if let primary = release?.credits?.first, primary.artist?.id != nil { return primary }
        return source.credit ?? release?.credits?.first
    }
    private var artistName: String? { credit?.name ?? credit?.artist?.name ?? source.libraryAlbum?.artistName }
    private var artistID: String? { credit?.artist?.id ?? source.libraryAlbum?.artistMbid }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: MinidiscSpacing.l) {
                    header
                    albumAction
                    if let message = detailsError ?? statusError {
                        retry(message) { await loadAlbum() }
                    }
                    trackList
                }
                .padding(MinidiscSpacing.l)
            }
            .onChange(of: tracks?.count) {
                guard let selectedTrackID,
                      let index = tracks?.firstIndex(where: { $0.mbid == selectedTrackID }) else { return }
                proxy.scrollTo(index, anchor: .center)
            }
        }
        .navigationTitle(Text(verbatim: title))
        .navigationBarTitleDisplayModeInline()
        .task {
            async let album: Void = loadAlbum()
            async let list: Void = loadTracks()
            _ = await (album, list)
        }
        .alert(Text(requestTitle), isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button { Task { await submit() } } label: { Text("Request", tableName: "Aurral") }
        } message: { Text(verbatim: title) }
        .alert("Error", isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })) {
            Button("OK") {}
        } message: { Text(verbatim: actionError ?? "") }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: MinidiscSpacing.m) {
            Group {
                if let album = source.libraryAlbum {
                    AurralAlbumArtwork(albumID: album.id, client: client)
                } else {
                    AurralCatalogArtwork(source: release?.coverUrl ?? source.cover, symbol: "opticaldisc", client: client)
                }
            }
            .frame(width: 120, height: 120)
            .clipShape(RoundedRectangle(cornerRadius: MinidiscCornerRadius.standard))
            VStack(alignment: .leading, spacing: MinidiscSpacing.xs) {
                Text(verbatim: title).font(.minidiscDetailTitle)
                if let artistName { Text(verbatim: artistName) }
                if let year = release?.year ?? source.libraryAlbum?.releaseDate.map({ String($0.prefix(4)) }) {
                    Text(verbatim: year).font(.minidiscCaption).foregroundStyle(.secondary)
                }
                if case .inLibrary = requestState {
                    Label { Text("Already in library", tableName: "Aurral") } icon: { Image(systemName: "checkmark.circle") }
                        .font(.minidiscCaption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var albumAction: some View {
        switch requestState {
        case .inLibrary(let albumID):
            actionButton(.init("Play album", table: "Aurral"), icon: "play.fill", busy: playing) {
                Task { await playAlbum(albumID) }
            }
        case .requested:
            Label { Text("Request sent", tableName: "Aurral") } icon: { Image(systemName: "checkmark.circle") }
                .foregroundStyle(.secondary)
        case .canRequest where canRequest && artistID != nil && artistName != nil:
            actionButton(requestTitle, icon: "plus", busy: sending) { confirming = true }
        default: EmptyView()
        }
    }

    private func actionButton(_ label: LocalizedStringResource, icon: String, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                if busy { ProgressView() } else { Image(systemName: icon) }
                Text(label)
            }
            .frame(maxWidth: .infinity).padding(.vertical, MinidiscSpacing.s)
        }
        .buttonStyle(.bordered).tint(.minidiscAccent).disabled(busy)
    }

    private func playAlbum(_ id: String) async {
        guard let container, !playing else { return }
        playing = true
        defer { playing = false }
        do {
            try await container.playerService.play(preparingQueue: { [client, title, artistName, tracks] in
                try await client.playbackQueue(albumID: id, title: title, artist: artistName, metadata: tracks ?? [])
            })
        } catch {
            if !UserFacingError.isCancellation(error) { actionError = error.localizedDescription }
        }
    }

    @ViewBuilder
    private var trackList: some View {
        if let trackError {
            retry(trackError) { await loadTracks() }
        } else if let tracks {
            if tracks.isEmpty { Text("No tracks.").foregroundStyle(.secondary) }
            let discs = Dictionary(grouping: tracks.indices, by: { tracks[$0].discNumber ?? 1 })
            ForEach(discs.keys.sorted(), id: \.self) { disc in
                let indices = (discs[disc] ?? []).sorted { (tracks[$0].trackNumber ?? 0) < (tracks[$1].trackNumber ?? 0) }
                VStack(alignment: .leading, spacing: MinidiscSpacing.s) {
                    if discs.count > 1 {
                        Text(verbatim: indices.first.flatMap { tracks[$0].discTitle }.flatMap { $0.isEmpty ? nil : $0 }
                             ?? String(localized: "Disc \(disc)", table: "Aurral")).font(.minidiscShelfTitle)
                    } else { Text("Tracks").font(.minidiscShelfTitle) }
                    ForEach(indices, id: \.self) { index in
                        trackRow(tracks[index]).id(index)
                        if index != indices.last { Divider() }
                    }
                }
            }
        } else { ProgressView().frame(maxWidth: .infinity) }
    }

    private func trackRow(_ track: AurralAlbumTrack) -> some View {
        HStack(spacing: MinidiscSpacing.m) {
            Text(verbatim: track.trackNumber.flatMap { $0 > 0 ? String($0) : nil } ?? "–")
                .monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 24, alignment: .trailing)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: track.title).font(.minidiscCellTitle)
                if let credits = track.artistNames, !credits.isEmpty, credits != artistName {
                    Text(verbatim: credits).font(.minidiscCaption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: MinidiscSpacing.s)
            if let length = track.length, length > 0 {
                Text(Duration.seconds(length / 1000).formatted(.time(pattern: .minuteSecond)))
                    .font(.minidiscCaption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, MinidiscSpacing.xs)
        .accessibilityElement(children: .combine)
    }

    private func retry(_ message: String, action: @escaping () async -> Void) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: message).font(.minidiscCaption).foregroundStyle(.secondary)
            Button("Retry") { Task { await action() } }
        }
    }

    private func loadTracks() async {
        trackError = nil
        do {
            let result = try await client.albumTracks(for: source)
            try Task.checkCancellation()
            tracks = result
            if source.releaseID == nil, let album = source.libraryAlbum, !result.isEmpty,
               result.allSatisfy({ $0.streamPath != nil }) {
                requestState = .inLibrary(albumID: album.id)
            }
        } catch { if !Task.isCancelled { trackError = error.localizedDescription } }
    }

    private func loadAlbum() async {
        if let album = source.libraryAlbum, album.isComplete {
            requestState = .inLibrary(albumID: album.id)
            if let id = source.releaseID { await loadDetails(id) }
            return
        }
        guard let id = source.releaseID else { return }
        async let info: Void = loadDetails(id)
        async let status: Void = loadStatus(id)
        _ = await (info, status)
    }

    private func loadDetails(_ id: String) async {
        do {
            let result = try await client.releaseGroup(id: id)
            try Task.checkCancellation()
            release = result
            detailsError = nil
        } catch { if !Task.isCancelled { detailsError = error.localizedDescription } }
    }

    private func loadStatus(_ id: String) async {
        do {
            let state = try await client.albumRequestState(releaseID: id)
            try Task.checkCancellation()
            requestState = state
            statusError = nil
        } catch { if !Task.isCancelled { statusError = error.localizedDescription } }
    }

    private func submit() async {
        guard canRequest, requestState == .canRequest, !sending, let id = source.releaseID,
              let artistID, let artistName else { return }
        sending = true
        defer { sending = false }
        do {
            try await client.requestAlbum(id: id, title: title, artistMbid: artistID, artistName: artistName)
            requestState = .requested
            NotificationCenter.default.post(name: .aurralLibraryDidChange, object: client)
        } catch { actionError = error.localizedDescription }
    }
}
