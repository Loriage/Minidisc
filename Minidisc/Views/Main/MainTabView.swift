import SwiftUI

struct MainTabView: View {
    @Environment(\.appContainer) private var container
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @SceneStorage("minidisc.searchText") private var searchText = ""
    @State private var searchPath = NavigationPath()
    @State private var homePath = NavigationPath()
    @State private var libraryPath = NavigationPath()
    @State private var discoverPath = NavigationPath()
    @SceneStorage("minidisc.selectedTab") private var selectedTab: AppTab = .home
    @State private var playerPresentation = PlayerContainerConfiguration()
    @State private var albumNavigation = PlayerAlbumNavigation()
    @State private var playlistAddition = PlaylistAddition()
    @AppStorage("minidisc.appTheme") private var theme: AppTheme = .system
    @AppStorage(NavigationTabs.defaultsKey) private var preference = ""
    @State private var showSettings = false
    @State private var linkedPage: LinkedPage?

    private struct LinkedPage: Identifiable {
        let id = UUID()
        let tab: MainTab
        let path: NavigationPath
    }

    private typealias AppTab = PlayerAlbumNavigation.Tab

    private var lidarrConnected: Bool { container?.lidarrSettings.isConnected == true }
    private var aurral: AurralClient? {
        container?.aurralSettings.client(for: container?.serverState.activeConnectionVersion)
    }

    private var visibleTabs: [MainTab] {
        NavigationTabs(preference: preference, lidarr: lidarrConnected, aurral: aurral != nil, compact: horizontalSizeClass != .regular).visible
    }

    private var hasTrack: Bool {
        container?.playerState.currentTrack != nil || container?.playerState.isLiveStream == true
    }

    var body: some View {
        @Bindable var playlistAddition = playlistAddition

        tabs
            .accessibilityHidden(playerPresentation.attachExpandedPlayer)
            .overlay(alignment: .topLeading) {
                if playerPresentation.attachExpandedPlayer {
                    PlayerContainer(configuration: playerPresentation)
                        .transition(.identity)
                }
            }
            .tabViewBottomAccessory(isEnabled: hasTrack && !playerPresentation.attachExpandedPlayer) {
                PlayerContainer(configuration: playerPresentation)
            }
            .tabBarMinimizeBehavior(.onScrollDown)
            .onChange(of: hasTrack) { _, hasTrack in
                if !hasTrack { playerPresentation.reset() }
            }
            .sheet(item: $playlistAddition.request) { request in
                AddToPlaylistSheet(request: request)
            }
            .sheet(isPresented: $showSettings) { SettingsSheet(compactNavigation: horizontalSizeClass != .regular) }
            .sheet(item: $linkedPage) { page in
                LinkedTabSheet(tab: page.tab, path: page.path)
            }
            .environment(playlistAddition)
    }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            if visibleTabs.contains(.home) {
                Tab("Home", image: "HomeTabIcon", value: AppTab.home) {
                    NavigationStack(path: $homePath) {
                        HomeView()
                            .playerAlbumDestinations()
                            .toolbar { settingsButton(for: .home) }
                    }
                    .environment(\.albumNavigationContext, AlbumNavigationContext(navigation: albumNavigation, tab: .home))
                }
            }

            if visibleTabs.contains(.discover) {
                Tab("Discover", systemImage: AppTab.discover.symbol, value: AppTab.discover) {
                    NavigationStack(path: $discoverPath) {
                        DiscoverView()
                            .playerAlbumDestinations()
                            .toolbar { settingsButton(for: .discover) }
                    }
                    .environment(\.albumNavigationContext, AlbumNavigationContext(navigation: albumNavigation, tab: .discover))
                }
            }

            if visibleTabs.contains(.library) {
                Tab("Library", systemImage: AppTab.library.symbol, value: AppTab.library) {
                    NavigationStack(path: $libraryPath) {
                        LibraryView().playerAlbumDestinations()
                            .toolbar { settingsButton(for: .library) }
                    }
                    .environment(\.albumNavigationContext, AlbumNavigationContext(navigation: albumNavigation, tab: .library))
                }
            }

            if visibleTabs.contains(.lidarr) {
                Tab("Lidarr", systemImage: AppTab.lidarr.symbol, value: AppTab.lidarr) {
                    NavigationStack {
                        LidarrLibraryView().toolbar { settingsButton(for: .lidarr) }
                    }
                }
            }
            if visibleTabs.contains(.aurral), let aurral {
                Tab("Aurral", systemImage: AppTab.aurral.symbol, value: AppTab.aurral) {
                    NavigationStack {
                        AurralView(client: aurral).toolbar { settingsButton(for: .aurral) }
                    }
                    .id(ObjectIdentifier(aurral))
                }
            }

            // Bare `Tab(value:role:)`: the search role renders its own detached button, glyph and
            // label. Passing a title and systemImage here draws a second glyph over the system's.
            if visibleTabs.contains(.search) {
                Tab(value: AppTab.search, role: .search) {
                    NavigationStack(path: $searchPath) {
                        SearchView(searchQuery: $searchText, path: $searchPath)
                            .playerAlbumDestinations()
                            .navigationTitle("Search")
                            .toolbarTitleDisplayMode(.inlineLarge)
                            .toolbar { settingsButton(for: .search) }
                    }
                    .environment(\.albumNavigationContext, AlbumNavigationContext(navigation: albumNavigation, tab: .search))
                    .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                                prompt: container?.serverState.activeServer == nil
                                    ? Text("Artists, albums, songs…", tableName: "LocalMusic")
                                    : Text("Artists, albums, songs, playlists…"))
                }
            }
        }
        .accentColor(.minidiscAccent)
        .preferredColorScheme(theme.colorScheme)
        .onChange(of: container?.serverState.activeServer?.id) {
            albumNavigation.reset()
            homePath = NavigationPath()
            libraryPath = NavigationPath()
            discoverPath = NavigationPath()
            searchPath = NavigationPath()
            searchText = ""
            linkedPage = nil
        }
        .onChange(of: visibleTabs, initial: true) {
            if !visibleTabs.contains(selectedTab) { selectedTab = visibleTabs.first ?? .home }
        }
        .onReceive(NotificationCenter.default.publisher(for: .minidiscNavigateToLibrary)) { _ in
            playerPresentation.reset()
            openLibrary(path: NavigationPath())
        }
        .onReceive(NotificationCenter.default.publisher(for: .minidiscNavigateToDownloads)) { _ in
            playerPresentation.reset()
            openLibrary(path: NavigationPath([HomeDestination.libraryDownloads]))
        }

        .task(id: container?.serverState.accessSnapshot) {
            guard container?.serverState.activeServer != nil, container?.serverState.isOnline == true else { return }
            try? await container?.favoritesService.syncFromServer()
        }
        .task(id: container?.serverState.accessSnapshot) {
            guard let container else { return }
            await container.aurralSettings.detect(container.serverService, access: container.serverState.accessSnapshot)
        }
        .onReceive(NotificationCenter.default.publisher(for: .minidiscNavigateToArtist)) { note in
            guard let id   = note.userInfo?["artistId"]   as? String,
                  let name = note.userInfo?["artistName"] as? String else { return }
            let coverArtId = note.userInfo?["coverArtId"] as? String
            playerPresentation.reset()
            openHome(HomeDestination.artistById(id: id, name: name, coverArtId: coverArtId))
        }
        .onReceive(NotificationCenter.default.publisher(for: .minidiscNavigateToAlbum)) { note in
            if let local = note.object as? LocalMusicDestination {
                playerPresentation.reset()
                if visibleTabs.contains(.library) {
                    selectedTab = .library
                    libraryPath.append(local)
                } else {
                    openLibrary(path: NavigationPath([local]))
                }
                return
            }
            guard let album = note.object as? PlayerAlbumDestination,
                  let action = albumNavigation.action(for: album, from: selectedTab,
                                                      activeServerID: container?.serverState.activeServer?.id) else { return }
            playerPresentation.reset()
            switch action {
            case .reveal(let tab):
                if visibleTabs.contains(tab) { selectedTab = tab } else { openHome(album) }
            case .push(let tab):
                guard visibleTabs.contains(tab) else { openHome(album); return }
                selectedTab = tab
                switch tab {
                case .home: homePath.append(album)
                case .discover: discoverPath.append(album)
                case .library: libraryPath.append(album)
                case .search: searchPath.append(album)
                case .lidarr, .aurral: break
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .minidiscNavigateToPlaylist)) { note in
            guard let id   = note.userInfo?["playlistId"] as? String,
                  let name = note.userInfo?["name"]       as? String else { return }
            let coverArtId = note.userInfo?["coverArtId"] as? String
            playerPresentation.reset()
            openHome(HomeDestination.playlistById(id: id, name: name, coverArtId: coverArtId))
        }
    }

    @ToolbarContentBuilder
    private func settingsButton(for tab: MainTab) -> some ToolbarContent {
        if visibleTabs.first == tab {
            ToolbarItem(placement: .primaryAction) {
                Button("Settings", systemImage: "gearshape.fill") { showSettings = true }.tint(.primary)
            }
        }
    }

    private func openHome(_ value: some Hashable) {
        if visibleTabs.contains(.home) {
            selectedTab = .home
            homePath.append(value)
        } else {
            linkedPage = LinkedPage(tab: .home, path: NavigationPath([value]))
        }
    }

    private func openLibrary(path: NavigationPath) {
        if visibleTabs.contains(.library) {
            selectedTab = .library
            libraryPath = path
        } else {
            linkedPage = LinkedPage(tab: .library, path: path)
        }
    }
}

private struct LinkedTabSheet: View {
    let tab: MainTab
    @State var path: NavigationPath
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if tab == .library { LibraryView() } else { HomeView() }
            }
            .playerAlbumDestinations()
            .toolbar { Button("Close", systemImage: "xmark") { dismiss() } }
        }
    }
}
