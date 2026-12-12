import Foundation
import OSLog
import SwiftUI
import SwiftData

@MainActor
final class AppContainer {
    let playerState: PlayerState
    let serverState: ServerState
    let playbackPreferences: PlaybackPreferences
    let cacheSettings: CacheSettings

    let modelContainer: ModelContainer
    let libraryIndexStore: LibraryIndexStore
    let libraryIndexMaintenance: LibraryIndexMaintenanceService
    let libraryCatalog: LibraryCatalog
    let keychainService: any KeychainServiceProtocol
    let serverService: any ServerServiceProtocol
    let libraryService: any LibraryServiceProtocol
    let localMusic: LocalMusicLibrary
    let offlineLibrary: OfflineBrowsingLibrary
    let offlineBrowsingReader: OfflineBrowsingReader
    let offlineFavoritesStore: OfflineFavoritesStore
    let offlineFavoritesSync: OfflineFavoritesSync
    let audioStreamCache: any AudioStreamCacheProtocol
    let downloadService: any DownloadServiceProtocol
    let downloadActivity = DownloadActivityState()
    let mediaResolver: any MediaResolverProtocol
    let playerService: any PlayerServiceProtocol
    let nowPlayingService: any NowPlayingServiceProtocol
    let favoritesService: any FavoritesServiceProtocol
    let pinService: any PinServiceProtocol
    let playlistService: any PlaylistServiceProtocol
    let radioService: any RadioServiceProtocol
    let toastService = ToastService()
    let networkMonitor: NetworkMonitor
    let playbackDiagnostics: PlaybackDiagnostics
    let sessionService: PlaybackSessionService
    let dominantColorExtractor = DominantColorExtractor()
    let artworkImageCache: ArtworkImageCache
    let offlineArtworkSync: OfflineArtworkSync
    let statsService: StatsService
    private let _player: PlayerService
    let wrappedPlaylistService: WrappedPlaylistService
    let moodPlaylistService: MoodPlaylistService
    let lyricsSettings: LyricsSettings
    let lyricsService: LyricsService
    let trackSharingService: TrackSharingService
    let recommendationService: RecommendationService
    let listenBrainzService: ListenBrainzService
    let lastFMService: LastFMService
    let externalProvidersStore: ExternalProvidersStore
    let externalArtworkCache = ExternalArtworkCache()
    let externalArtistImageResolver = ExternalArtistImageResolver()
    let searchHistoryService: SearchHistoryService
    let replayGainSettings: ReplayGainSettings
    let crossfadeSettings: CrossfadeSettings
    let streamSettings: StreamSettings
    let lidarrSettings: LidarrSettings
    let aurralSettings: AurralSettings
    private var lifecycleTasks: [Task<Void, Never>] = []

    init(
        inMemory: Bool = false,
        playbackDiagnostics: PlaybackDiagnostics = PlaybackDiagnostics(),
        userDefaults: UserDefaults = .standard
    ) throws {
        let localStore = LocalMusicStore(directory: inMemory
            ? URL.temporaryDirectory.appendingPathComponent("minidisc-local-\(UUID())")
            : URL.applicationSupportDirectory.appendingPathComponent("minidisc-local-music"))
        localMusic = LocalMusicLibrary(store: localStore)
        serverState = ServerState(defaults: userDefaults)
        let playbackPreferences = PlaybackPreferences(defaults: userDefaults)
        self.playbackPreferences = playbackPreferences
        playerState = PlayerState(isAutoExtendEnabled: playbackPreferences.isAutoExtendEnabled)
        cacheSettings = CacheSettings(defaults: userDefaults)
        externalProvidersStore = ExternalProvidersStore(defaults: userDefaults)
        replayGainSettings = ReplayGainSettings(defaults: userDefaults)
        crossfadeSettings = CrossfadeSettings(defaults: userDefaults)
        streamSettings = StreamSettings(defaults: userDefaults)
        lyricsSettings = LyricsSettings(defaults: userDefaults)
        self.playbackDiagnostics = playbackDiagnostics
        networkMonitor = NetworkMonitor(playbackDiagnostics: playbackDiagnostics)
        modelContainer = try ModelContainer.minidisc(inMemory: inMemory)
        let libraryIndexContainer = try ModelContainer.libraryIndex(inMemory: inMemory)
        let indexStore = LibraryIndexStore(modelContainer: libraryIndexContainer)
        libraryIndexStore = indexStore
        sessionService = PlaybackSessionService(modelContainer: try ModelContainer.session(inMemory: inMemory))

        let keychain = KeychainService()
        keychainService = keychain
        lidarrSettings = LidarrSettings(keychain: keychain, defaults: userDefaults)
        aurralSettings = AurralSettings(keychain: keychain)

        let favoritesStore = OfflineFavoritesStore(directory: inMemory
            ? URL.temporaryDirectory.appendingPathComponent("minidisc-favorites-\(UUID())")
            : URL.applicationSupportDirectory.appendingPathComponent("minidisc-offline-favorites"))
        offlineFavoritesStore = favoritesStore
        let cache = AudioStreamCache(modelContainer: modelContainer, maxBytes: cacheSettings.capacityBytes, offlineFavorites: favoritesStore)
        audioStreamCache = cache

        let stats = StatsService(modelContainer: modelContainer)
        statsService = stats

        let server = ServerService(
            state: serverState,
            keychain: keychain,
            modelContainer: modelContainer,
            audioStreamCache: cache,
            libraryIndexStore: indexStore,
            playbackDiagnostics: playbackDiagnostics,
            compatibility: inMemory ? nil : NavidromeCompatibility(
                modelContainer: modelContainer, sessionService: sessionService,
                indexStore: indexStore, defaults: userDefaults
            ),
            offlineFavorites: favoritesStore
        )
        serverService = server
        trackSharingService = TrackSharingService(serverService: server)
        let librarySource = SwiftSonicLibrarySource(serverService: server)
        let librarySynchronizer = LibraryIndexSynchronizer(source: librarySource, store: indexStore)
        let catalog = LibraryCatalog(
            source: librarySource,
            store: indexStore,
            synchronizer: librarySynchronizer
        )
        libraryCatalog = catalog
        lyricsService = LyricsService(serverService: server, modelContainer: modelContainer)
        wrappedPlaylistService = WrappedPlaylistService(serverService: server, statsService: stats)
        radioService = RadioService(serverService: server)

        let download = DownloadService(serverService: server, modelContainer: modelContainer, toastService: toastService,
                                       transferTransport: inMemory ? nil : BackgroundDownloadTransport.shared, diagnostics: playbackDiagnostics,
                                       artworkQuality: { [cacheSettings] in await cacheSettings.artworkQuality })
        downloadService = download
        let offlineReader = OfflineBrowsingReader(models: modelContainer, downloads: download, cache: cache,
                                                  favorites: favoritesStore, index: indexStore)
        offlineBrowsingReader = offlineReader
        offlineLibrary = OfflineBrowsingLibrary(state: serverState, reader: offlineReader)

        let favorites = FavoritesService(server: server, modelContainer: modelContainer,
                                         offlineStore: favoritesStore, offlineReader: offlineReader)
        favoritesService = favorites

        let library = LibraryService(
            serverService: server,
            modelContainer: modelContainer,
            downloadService: download,
            statsService: stats,
            catalog: catalog,
            indexStore: indexStore,
            offlineFavorites: favoritesStore,
            favoriteBrowsing: favorites,
            offlineReader: offlineReader,
            localMusicStore: localStore
        )
        libraryService = library
        libraryIndexMaintenance = LibraryIndexMaintenanceService(
            serverService: server,
            store: indexStore,
            synchronizer: librarySynchronizer,
            libraryService: library
        )

        artworkImageCache = ArtworkImageCache(downloadService: download, libraryService: library)
        artworkImageCache.quality = cacheSettings.artworkQuality
        let currentAurralClient: @MainActor @Sendable () -> AurralClient? = { [aurralSettings, serverState] in
            aurralSettings.client(for: serverState.activeConnectionVersion)
        }
        artworkImageCache.additionalArtworkProvider = { id in
            if id.hasPrefix("aurral:") { return await currentAurralClient()?.artwork(forPlaybackID: id) }
            return await localStore.artwork(id)
        }
        artworkImageCache.persistCoversEnabled = cacheSettings.cacheArtwork
        artworkImageCache.networkAccessAllowed = { [serverState] in serverState.isOnline }
        offlineArtworkSync = OfflineArtworkSync(state: serverState, settings: cacheSettings, downloads: download,
                                                artwork: artworkImageCache, defaults: userDefaults)
        offlineFavoritesSync = OfflineFavoritesSync(
            store: favoritesStore, settings: cacheSettings, streamSettings: streamSettings,
            server: server, downloads: download, cache: cache, artwork: artworkImageCache,
            fetchFavorites: { try await favorites.refreshedFavorites(for: $0) }
        )
        let moodCovers: @Sendable (PlaylistGradientSpec, String, String) async -> Void = { [artworkImageCache] spec, playlistId, title in
            let manager = await PlaylistCoverManager(
                downloadService: download,
                artworkImageCache: artworkImageCache
            )
            await manager.applyGradientCover(spec, playlistId: playlistId, title: title, coverArtId: nil)
        }
        moodPlaylistService = MoodPlaylistService(
            serverService: server,
            serverState: serverState,
            libraryService: library,
            catalog: catalog,
            coverApplier: moodCovers
        )

        let resolver = MediaResolver(
            downloadService: download,
            audioStreamCache: cache,
            serverService: server,
            serverState: serverState,
            streamSettings: streamSettings,
            diagnostics: playbackDiagnostics
        )
        mediaResolver = resolver

        let lbClient = ListenBrainzClient(transport: URLSessionListenBrainzTransport())
        let lb = ListenBrainzService(client: lbClient, keychain: keychain)
        listenBrainzService = lb
        let lastFM = LastFMService(keychain: keychain, defaults: userDefaults, serverState: serverState)
        lastFMService = lastFM

        // Allows selecting AVPlayer for playback diagnostics.
        let audioEngine: AudioEngine = ProcessInfo.processInfo.environment["MINIDISC_AUDIO_ENGINE"] == "avplayer"
            ? AVPlayerEngine(diagnostics: playbackDiagnostics)
            : AudioStreamingEngine(diagnostics: playbackDiagnostics)
        let player = PlayerService(
            state: playerState,
            mediaResolver: resolver,
            serverService: server,
            sessionService: sessionService,
            artworkImageCache: artworkImageCache,
            libraryService: library,
            audioStreamCache: cache,
            downloadService: download,
            cacheSettings: cacheSettings,
            playbackPreferences: playbackPreferences,
            replayGainSettings: replayGainSettings,
            crossfadeSettings: crossfadeSettings,
            initialCrossfadeConfig: crossfadeSettings.config,
            toastService: toastService,
            statsService: stats,
            listenBrainzService: lb,
            lastFMService: lastFM,
            playbackDiagnostics: playbackDiagnostics,
            engine: audioEngine,
            localMusicStore: localStore,
            aurralClient: currentAurralClient
        )
        _player = player
        playerService = player

        let nowPlaying = NowPlayingService(
            playerService: player,
            artworkImageCache: artworkImageCache,
            presenter: NowPlayingCenterPresenter()
        )
        nowPlayingService = nowPlaying

        let pin = PinService(modelContainer: modelContainer, serverState: serverState)
        pinService = pin
        let playlist = PlaylistService(
            serverService: server,
            modelContainer: modelContainer,
            downloadService: download,
            libraryCatalog: catalog
        )
        playlistService = playlist

        let subsonicProvider = SubsonicRecommendationProvider(libraryService: library)
        let lbProvider = ListenBrainzRecommendationProvider(client: lbClient, service: lb, libraryService: library)
        recommendationService = RecommendationService(providers: [lbProvider, subsonicProvider])

        searchHistoryService = SearchHistoryService(container: modelContainer)

        lifecycleTasks = [
            Task { [download, downloadActivity, offlineLibrary] in
                var previousIDs = Set<String>()
                for await transfers in download.progressStream {
                    guard !Task.isCancelled else { break }
                    downloadActivity.transfers = transfers
                    let ids = Set(transfers.map { "\($0.serverId):\($0.songId)" })
                    if ids != previousIDs { offlineLibrary.revision += 1; previousIDs = ids }
                }
            },
            Task { [playlist] in
                guard !Task.isCancelled else { return }
                await playlist.retryMissingPlaylistDownloads()
            },
            Task { [lb] in
                guard !Task.isCancelled else { return }
                await lb.loadPersistedState()
            },
            Task { [lidarrSettings] in
                guard !Task.isCancelled else { return }
                await lidarrSettings.loadPersistedState()
            },
            Task { [aurralSettings] in await aurralSettings.loadPersistedState() },
            Task { [lastFM] in await lastFM.loadPersistedState() },
            Task { [externalArtworkCache] in
                guard !Task.isCancelled else { return }
                await externalArtworkCache.runGarbageCollection()
            },
        ]
    }

    isolated deinit {
        lifecycleTasks.forEach { $0.cancel() }
        networkMonitor.stop()
    }

    /// Awaited by MinidiscApp's `.task` before the UI appears, ensuring
    /// PlayerService→NowPlayingService wiring is complete before any user
    /// interaction is possible.
    func setup() async {
        if let server = serverService as? ServerService {
            await server.setLibraryChangeHandler { [weak player = _player] in await player?.stop() }
        }
        await _player.setNowPlayingService(nowPlayingService)
        await nowPlayingService.setFavoritesService(favoritesService)
        await _player.crossfadeSettingsDidChange()
        recordPlaybackDiagnosticContext()
        retainLifecycleTask(Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(15)) } catch { break }
                guard let self else { break }
                self.recordPlaybackDiagnosticContext()
            }
        })
    }

    func recordPlaybackDiagnosticContext() {
        playbackDiagnostics.record(.context(PlaybackRuntimeDiagnostics(state: playerState, settings: diagnosticSettings)))
    }

    private var diagnosticSettings: PlaybackDiagnosticSettings {
        .init(wifiQuality: streamSettings.wifiQuality, cellularQuality: streamSettings.cellularQuality,
              selectedQuality: streamSettings.currentQuality, offlineMode: serverState.isOfflineModeEnabled,
              cacheFormat: cacheSettings.cacheFormat, cacheOverCellular: cacheSettings.cacheOverCellular,
              cacheCapacityMB: cacheSettings.capacityMegabytes, offlineFavorites: cacheSettings.keepFavoritesOffline,
              crossfade: crossfadeSettings.config, replayGain: replayGainSettings.config)
    }

    func makePlaybackDiagnosticsReport() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "—"
        return playbackDiagnostics.makeReport(
            context: PlaybackDiagnostics.ReportContext(
                appVersion: version,
                appBuild: build,
                operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
                playbackStatus: PlaybackDiagnostics.PlaybackStatus(playerState.playbackState),
                isPlaybackAvailable: playerState.isPlaybackAvailable,
                networkPath: PlaybackDiagnostics.NetworkPath(serverState.networkPathEvent),
                connectionVersion: serverState.activeConnectionVersion,
                settings: PlaybackDiagnosticSettings(
                    wifiQuality: streamSettings.wifiQuality, cellularQuality: streamSettings.cellularQuality,
                    selectedQuality: streamSettings.currentQuality, offlineMode: serverState.isOfflineModeEnabled,
                    cacheFormat: cacheSettings.cacheFormat, cacheOverCellular: cacheSettings.cacheOverCellular,
                    cacheCapacityMB: cacheSettings.capacityMegabytes, offlineFavorites: cacheSettings.keepFavoritesOffline,
                    crossfade: crossfadeSettings.config, replayGain: replayGainSettings.config
                ),
                queueCount: playerState.queue.count, queueIndex: playerState.currentIndex,
                position: playerState.position, duration: playerState.duration, waitingReason: playerState.waitingReason,
                lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled, thermalState: ProcessInfo.processInfo.thermalState
            )
        )
    }

    /// Keeps deliberate long-lived startup work owned by the service graph so it
    /// can be cancelled if the graph is ever replaced or torn down.
    func retainLifecycleTask(_ task: Task<Void, Never>) {
        lifecycleTasks.append(task)
    }
}

// MARK: - ModelContainer factory

extension ModelContainer {
    /// Creates the Minidisc ModelContainer.
    /// - Parameter inMemory: Pass `true` in tests — Swift Testing parallelises tests,
    ///   so each test must create its own in-memory container (never shared).
    static func minidisc(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema([
            ServerConfig.self,
            CachedTrack.self,
            DownloadedTrack.self,
            DownloadedAlbum.self,
            DownloadedPlaylist.self,
            QueueSnapshot.self,
            FavoriteRecord.self,
            PendingFavoriteChange.self,
            PinnedItem.self,
            PlaybackSession.self, // kept for schema-mismatch migration safety; see session() below
            PlaybackEvent.self,
            CachedLyrics.self,
            SearchHistoryEntry.self,
            PlaylistCoverChoice.self
        ])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        let container = try ModelContainer(for: schema, configurations: config)
        try ServerItemIdentity.migrate(in: container)
        return container
    }

    /// Keeps frequent position saves out of the main SwiftData observation graph.
    /// The legacy main-store model remains registered for migration compatibility.
    /// - Parameter inMemory: Pass `true` in tests.
    static func session(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema([PlaybackSession.self])
        let config = ModelConfiguration("minidisc-session", schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, configurations: config)
    }

    /// A discardable metadata index kept separate from downloads, playback history,
    /// and server configuration so rebuilding it cannot affect user-owned local data.
    static func libraryIndex(inMemory: Bool = false, storeURL: URL? = nil) throws -> ModelContainer {
        let schema = Schema(versionedSchema: LibraryIndexSchemaV4.self)
        let config = if let storeURL {
            ModelConfiguration("minidisc-library-index", schema: schema, url: storeURL, cloudKitDatabase: .none)
        } else {
            ModelConfiguration("minidisc-library-index", schema: schema, isStoredInMemoryOnly: inMemory)
        }
        return try ModelContainer(
            for: schema,
            migrationPlan: LibraryIndexMigrationPlan.self,
            configurations: config
        )
    }
}

extension AppContainer {
    private static let coverArtCacheVersionKey = "minidisc.coverArtCacheVersion"
    private static let currentCoverArtCacheVersion = 5

    /// Invalidates regenerable tiers while keeping the covers saved with downloads.
    static func invalidateCoverArtCacheIfNeeded(artworkCache: ArtworkImageCache,
                                               downloads: any DownloadServiceProtocol) async {
        let stored = UserDefaults.standard.integer(forKey: coverArtCacheVersionKey)
        guard stored < currentCoverArtCacheVersion else { return }
        await artworkCache.clearStreamingCache(using: downloads)
        UserDefaults.standard.set(currentCoverArtCacheVersion, forKey: coverArtCacheVersionKey)
    }
}

extension AppContainer {
    private static let audioExtMigrationKey = "minidisc.audioExtMigration_v1"

    /// Repairs downloads saved as .mpeg: AVPlayer treats that extension as video, not MP3.
    /// Clears the stream cache and updates downloaded file paths after renaming.
    static func migrateAudioExtensionsIfNeeded(
        modelContainer: ModelContainer,
        audioStreamCache: any AudioStreamCacheProtocol
    ) async {
        guard !UserDefaults.standard.bool(forKey: audioExtMigrationKey) else { return }

        await audioStreamCache.clearAll()
        Logger.migration.info("[ExtMigration] Ephemeral audio cache cleared")

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let downloadsDir = docs.appendingPathComponent("app.minidisc/downloads", isDirectory: true)

        let ctx = ModelContext(modelContainer)
        let tracks = (try? ctx.fetch(FetchDescriptor<DownloadedTrack>())) ?? []

        var renamedCount = 0
        var skippedCount = 0

        for track in tracks {
            guard track.filePath.hasSuffix(".mpeg") else { continue }
            let desiredExt: String
            if let s = track.suffix, !s.isEmpty {
                desiredExt = s
            } else {
                desiredExt = Self.audioExtFromMime(track.mimeType)
            }
            guard desiredExt != "mpeg" else { continue }

            let oldPath = track.filePath
            let newPath = String(oldPath.dropLast(".mpeg".count)) + ".\(desiredExt)"
            let oldURL = downloadsDir.appendingPathComponent(oldPath)
            let newURL = downloadsDir.appendingPathComponent(newPath)

            guard FileManager.default.fileExists(atPath: oldURL.path) else {
                Logger.migration.warning("[ExtMigration] File missing, skipping: '\(oldPath, privacy: .public)'")
                skippedCount += 1
                continue
            }
            do {
                if FileManager.default.fileExists(atPath: newURL.path) {
                    try FileManager.default.removeItem(at: newURL)
                }
                try FileManager.default.moveItem(at: oldURL, to: newURL)
                track.filePath = newPath
                renamedCount += 1
                Logger.migration.info("[ExtMigration] '\(oldPath, privacy: .public)' → '\(newPath, privacy: .public)'")
            } catch {
                Logger.migration.error("[ExtMigration] Rename failed '\(oldPath, privacy: .public)': \(error, privacy: .public)")
                skippedCount += 1
            }
        }

        try? ctx.save()
        UserDefaults.standard.set(true, forKey: audioExtMigrationKey)
        Logger.migration.info("[ExtMigration] Complete: \(renamedCount) renamed, \(skippedCount) skipped")
    }

    // v2 completed prematurely on empty download stores. Reset the marker and retry counter together.
    private static let m4aFaststartMigrationKey = "minidisc.m4aFaststartMigration_v3"
    private static let m4aFaststartAttemptsKey = "minidisc.m4aFaststartMigration_v3_attempts"
    private static let m4aFaststartMaxAttempts = 3

    /// Remuxes downloaded M4A files with trailing moov atoms. Detects the container from its bytes.
    /// Updates file sizes and marks completion only after a successful save with no failed remuxes.
    /// Failed passes retry on later launches up to m4aFaststartMaxAttempts.
    static func migrateM4AFaststartIfNeeded(modelContainer: ModelContainer) async {
        guard !UserDefaults.standard.bool(forKey: m4aFaststartMigrationKey) else { return }

        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let downloadsDir = docs.appendingPathComponent("app.minidisc/downloads", isDirectory: true)

        let ctx = ModelContext(modelContainer)
        let tracks = (try? ctx.fetch(FetchDescriptor<DownloadedTrack>())) ?? []
        let remuxer = AudioFaststartRemuxer()

        var remuxedCount = 0
        var failedCount = 0
        var m4aCount = 0
        for track in tracks {
            let fileURL = downloadsDir.appendingPathComponent(track.filePath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { continue }
            // Content sniff, not extension — catches a container with a wrong/renamed extension.
            guard AudioFaststartRemuxer.isM4AContainer(atPath: fileURL.path) else { continue }
            m4aCount += 1
            switch await remuxer.remuxToFaststartIfNeeded(at: fileURL) {
            case .remuxed:
                // Bytes changed — refresh fileSize from the remuxed file (?? 0 mirrors the
                // download path, where downloadedURL's `== 0` escape tolerates a read miss).
                let newSize = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
                track.fileSize = newSize
                remuxedCount += 1
                Logger.migration.info("[M4AFaststart] faststart-remuxed '\(track.songId, privacy: .public)'")
            case .failed:
                failedCount += 1
                Logger.migration.warning("[M4AFaststart] export failed '\(track.songId, privacy: .public)' — will retry next boot")
            case .skipped:
                break
            }
        }

        var saveOK = true
        do {
            try ctx.save()
        } catch {
            saveOK = false
            Logger.migration.error("[M4AFaststart] save failed: \(error, privacy: .public) — not marking done, will retry")
        }

        let attempts = UserDefaults.standard.integer(forKey: m4aFaststartAttemptsKey) + 1
        UserDefaults.standard.set(attempts, forKey: m4aFaststartAttemptsKey)
        let giveUp = attempts >= m4aFaststartMaxAttempts
        if saveOK && (failedCount == 0 || giveUp) {
            UserDefaults.standard.set(true, forKey: m4aFaststartMigrationKey)
            if failedCount > 0 {
                Logger.migration.warning("[M4AFaststart] giving up after \(attempts) attempts with \(failedCount) still failing")
            }
        }
        Logger.migration.info("[M4AFaststart] Complete: \(remuxedCount) remuxed, \(failedCount) failed of \(m4aCount) m4a (\(tracks.count) total), attempt \(attempts)")
    }

    private static func audioExtFromMime(_ mimeType: String) -> String {
        switch mimeType.lowercased() {
        case "audio/mpeg", "audio/mp3":        return "mp3"
        case "audio/flac", "audio/x-flac":     return "flac"
        case "audio/mp4", "audio/m4a":         return "m4a"
        case "audio/aac", "audio/x-aac", "audio/aacp": return "aac"
        case "audio/ogg":                       return "ogg"
        case "audio/opus":                      return "opus"
        case "audio/wav", "audio/x-wav":       return "wav"
        case "audio/aiff", "audio/x-aiff":     return "aiff"
        default:                                return "mpeg"
        }
    }
}

private struct AppContainerKey: EnvironmentKey {
    static let defaultValue: AppContainer? = nil
}

extension EnvironmentValues {
    var appContainer: AppContainer? {
        get { self[AppContainerKey.self] }
        set { self[AppContainerKey.self] = newValue }
    }
}
