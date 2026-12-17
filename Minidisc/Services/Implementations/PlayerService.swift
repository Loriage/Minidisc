import AVFoundation
import Foundation
import SwiftSonic
import OSLog
import Synchronization

import AVFAudio

/// Extract interruption values on the notification queue; Notification itself is not Sendable.
nonisolated enum AudioSessionInterruptionEvent: Sendable {
    case began(routeDisconnected: Bool)
    case ended(shouldResume: Bool)

    init?(notification: Notification) {
        guard let typeValue = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return nil }

        switch type {
        case .began:
            let reason = (notification.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionReason.init(rawValue:))
            self = .began(routeDisconnected: reason == .routeDisconnected)

        case .ended:
            let options = (notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt)
                .map(AVAudioSession.InterruptionOptions.init(rawValue:))
            self = .ended(shouldResume: options?.contains(.shouldResume) == true)

        @unknown default:
            return nil
        }
    }
}

nonisolated enum NetworkPlaybackRecoveryAction: Equatable, Sendable {
    case none
    /// Keep playing buffered audio, but rebuild the item on the next explicit resume.
    case reloadOnResume
    /// The stream was expected to be active; a stalled/error callback may rebuild it automatically.
    case armAutomaticRecovery
}

nonisolated enum NetworkPlaybackProgressValidationOutcome: Equatable, Sendable {
    case validated
    case retry
    case deferToEndOfTrack
}

nonisolated struct PlaybackNetworkRecoveryTiming: Sendable {
    /// Opening a lossless stream or starting server transcoding can take several seconds on cellular.
    var startupGrace: Duration = .seconds(15)
    var stallGrace: Duration = .seconds(5)
    var retryDelay: Duration = .seconds(2)
    var validationDelay: Duration = .seconds(2)
}

/// Bounds automatic stream rebuilds without permanently wedging recovery after one early failure.
/// A new track, network-path generation, or explicit Play starts with a fresh budget.
nonisolated struct PlaybackNetworkRecoveryAttemptBudget: Sendable {
    private struct Key: Equatable, Sendable {
        let trackID: String
        let pathGeneration: UInt64
    }

    static let maximumAttempts = 3

    private var key: Key?
    private(set) var attempts = 0

    func canAttempt(trackID: String, pathGeneration: UInt64) -> Bool {
        key != Key(trackID: trackID, pathGeneration: pathGeneration)
            || attempts < Self.maximumAttempts
    }

    mutating func beginAttempt(trackID: String, pathGeneration: UInt64) -> Int? {
        let requestedKey = Key(trackID: trackID, pathGeneration: pathGeneration)
        if key != requestedKey {
            key = requestedKey
            attempts = 0
        }
        guard attempts < Self.maximumAttempts else { return nil }
        attempts += 1
        return attempts
    }

    mutating func reset() {
        key = nil
        attempts = 0
    }
}

private extension PlayerState {
    var diagnosticMedia: PlaybackDiagnostics.Preview.Media? {
        if let currentTrack { return .init(currentTrack) }
        return currentRadio.map { .init(id: "radio:\($0.id)", title: $0.name) }
    }
}

actor PlayerService: PlayerServiceProtocol {
    private struct PendingSystemResume {
        let trackID: String
        let playbackGeneration: UInt64
        let transportIntentGeneration: UInt64
        let startedAt: Date
        var requiresPersonalRoute: Bool
        var expectedPersonalRouteUIDs: Set<String>
        var expectedPersonalPortTypes: Set<AVAudioSession.Port>
    }

    nonisolated let state: PlayerState

    private let mediaResolver: any MediaResolverProtocol
    private let serverService: any ServerServiceProtocol
    private let sessionService: PlaybackSessionService
    private let artworkImageCache: ArtworkImageCache
    private let libraryService: any AlbumBrowsing
        & ArtistBrowsing
        & PlaybackQueueBuilding
        & PlaybackReporting
    private let audioStreamCache: any AudioStreamCacheProtocol
    private let downloadService: any DownloadServiceProtocol
    private let cacheSettings: CacheSettings
    private let playbackPreferences: PlaybackPreferences
    private let replayGainSettings: ReplayGainSettings
    private let crossfadeSettings: CrossfadeSettings
    private var crossfadeConfig = CrossfadeConfig(duration: 0, disableForGapless: true)
    private var nowPlayingService: (any NowPlayingServiceProtocol)?
    private let toastService: ToastService
    private let statsService: StatsService
    private let listenBrainzService: ListenBrainzService
    private let lastFMService: LastFMService
    private let playbackDiagnostics: PlaybackDiagnostics
    private let networkRecoveryTiming: PlaybackNetworkRecoveryTiming

    private let engine: AudioEngine
    private let engineBridge: AudioEngineBridge
    private var progressTask: Task<Void, Never>?
    private var diagnosticStreamProbeTask: Task<Void, Never>?
    private var lastDiagnosticStreamProbeAt: TimeInterval = -Double.infinity
    private var pendingRestoreInfo: (seekTime: Double, pause: Bool)?
    private var currentSource: MediaSource?
    private let seekFileLoader: @Sendable (MediaSource) async throws -> MediaSource
    private struct SeekPreparation {
        let task: Task<MediaSource, Error>
        let playbackGeneration: UInt64
        let transportGeneration: UInt64
        let token: AudioEnginePlaybackToken?
        let started: TimeInterval
    }
    private var seekPreparation: SeekPreparation?
    private var preparingSeek: UInt64?
    private var liveStreamStallTask: Task<Void, Never>?

    private let audioSession: any AudioSessionControlling
    private let audioRecoveryTiming: PlaybackAudioRecoveryTiming
    private var audioSystemRecovery: AudioSystemRecovery?
    private var audioSystemRecoveryTask: Task<Void, Never>?
    private var audioSystemRecoveryGeneration: UInt64 = 0
    private var lastKnownAudioOutputs: [AudioRouteOutputSnapshot] = []
    private var playbackRoute: AudioPlaybackRoute = .standard
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?
    private var sessionActivationRetryTask: Task<Void, Never>?
    private var isAudioSessionInterrupted = false
    private var audioInterruptionGeneration: UInt64 = 0
    /// Keeps user playback intent distinct from a temporary iOS suspension. It is generation-bound,
    /// so a later user pause, stop, skip or Play always wins over an automatic resume.
    private var pendingSystemResume: PendingSystemResume?
    private nonisolated static let personalRouteReconnectGrace: TimeInterval = 10

    private var endOfTrackEventsInProgress: Set<AudioEnginePlaybackToken> = []
    private let localMusicStore: LocalMusicStore?
    private let aurralClient: @MainActor @Sendable () -> AurralClient?
    private var stoppedAtEndOfQueue = false
    private var isRestoringSession = false
    private var isMutedForRestore = false
    private var positionSaveTask: Task<Void, Never>?
    /// Last elapsed position sent to the system Now Playing center. Position updates are intentionally
    /// throttled: the progress UI remains at 2 Hz, while lock-screen metadata only needs 1 Hz.
    private var lastNowPlayingPushElapsed: TimeInterval?
    private var subsonicPlayingNowTask: Task<Void, Never>?
    private var playingNowTask: Task<Void, Never>?
    private var lastFMNowPlayingTask: Task<Void, Never>?
    private var cacheDownloadTask: Task<Void, Never>?
    private let cacheSession: URLSession
    private var prefetchScheduled = false
    /// Invalidates a preload resolution already suspended in MediaResolver when its context changes.
    private var prefetchGeneration: UInt64 = 0
    /// Exact source already loaded by the standby deck. Keeping it beside the engine hand-off lets
    /// a natural transition commit without asking the network to resolve the same song twice.
    private struct PreparedNextPlayback: Sendable {
        let trackID: String
        let serverID: UUID?
        let source: MediaSource
        let playbackGeneration: UInt64
        let prefetchGeneration: UInt64
        let expectedCurrentIndex: Int
    }
    private var preparedNextPlayback: PreparedNextPlayback?
    private var latestNetworkPathEvent: NetworkPathEvent = .initial
    /// Track-specific marker: a Bool could accidentally survive a skip and rebuild the wrong item.
    private var networkReloadRequiredTrackID: String?
    /// A rebuilt item is not trusted on its first `.playing`: Wi-Fi can be `satisfied` before the
    /// server is actually reachable. The marker clears only after its playhead advances post-seek.
    private var networkRecoveryValidationToken: AudioEnginePlaybackToken?
    private var networkRecoveryValidationTask: Task<Void, Never>?
    private var networkRecoveryValidationGeneration: UInt64 = 0
    private var networkRecoveryTask: Task<Void, Never>?
    private var networkRecoveryTaskGeneration: UInt64 = 0
    /// Automatic retries are bounded per track/path. Manual Play resets the budget and remains
    /// available even after all background attempts were consumed.
    private var networkRecoveryAttemptBudget = PlaybackNetworkRecoveryAttemptBudget()
    private var unavailableTrackIDs: Set<String> = []
    /// Orders user requests that must build a queue before calling `play`.
    /// It is separate from `playbackGeneration`, so a failed Smart Shuffle or
    /// Instant Mix lookup does not invalidate the playback already in progress.
    private var queueBuildGeneration: UInt64 = 0
    private var playbackGeneration: UInt64 = 0
    /// Orders transport commands independently from the currently loaded track. Pause/resume can
    /// therefore invalidate a slow start/restore without discarding track-scoped cache work.
    private var transportIntentGeneration: UInt64 = 0
    private struct ActiveEnginePlayback {
        let token: AudioEnginePlaybackToken
        let playbackGeneration: UInt64
        let transportIntentGeneration: UInt64
    }
    /// Retained when invalidating physical players so a pending Next/Play is still distinguishable
    /// from the selected source during a global reset notification with no item token.
    private var lastCommittedAudioIntent: (playback: UInt64, transport: UInt64)?
    private var activeEnginePlayback: ActiveEnginePlayback? {
        didSet {
            // Also covers rebinding an existing item after a failed queue/radio resolution.
            if let binding = activeEnginePlayback {
                lastCommittedAudioIntent = (binding.playbackGeneration, binding.transportIntentGeneration)
            }
        }
    }
    /// Last callback from the active physical item. PlayerState deliberately represents user intent,
    /// so it cannot tell validation code whether AVPlayer is truly rendering or merely waiting.
    private var activeEngineState: AudioEngineState?
    private var activeEngineStartedAt = ContinuousClock.now
    /// Changes only when the queue session is replaced (not on an ordinary skip).
    private var queueGeneration: UInt64 = 0
    /// Serializes the state/engine commit phase while still allowing a newer play
    /// intent to invalidate an older resolver in flight.
    private var transitionCommitInProgress = false
    private var transitionCommitWaiters: [CheckedContinuation<Void, Never>] = []
    private var seekGeneration: UInt64 = 0
    private var durationMismatchLoggedTrackID: String?
    private var originalQueueOrder: [DisplayableSong]?
    private var instantMixTask: Task<Void, Never>?
    private var autoExtendFetchTask: Task<Void, Never>?
    /// Distinguishes an in-flight fetch from a later replacement. A cancelled server request may
    /// still return, so task cancellation alone is not enough to protect the replacement's handle.
    private var autoExtendFetchGeneration: UInt64 = 0
    private var playbackProgressTracker = PlaybackProgressTracker()
    private var wasTrackCompletedNaturally: Bool = false

    init(
        state: PlayerState,
        mediaResolver: any MediaResolverProtocol,
        serverService: any ServerServiceProtocol,
        sessionService: PlaybackSessionService,
        artworkImageCache: ArtworkImageCache,
        libraryService: any AlbumBrowsing
            & ArtistBrowsing
            & PlaybackQueueBuilding
            & PlaybackReporting,
        audioStreamCache: any AudioStreamCacheProtocol,
        downloadService: any DownloadServiceProtocol,
        cacheSettings: CacheSettings,
        playbackPreferences: PlaybackPreferences,
        replayGainSettings: ReplayGainSettings,
        crossfadeSettings: CrossfadeSettings,
        initialCrossfadeConfig: CrossfadeConfig,
        toastService: ToastService,
        statsService: StatsService,
        listenBrainzService: ListenBrainzService,
        lastFMService: LastFMService,
        playbackDiagnostics: PlaybackDiagnostics = PlaybackDiagnostics(),
        engine: AudioEngine,
        networkRecoveryTiming: PlaybackNetworkRecoveryTiming = PlaybackNetworkRecoveryTiming(),
        audioSession: any AudioSessionControlling = SystemAudioSessionController(),
        audioRecoveryTiming: PlaybackAudioRecoveryTiming = PlaybackAudioRecoveryTiming(),
        localMusicStore: LocalMusicStore? = nil,
        aurralClient: @escaping @MainActor @Sendable () -> AurralClient? = { nil },
        seekFileLoader: @escaping @Sendable (MediaSource) async throws -> MediaSource = { try await TranscodedSeekFile.prepare($0) }
    ) {
        self.seekFileLoader = seekFileLoader
        self.localMusicStore = localMusicStore
        self.aurralClient = aurralClient
        self.state = state
        self.mediaResolver = mediaResolver
        self.serverService = serverService
        self.sessionService = sessionService
        self.artworkImageCache = artworkImageCache
        self.libraryService = libraryService
        self.audioStreamCache = audioStreamCache
        self.downloadService = downloadService
        self.cacheSettings = cacheSettings
        self.playbackPreferences = playbackPreferences
        self.replayGainSettings = replayGainSettings
        self.crossfadeSettings = crossfadeSettings
        self.crossfadeConfig = initialCrossfadeConfig
        self.toastService = toastService
        self.statsService = statsService
        self.listenBrainzService = listenBrainzService
        self.lastFMService = lastFMService
        self.playbackDiagnostics = playbackDiagnostics
        self.networkRecoveryTiming = networkRecoveryTiming
        self.audioSession = audioSession
        self.audioRecoveryTiming = audioRecoveryTiming
        let cacheConfig = URLSessionConfiguration.default
        cacheConfig.timeoutIntervalForRequest = 30
        cacheConfig.timeoutIntervalForResource = 300
        cacheConfig.networkServiceType = .background
        self.cacheSession = URLSession(configuration: cacheConfig)

        self.engine = engine
        let bridge = AudioEngineBridge()
        self.engineBridge = bridge
        bridge.connect(to: self)
        engine.delegate = bridge
    }

    func setNowPlayingService(_ service: any NowPlayingServiceProtocol) {
        nowPlayingService = service
    }

    private func waitForTransitionCommit() async {
        while transitionCommitInProgress {
            await withCheckedContinuation { continuation in
                transitionCommitWaiters.append(continuation)
            }
        }
    }

    private func beginTransitionCommit() {
        precondition(!transitionCommitInProgress)
        transitionCommitInProgress = true
    }

    private func endTransitionCommit() {
        guard transitionCommitInProgress else { return }
        transitionCommitInProgress = false
        let waiters = transitionCommitWaiters
        transitionCommitWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func isCurrentPlaybackIntent(
        playbackGeneration: UInt64,
        transportIntentGeneration: UInt64
    ) -> Bool {
        playbackGeneration == self.playbackGeneration
            && transportIntentGeneration == self.transportIntentGeneration
            && !Task.isCancelled
    }

    private func registerActiveEnginePlayback(
        _ token: AudioEnginePlaybackToken,
        media: PlaybackDiagnostics.Preview.Media?,
        playbackGeneration: UInt64,
        transportIntentGeneration: UInt64
    ) {
        activeEnginePlayback = ActiveEnginePlayback(
            token: token,
            playbackGeneration: playbackGeneration,
            transportIntentGeneration: transportIntentGeneration
        )
        playbackDiagnostics.record(
            .activeItem(token, source: currentSource.map(diagnosticSourceKind)),
            media: media,
            request: currentSource.map { PlaybackRequestDiagnostics(url: $0.url, headerCount: $0.customHeaders.count) }
        )
        activeEngineState = nil
        activeEngineStartedAt = .now
    }

    private func isCurrentEngineEvent(_ token: AudioEnginePlaybackToken) -> Bool {
        guard let activeEnginePlayback else { return false }
        return activeEnginePlayback.token == token
            && activeEnginePlayback.playbackGeneration == playbackGeneration
            && activeEnginePlayback.transportIntentGeneration == transportIntentGeneration
    }

    nonisolated static func networkRecoveryAction(
        sourceIsRemoteStream: Bool,
        isOnline: Bool,
        playbackState: PlaybackState
    ) -> NetworkPlaybackRecoveryAction {
        guard sourceIsRemoteStream else { return .none }
        guard isOnline else { return .reloadOnResume }
        switch playbackState {
        case .error(.mediaNotFound), .error(.audioSystemUnavailable):
            return .reloadOnResume
        case .playing, .error:
            return .armAutomaticRecovery
        case .idle, .loading, .paused:
            return .reloadOnResume
        }
    }

    nonisolated static func shouldReassertPlaybackOnOnlinePath(
        sourceIsRemoteStream: Bool,
        isOnline: Bool,
        playbackState: PlaybackState,
        position: TimeInterval,
        duration: TimeInterval
    ) -> Bool {
        guard sourceIsRemoteStream, isOnline else { return false }
        guard playbackState == .playing else { return false }
        return duration <= 0 || position < duration - 1.5
    }

    nonisolated static func networkProgressValidationOutcome(
        baseline: TimeInterval,
        current: TimeInterval,
        duration: TimeInterval
    ) -> NetworkPlaybackProgressValidationOutcome {
        if current > baseline + 0.1 { return .validated }
        if duration > 0, current >= duration - 1.5 { return .deferToEndOfTrack }
        return .retry
    }

    /// A remote item can remain in AVPlayer's waiting state forever without producing an item
    /// failure or a network-path change. Those stalls need the same bounded rebuild path as an
    /// interface handover; local files and deliberate pauses must remain untouched.
    nonisolated static func shouldRecoverUnexpectedEngineStall(
        sourceIsRemoteStream: Bool,
        isOnline: Bool,
        playbackState: PlaybackState
    ) -> Bool {
        sourceIsRemoteStream && isOnline && playbackState == .playing
    }

    private var currentSourceIsRemoteStream: Bool {
        if case .stream = currentSource { return true }
        return false
    }

    private func diagnosticSourceKind(_ source: MediaSource) -> PlaybackDiagnostics.SourceKind {
        switch source {
        case .localFile: .localFile
        case .downloaded: .download
        case .cached: .cache
        case .seekBuffer: .seekBuffer
        case .stream: .remoteStream
        case .liveStream: .liveStream
        }
    }

    private func resolveSource(_ song: DisplayableSong, serverId: UUID?) async throws -> MediaSource {
        if let reference = song.localFile {
            guard let localMusicStore else { throw LocalMusicError.folderAccess }
            let access = try await localMusicStore.access(reference)
            guard (try? await AVURLAsset(url: access.url).load(.isPlayable)) == true else {
                throw LocalMusicError.unsupported
            }
            return .localFile(access)
        }
        if let file = song.aurralFile {
            guard let client = await aurralClient() else { throw MinidiscError.serverNotConfigured }
            return try await client.stream(for: file)
        }
        guard let serverId else { throw MinidiscError.serverNotConfigured }
        return try await mediaResolver.resolve(songId: song.id, serverId: serverId)
    }

    // MARK: - Play

    func play(tracks: [DisplayableSong], startIndex: Int) async throws {
        try await play(
            tracks: tracks,
            startIndex: startIndex,
            preparedPlayback: nil,
            engineTransition: nil
        )
    }

    private func play(
        tracks: [DisplayableSong],
        startIndex: Int,
        preparedPlayback: PreparedNextPlayback?,
        engineTransition: AudioEngineTrackEnd?,
        skippingUnavailableTracks: Bool = false,
        requestedOrder: PreparedPlaybackQueue.Order? = nil
    ) async throws {
        let originalOrder = requestedOrder == .shuffled ? tracks : nil
        let tracks = requestedOrder == .shuffled ? tracks.shuffled() : tracks
        let startIndex = requestedOrder == .shuffled ? 0 : startIndex
        guard tracks.indices.contains(startIndex) else { return }
        let media = PlaybackDiagnostics.Preview.Media(tracks[startIndex])
        playbackDiagnostics.record(.command(.play(queueCount: tracks.count, startIndex: startIndex)))
        queueBuildGeneration &+= 1
        stoppedAtEndOfQueue = false
        playbackGeneration &+= 1
        transportIntentGeneration &+= 1
        diagnosticStreamProbeTask?.cancel()
        cancelSeekPreparation()
        cancelAudioSystemRecovery()
        let generation = playbackGeneration
        let transportGeneration = transportIntentGeneration
        let preparationStarted = ProcessInfo.processInfo.systemUptime
        let interruptionGeneration = audioInterruptionGeneration
        var preparationCompleted = false
        playbackDiagnostics.record(.preparation(attempt: generation, stage: .requested, seconds: 0))
        let preparationDiagnostics = playbackDiagnostics
        let preparationTimeout = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            guard !Task.isCancelled else { return }
            preparationDiagnostics.record(.preparation(attempt: generation, stage: .delayed,
                seconds: ProcessInfo.processInfo.systemUptime - preparationStarted), media: media)
        }
        defer {
            preparationTimeout.cancel()
            playbackDiagnostics.record(.preparation(attempt: generation,
                stage: preparationCompleted ? .started : .abandoned,
                seconds: ProcessInfo.processInfo.systemUptime - preparationStarted))
        }
        if !skippingUnavailableTracks { unavailableTrackIDs.removeAll() }
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        pendingSystemResume = nil
        let previousEnginePlayback = activeEnginePlayback
        defer {
            // Resolution can fail before the engine is replaced. Keep the still-audible item eligible
            // for callbacks under the newly claimed intent; otherwise one failed Play request would
            // permanently suppress its eventual EOF/error events.
            if generation == playbackGeneration,
               transportGeneration == transportIntentGeneration,
               let previousEnginePlayback,
               activeEnginePlayback?.token == previousEnginePlayback.token,
               activeEnginePlayback?.playbackGeneration != generation {
                activeEnginePlayback = ActiveEnginePlayback(
                    token: previousEnginePlayback.token,
                    playbackGeneration: generation,
                    transportIntentGeneration: transportGeneration
                )
            }
        }
        isRestoringSession = false
        cancelPendingInstantMix()
        cancelPendingPrefetch()

        // An explicit queue request also replaces the playback mode when its IDs happen to match.
        // Internal skips omit requestedOrder and preserve the current mode and original order.
        let currentQueueIds = await MainActor.run { state.queue.map(\.id) }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let isNewQueue = requestedOrder != nil || tracks.map(\.id) != currentQueueIds
        if isNewQueue {
            autoExtendFetchTask?.cancel()
            autoExtendFetchTask = nil
        }

        let activeServerID = await MainActor.run { serverService.state.activeServer?.id }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let serverId = tracks[startIndex].usesSubsonicID ? activeServerID : nil
        guard serverId != nil || !tracks[startIndex].usesSubsonicID else {
            await MainActor.run { state.playbackState = .error(.serverNotConfigured) }
            throw MinidiscError.serverNotConfigured
        }

        let previousPlaybackState = await MainActor.run { state.playbackState }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        await MainActor.run { state.playbackState = .loading }
        playbackDiagnostics.record(.playbackStateChanged(.loading))
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }

        let song = tracks[startIndex]
        playbackDiagnostics.record(.mediaMetadata(duration: song.duration,
            format: PlaybackRequestDiagnostics.Format(rawValue: song.audioFormat?.lowercased() ?? "") ?? .other))
        playbackDiagnostics.record(.preparation(attempt: generation, stage: .resolving,
            seconds: ProcessInfo.processInfo.systemUptime - preparationStarted))
        let source: MediaSource
        if let preparedPlayback,
           preparedPlayback.trackID == song.id,
           preparedPlayback.serverID == serverId {
            source = preparedPlayback.source
            Logger.player.debug("[TRANSITION] adopting source prepared for '\(song.id, privacy: .public)'")
        } else if !song.isLocalFile, let promoted = engineTransition?.promotedPlayback,
                  promoted.trackID == song.id {
            // Defensive fallback: the engine is already rendering this exact source. Local URLs are
            // treated as cache entries; remote URLs retain the authorization headers used by AVPlayer.
            source = promoted.sourceURL.isFileURL
                ? .cached(promoted.sourceURL)
                : .stream(promoted.sourceURL, customHeaders: promoted.sourceHeaders)
            Logger.player.warning(
                "[TRANSITION] prepared source metadata missing — adopting promoted engine source for '\(song.id, privacy: .public)'"
            )
        } else {
            do {
                source = try await resolveSource(song, serverId: serverId)
            } catch let e as MinidiscError {
                playbackDiagnostics.record(.operationFailed(item: nil, failure: PlaybackDiagnosticFailure(e)), media: media)
                guard isCurrentPlaybackIntent(
                    playbackGeneration: generation,
                    transportIntentGeneration: transportGeneration
                ) else { return }
                await MainActor.run { state.playbackState = previousPlaybackState }
                throw e
            } catch {
                playbackDiagnostics.record(.operationFailed(item: nil, failure: PlaybackDiagnosticFailure(error)), media: media)
                guard isCurrentPlaybackIntent(
                    playbackGeneration: generation,
                    transportIntentGeneration: transportGeneration
                ) else { return }
                await MainActor.run { state.playbackState = previousPlaybackState }
                throw error
            }
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else {
            Logger.player.debug("[TRANSITION] discarded stale resolved source for '\(song.id, privacy: .public)'")
            return
        }
        playbackDiagnostics.record(.sourcePrepared(diagnosticSourceKind(source)))
        playbackDiagnostics.record(.preparation(attempt: generation, stage: .resolved,
            seconds: ProcessInfo.processInfo.systemUptime - preparationStarted))

        playbackDiagnostics.record(.preparation(attempt: generation, stage: .starting,
            seconds: ProcessInfo.processInfo.systemUptime - preparationStarted))
        await startPlayback(
            tracks: tracks,
            startIndex: startIndex,
            song: song,
            source: source,
            serverId: serverId,
            isNewQueue: isNewQueue,
            originalOrder: originalOrder,
            generation: generation,
            transportGeneration: transportGeneration,
            interruptionGeneration: interruptionGeneration,
            engineTransition: engineTransition
        )
        preparationCompleted = isCurrentPlaybackIntent(playbackGeneration: generation, transportIntentGeneration: transportGeneration)
            && activeEnginePlayback?.playbackGeneration == generation
    }

    private func startPlayback(
        tracks: [DisplayableSong],
        startIndex: Int,
        song: DisplayableSong,
        source: MediaSource,
        serverId: UUID?,
        isNewQueue: Bool,
        originalOrder: [DisplayableSong]?,
        generation: UInt64,
        transportGeneration: UInt64,
        interruptionGeneration: UInt64,
        engineTransition: AudioEngineTrackEnd?
    ) async {
        await waitForTransitionCommit()
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        beginTransitionCommit()
        var ownsTransitionCommit = true
        defer {
            if ownsTransitionCommit {
                endTransitionCommit()
            }
        }

        await recordCurrentTrackPlayback(
            trigger: wasTrackCompletedNaturally ? "track_completed" : "user_skipped",
            finalProgress: engineTransition?.endedPosition
        )
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        wasTrackCompletedNaturally = false

        cancelPendingScrobble()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()

        if isNewQueue {
            originalQueueOrder = originalOrder
            queueGeneration &+= 1
        }
        let committedQueueGeneration = queueGeneration
        await MainActor.run {
            if state.currentRadio != nil {
                Logger.player.debug("Ending live stream session — switching to queue playback")
            }
            // Moving within an unchanged queue must keep an outstanding removal's Undo valid.
            if state.queue != tracks { state.queue = tracks }
            state.queueGeneration = committedQueueGeneration
            state.currentIndex = startIndex
            state.currentRadio = nil
            state.playbackState = .loading
            if isNewQueue {
                state.isShuffled = originalOrder != nil
                if originalOrder != nil {
                    state.isAutoExtendEnabled = false
                    playbackPreferences.setAutoExtendEnabled(false)
                }
                state.originalQueueEndIndex = nil
                if state.isSmartShuffleActive {
                    state.isSmartShuffleActive = false
                    Logger.player.debug("Ending Smart Shuffle session — starting new explicit queue")
                }
            }
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }

        let config = await MainActor.run { replayGainSettings.config }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let replayGainDB = ReplayGainService.gainDB(track: song, config: config)
        engine.applyReplayGain(dB: replayGainDB)
        logReplayGain(track: song, config: config, appliedDB: replayGainDB, context: "start")

        let songId = song.id
        durationMismatchLoggedTrackID = nil
        Logger.player.info("[TRANSITION] advancing to '\(song.title, privacy: .public)' (id=\(song.id, privacy: .public)) — starting playback")

        stopProgressTimer()
        stopPositionSaveTimer()
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        currentSource = source
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        networkReloadRequiredTrackID = nil
        lastNowPlayingPushElapsed = nil
        networkRecoveryAttemptBudget.reset()
        pendingRestoreInfo = nil
        // A new track can supersede a muted restoration without passing through resume().
        if isMutedForRestore {
            engine.volume = await playbackPreferences.restoredVolume
            isMutedForRestore = false
        }

        configureAudioSessionIfNeeded(resumingInterruption: interruptionGeneration)

        let playbackToken = engine.play(
            trackID: song.id,
            url: source.url,
            headers: source.customHeaders
        )
        let media = PlaybackDiagnostics.Preview.Media(song)
        registerActiveEnginePlayback(
            playbackToken,
            media: media,
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        )

        let duration = song.duration
        let promotedPlayback = engineTransition?.promotedPlayback.flatMap {
            $0.playbackToken == playbackToken && $0.trackID == song.id ? $0 : nil
        }
        let initialPosition = promotedPlayback?.position ?? 0
        if let promotedPlayback {
            playbackProgressTracker.startTrack(
                at: promotedPlayback.startedAt,
                baseline: promotedPlayback.position,
                accumulatedTime: promotedPlayback.audibleDuration
            )
        } else {
            playbackProgressTracker.startTrack()
        }
        await MainActor.run {
            state.currentTrack = song
            state.duration = duration
            state.position = initialPosition
            state.playbackState = .playing
            state.isPlaybackAvailable = true
        }
        playbackDiagnostics.record(.playbackStateChanged(.playing))
        guard generation == playbackGeneration,
              transportGeneration == transportIntentGeneration else { return }
        // Seed transition planning while the source is loading. Progress ticks then share any
        // parsed duration with both the visible scrubber and the crossfade planner.
        engine.setTrackDuration(Double(duration))

        startProgressTimer()

        // The engine + observable state now form one committed transition. Artwork, credentials,
        // persistence and cache setup may suspend on network or disk and must not block a newer
        // pause/stop/play intent behind the transition gate.
        endTransitionCommit()
        ownsTransitionCommit = false

        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        if song.usesSubsonicID {
            playbackDiagnostics.record(.nowPlayingRequested(playbackToken))
            subsonicPlayingNowTask = Task { [libraryService] in
                await libraryService.scrobble(songId: songId, submission: false)
            }
        }
        let playingNowDelay = max(0, 3 - (promotedPlayback?.audibleDuration ?? 0))
        playingNowTask = Task { [listenBrainzService, weak self] in
            if playingNowDelay > 0 {
                try? await Task.sleep(for: .seconds(playingNowDelay))
            }
            guard !Task.isCancelled, let self else { return }
            let stillActive = await MainActor.run {
                self.state.playbackState == .playing && self.state.currentTrack?.id == song.id
            }
            guard stillActive else { return }
            await listenBrainzService.notifyTrackStarted(song: song)
        }

        if case .stream(let streamURL, let customHeaders) = source, let serverId {
            let (allowCellular, cacheFormat) = await MainActor.run {
                (cacheSettings.cacheOverCellular, cacheSettings.cacheFormat)
            }
            guard isCurrentPlaybackIntent(
                playbackGeneration: generation,
                transportIntentGeneration: transportGeneration
            ) else { return }

            let cacheStreamURL: URL?
            if cacheFormat == .matchStream {
                cacheStreamURL = streamURL
            } else {
                cacheStreamURL = (try? await serverService.activeConnection())?.makeSwiftSonicClient().streamURL(
                    id: songId,
                    maxBitRate: cacheFormat.subsonicMaxBitRate,
                    format: cacheFormat.subsonicFormat
                )
                guard isCurrentPlaybackIntent(
                    playbackGeneration: generation,
                    transportIntentGeneration: transportGeneration
                ) else { return }
            }

            if let cacheStreamURL {
                playbackDiagnostics.record(.cache(.scheduled(format: cacheFormat, allowsCellular: allowCellular)))
                cacheDownloadTask = Task { [weak self] in
                    await self?.cacheStreamAfterDelay(
                        songId: songId,
                        media: media,
                        serverId: serverId,
                        streamURL: cacheStreamURL,
                        customHeaders: customHeaders,
                        allowCellular: allowCellular,
                        generation: generation
                    )
                }
            } else {
                Logger.player.debug("Cache: no URL for '\(songId, privacy: .public)' in \(cacheFormat.rawValue) — skipping")
            }
        }

        let artworkURL = await resolveArtworkURL(for: song)
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let artworkHeaders: [String: String]
        do {
            artworkHeaders = try await serverService.activeConnection().credentials.customHeaders
        } catch {
            Logger.player.warning("[CREDENTIALS] activeCredentials failed, using empty headers: \(error, privacy: .public)")
            artworkHeaders = [:]
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let snapshotPosition = max(initialPosition, engine.progress)
        let snapshot = NowPlayingSnapshot(
            title: song.title,
            artist: song.artist,
            album: song.albumName,
            duration: duration,
            position: snapshotPosition,
            playbackRate: 1.0,
            artworkURL: artworkURL,
            artworkHeaders: artworkHeaders,
            coverArtId: song.coverArtId,
            isLiveStream: false,
            radioStationName: nil,
            songId: song.id
        )
        await nowPlayingService?.update(with: snapshot)
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        await saveSession()
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        startPositionSaveTimer()
        preloadNextTrackArtwork()
        await evaluateAutoExtend()
    }

    // MARK: - Live Stream

    func playRadio(_ station: InternetRadioStation) async throws {
        playbackDiagnostics.record(.command(.playRadio))
        queueBuildGeneration &+= 1
        playbackGeneration &+= 1
        transportIntentGeneration &+= 1
        cancelSeekPreparation()
        cancelAudioSystemRecovery()
        let generation = playbackGeneration
        let transportGeneration = transportIntentGeneration
        let interruptionGeneration = audioInterruptionGeneration
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        pendingSystemResume = nil
        networkReloadRequiredTrackID = nil
        lastNowPlayingPushElapsed = nil
        networkRecoveryAttemptBudget.reset()
        let previousEnginePlayback = activeEnginePlayback
        defer {
            if generation == playbackGeneration,
               transportGeneration == transportIntentGeneration,
               let previousEnginePlayback,
               activeEnginePlayback?.token == previousEnginePlayback.token,
               activeEnginePlayback?.playbackGeneration != generation {
                activeEnginePlayback = ActiveEnginePlayback(
                    token: previousEnginePlayback.token,
                    playbackGeneration: generation,
                    transportIntentGeneration: transportGeneration
                )
            }
        }
        isRestoringSession = false
        cancelPendingPrefetch()
        let source = try await mediaResolver.resolveRadio(station)
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        playbackDiagnostics.record(.sourcePrepared(diagnosticSourceKind(source)))

        let codecResult = await checkCodecSupport(url: source.url, headers: source.customHeaders)
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        if case .unsupported(let contentType) = codecResult {
            Logger.player.warning("[RADIO-CODEC] rejected stream, content-type=\(contentType, privacy: .public)")
            await MainActor.run {
                toastService.show(
                    "This radio uses an unsupported audio format. Minidisc can play MP3 and AAC live streams currently.",
                    style: .error,
                    duration: 5.0
                )
            }
            return
        }

        await waitForTransitionCommit()
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        beginTransitionCommit()
        var ownsTransitionCommit = true
        defer {
            if ownsTransitionCommit {
                endTransitionCommit()
            }
        }

        await recordCurrentTrackPlayback(trigger: "radio_started")
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        playbackProgressTracker.reset()
        cancelPendingScrobble()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        cancelPendingInstantMix()
        autoExtendFetchTask?.cancel()
        autoExtendFetchTask = nil
        engine.cancelPreload()
        engine.applyReplayGain(dB: 0)
        stopProgressTimer()
        stopPositionSaveTimer()
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        currentSource = source
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        networkReloadRequiredTrackID = nil
        pendingRestoreInfo = nil
        // Like startPlayback(), a radio start can supersede a muted restoration.
        if isMutedForRestore {
            engine.volume = await playbackPreferences.restoredVolume
            isMutedForRestore = false
        }

        configureAudioSessionIfNeeded(resumingInterruption: interruptionGeneration)

        queueGeneration &+= 1
        let radioQueueGeneration = queueGeneration
        await MainActor.run {
            state.queueGeneration = radioQueueGeneration
            state.currentTrack = nil
            state.currentRadio = station
            state.isSmartShuffleActive = false
            state.originalQueueEndIndex = nil
            state.playbackState = .loading
            state.position = 0
            state.duration = 0
        }
        playbackDiagnostics.record(.playbackStateChanged(.loading))
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }

        let playbackToken = engine.play(
            trackID: "radio:\(station.id)",
            url: source.url,
            headers: source.customHeaders
        )
        registerActiveEnginePlayback(
            playbackToken,
            media: .init(id: "radio:\(station.id)", title: station.name),
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        )

        await MainActor.run {
            state.playbackState = .playing
            state.isPlaybackAvailable = true
        }
        playbackDiagnostics.record(.playbackStateChanged(.playing))
        guard generation == playbackGeneration,
              transportGeneration == transportIntentGeneration else { return }

        startProgressTimer()
        startLiveStreamStallMonitor(stationName: station.name)

        endTransitionCommit()
        ownsTransitionCommit = false

        let artworkHeaders: [String: String]
        do {
            artworkHeaders = try await serverService.activeConnection().credentials.customHeaders
        } catch {
            Logger.player.warning("[CREDENTIALS] activeCredentials failed, using empty headers: \(error, privacy: .public)")
            artworkHeaders = [:]
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        await nowPlayingService?.update(with: NowPlayingSnapshot(
            title: station.name,
            artist: "Live Radio",
            album: nil,
            duration: 0,
            position: 0,
            playbackRate: 1.0,
            artworkURL: nil,
            artworkHeaders: artworkHeaders,
            coverArtId: station.coverArt,
            isLiveStream: true,
            radioStationName: station.name,
            songId: nil
        ))
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }

        startPositionSaveTimer()
        Logger.player.info("Started live stream radio '\(station.name, privacy: .public)'")
    }

    // MARK: - Live Stream Codec Check & Failsafe

    private nonisolated enum LiveStreamCodecResult {
        case supported
        case unsupported(contentType: String)
        case ambiguous
    }

    private func checkCodecSupport(url: URL, headers: [String: String]) async -> LiveStreamCodecResult {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringCacheData, timeoutInterval: 2.0)
        request.httpMethod = "HEAD"
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              let httpResponse = response as? HTTPURLResponse else {
            Logger.player.debug("[RADIO-CODEC] HEAD request failed or timed out — letting player try")
            return .ambiguous
        }
        let rawType = (httpResponse.allHeaderFields["Content-Type"] as? String ?? "").lowercased()
        let contentType = rawType.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces) ?? ""

        let whitelist: Set<String> = ["audio/mpeg", "audio/mp4", "audio/aac", "audio/x-aac", "audio/aacp"]
        let blacklist: Set<String> = ["audio/flac", "audio/x-flac", "audio/opus", "audio/ogg", "audio/vorbis"]

        if whitelist.contains(contentType) {
            Logger.player.debug("[RADIO-CODEC] content-type=\(contentType, privacy: .public) → supported")
            return .supported
        }
        if blacklist.contains(contentType) {
            return .unsupported(contentType: contentType)
        }
        Logger.player.debug("[RADIO-CODEC] content-type=\(contentType.isEmpty ? "(empty)" : contentType, privacy: .public) → ambiguous, letting player try")
        return .ambiguous
    }

    private func startLiveStreamStallMonitor(stationName: String) {
        liveStreamStallTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            guard let self else { return }
            let (isStillLive, position) = await MainActor.run { (self.state.isLiveStream, self.state.position) }
            guard isStillLive, position < 1.0 else { return }
            await self.handleLiveStreamFailure(stationName: stationName, error: nil)
        }
    }

    private func handleLiveStreamFailure(stationName: String, error: Error?) async {
        let isStillLive = await MainActor.run { state.isLiveStream }
        guard isStillLive else { return }

        Logger.player.error("[RADIO-FAILSAFE] live stream '\(stationName, privacy: .public)' failed: \(error?.localizedDescription ?? "stall timeout", privacy: .public)")

        stopProgressTimer()
        engine.stop()
        activeEnginePlayback = nil

        await MainActor.run {
            state.currentRadio = nil
            state.playbackState = .idle
            toastService.show(
                "Stream unavailable. The radio may be down or use an unsupported format.",
                style: .error,
                duration: 5.0
            )
        }
    }

    // MARK: - Smart Shuffle

    func playSmartShuffle() async throws {
        // Claim the user intent before the potentially slow library query. A later
        // play/stop request must win even if this query completes afterwards.
        queueBuildGeneration &+= 1
        let requestGeneration = queueBuildGeneration
        cancelPendingInstantMix()

        let tracks = try await libraryService.smartShuffleQueue(targetSize: 50)
        try Task.checkCancellation()
        guard requestGeneration == queueBuildGeneration else { return }
        guard !tracks.isEmpty else {
            Logger.player.info("Smart shuffle returned empty — library too small or no downloads offline")
            throw MinidiscError.smartShuffleEmpty
        }

        // play(tracks:) resets isSmartShuffleActive via the new-queue check, so set the flag after.
        let expectedPlayGeneration = playbackGeneration &+ 1
        let expectedBuildGeneration = queueBuildGeneration &+ 1
        try await play(tracks: tracks, startIndex: 0)
        guard expectedPlayGeneration == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }
        let expectedQueueGeneration = queueGeneration
        let expectedTrackIDs = tracks.map(\.id)
        let didCommit = await MainActor.run {
            guard state.queueGeneration == expectedQueueGeneration,
                  state.queue.map(\.id) == expectedTrackIDs,
                  state.currentTrack?.id == tracks[0].id
            else { return false }
            state.isSmartShuffleActive = true
            return true
        }
        guard didCommit,
              expectedPlayGeneration == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }

        Logger.player.info("Started Smart Shuffle session with \(tracks.count) tracks")
    }

    // MARK: - Instant Mix

    func playInstantMix(from seed: InstantMixSeed, startingWith seedTrack: DisplayableSong?) async throws {
        // Like Smart Shuffle, claim before resolving the seed: the result of an
        // older, slower request must never replace a newer playback intent.
        queueBuildGeneration &+= 1
        let requestGeneration = queueBuildGeneration
        cancelPendingInstantMix()

        let resolved: DisplayableSong?
        if let seedTrack {
            resolved = seedTrack
        } else {
            resolved = await starterTrack(for: seed)
        }
        try Task.checkCancellation()
        guard requestGeneration == queueBuildGeneration else { return }
        guard let starter = resolved else {
            try await buildThenPlayInstantMix(
                from: seed,
                requestGeneration: requestGeneration
            )
            return
        }
        let expectedPlayGeneration = playbackGeneration &+ 1
        let expectedBuildGeneration = queueBuildGeneration &+ 1
        try await play(tracks: [starter], startIndex: 0)
        guard expectedPlayGeneration == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }
        let generation = expectedPlayGeneration
        let expectedQueueGeneration = queueGeneration
        guard await MainActor.run(body: {
            state.queueGeneration == expectedQueueGeneration
                && state.queue.map(\.id) == [starter.id]
                && state.currentTrack?.id == starter.id
        }) else { return }
        guard generation == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }
        Logger.player.info("[MIX-TIMING] seed '\(starter.id, privacy: .public)' playing immediately — mix building behind it")
        // Auto-extend stays off until the mix lands to avoid a competing background fill.
        instantMixTask = Task { [weak self] in
            guard let self else { return }
            await BackgroundActivity.run("instant-mix") {
                await self.appendInstantMix(
                    from: seed,
                    behind: starter,
                    generation: generation,
                    queueGeneration: expectedQueueGeneration
                )
            }
            await self.instantMixDidFinish(generation: generation)
        }
    }

    private func starterTrack(for seed: InstantMixSeed) async -> DisplayableSong? {
        switch seed {
        case .song:
            return nil
        case .album(let id):
            guard let song = (try? await libraryService.album(id: id))?.song?.first else { return nil }
            return DisplayableSong(from: song)
        case .artist(let id):
            guard let albumId = (try? await libraryService.artist(id: id))?.album?.first?.id,
                  let song = (try? await libraryService.album(id: albumId))?.song?.first
            else { return nil }
            return DisplayableSong(from: song)
        }
    }

    private func appendInstantMix(
        from seed: InstantMixSeed,
        behind seedTrack: DisplayableSong,
        generation: UInt64,
        queueGeneration: UInt64
    ) async {
        do {
            try Task.checkCancellation()
            let tracks = try await libraryService.instantMix(from: seed, count: 100)
            try Task.checkCancellation()
            guard generation == playbackGeneration,
                  queueGeneration == self.queueGeneration else {
                Logger.player.info("[INSTANT-MIX] built mix discarded — playback moved on during the build")
                return
            }
            let fresh = tracks.filter { $0.id != seedTrack.id }
            guard let appendedCount = await commitInstantMix(
                fresh,
                seedTrackID: seedTrack.id,
                generation: generation,
                queueGeneration: queueGeneration
            ) else {
                Logger.player.info("[INSTANT-MIX] built mix discarded — queue was replaced during commit")
                return
            }
            await playbackPreferences.setAutoExtendEnabled(true)
            await saveSession()
            guard appendedCount > 0 else {
                Logger.player.info("[INSTANT-MIX] no similarity data for seed — continuing with the library-based endless queue")
                await MainActor.run {
                    toastService.show("No Instant Mix data for this track — continuing from your library.", style: .info, duration: 4.0)
                }
                return
            }
            Logger.player.info("[INSTANT-MIX] appended \(appendedCount, privacy: .public) tracks behind the seed (auto-extend on)")
        } catch is CancellationError {
            Logger.player.debug("[INSTANT-MIX] background build cancelled")
        } catch {
            Logger.player.error("[INSTANT-MIX] background build failed: \(error, privacy: .public)")
            await MainActor.run { toastService.showError("Couldn't build the Instant Mix.") }
        }
    }

    private func commitInstantMix(
        _ tracks: [DisplayableSong],
        seedTrackID: String,
        generation: UInt64,
        queueGeneration: UInt64
    ) async -> Int? {
        guard generation == playbackGeneration,
              queueGeneration == self.queueGeneration,
              !Task.isCancelled else { return nil }
        let previousNextTrackID = await queuedNextTrackID()
        let appendedCount: Int? = await MainActor.run {
            guard state.queueGeneration == queueGeneration,
                  state.currentTrack?.id == seedTrackID else { return nil }

            let existingIDs = Set(state.queue.map(\.id))
            let freshTracks = tracks.filter { !existingIDs.contains($0.id) }
            state.repeatMode = .off
            state.isShuffled = false
            state.isAutoExtendEnabled = true
            state.queue.append(contentsOf: freshTracks)
            return freshTracks.count
        }
        if appendedCount != nil {
            await invalidatePrefetchIfNextTrackChanged(
                from: previousNextTrackID,
                reason: "Instant Mix supplied a next track"
            )
        }
        return appendedCount
    }

    private func instantMixDidFinish(generation: UInt64) {
        guard generation == playbackGeneration else { return }
        instantMixTask = nil
    }

    private func cancelPendingInstantMix() {
        instantMixTask?.cancel()
        instantMixTask = nil
    }

    private func buildThenPlayInstantMix(
        from seed: InstantMixSeed,
        requestGeneration: UInt64
    ) async throws {
        let tStart = Date()
        let tracks = try await libraryService.instantMix(from: seed, count: 100)
        try Task.checkCancellation()
        guard requestGeneration == queueBuildGeneration else { return }
        let buildMs = Int(Date().timeIntervalSince(tStart) * 1000)
        guard !tracks.isEmpty else {
            Logger.player.info("Instant Mix returned empty — no similarity data for seed")
            throw MinidiscError.instantMixEmpty
        }
        let tPlay = Date()
        let expectedPlayGeneration = playbackGeneration &+ 1
        let expectedBuildGeneration = queueBuildGeneration &+ 1
        try await play(tracks: tracks, startIndex: 0)
        guard expectedPlayGeneration == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }
        let expectedQueueGeneration = queueGeneration
        let expectedTrackIDs = tracks.map(\.id)
        let didCommit = await MainActor.run {
            guard state.queueGeneration == expectedQueueGeneration,
                  state.queue.map(\.id) == expectedTrackIDs,
                  state.currentTrack?.id == tracks[0].id
            else { return false }
            state.repeatMode = .off
            state.isShuffled = false
            state.isAutoExtendEnabled = true
            return true
        }
        guard didCommit,
              expectedPlayGeneration == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }
        await playbackPreferences.setAutoExtendEnabled(true)
        Logger.player.info("[MIX-TIMING] end-to-end=\(Int(Date().timeIntervalSince(tStart) * 1000), privacy: .public)ms (build=\(buildMs, privacy: .public)ms, start=\(Int(Date().timeIntervalSince(tPlay) * 1000), privacy: .public)ms)")
        await evaluateAutoExtend()
        guard expectedPlayGeneration == playbackGeneration,
              expectedBuildGeneration == queueBuildGeneration
        else { return }
        Logger.player.info("Started Instant Mix with \(tracks.count) tracks (auto-extend on)")
    }

    func setVolume(_ volume: Float) async {
        let clamped = max(0, min(1, volume))
        engine.volume = clamped
        await playbackPreferences.storeLastAudibleVolume(clamped)
    }

    func replayGainSettingsDidChange() async {
        let (track, config) = await MainActor.run { (state.currentTrack, replayGainSettings.config) }
        let replayGainDB = track.map { ReplayGainService.gainDB(track: $0, config: config) } ?? 0
        engine.applyReplayGain(dB: replayGainDB)
        await refreshStandbyPreload()
        if let track {
            logReplayGain(track: track, config: config, appliedDB: replayGainDB, context: "settings")
        }
    }

    private func logReplayGain(
        track: DisplayableSong,
        config: ReplayGainConfig,
        appliedDB: Float,
        context: String
    ) {
        let trackGainDescription = track.replayGainTrackGain.map { String(format: "%.2f", $0) } ?? "missing"
        let albumGainDescription = track.replayGainAlbumGain.map { String(format: "%.2f", $0) } ?? "missing"
        let trackPeakDescription = track.replayGainTrackPeak.map { String(format: "%.6f", $0) } ?? "missing"
        let albumPeakDescription = track.replayGainAlbumPeak.map { String(format: "%.6f", $0) } ?? "missing"
        let baseDescription = track.replayGainBaseGain.map { String(format: "%.2f", $0) } ?? "missing"
        let fallbackDescription = track.replayGainFallbackGain.map { String(format: "%.2f", $0) } ?? "missing"
        Logger.player.info(
            "[REPLAYGAIN] context=\(context, privacy: .public) track='\(track.id, privacy: .public)' enabled=\(config.enabled, privacy: .public) mode=\(config.mode.rawValue, privacy: .public) trackGain=\(trackGainDescription, privacy: .public)dB albumGain=\(albumGainDescription, privacy: .public)dB trackPeak=\(trackPeakDescription, privacy: .public) albumPeak=\(albumPeakDescription, privacy: .public) base=\(baseDescription, privacy: .public)dB fallback=\(fallbackDescription, privacy: .public)dB preAmp=\(config.preAmp, format: .fixed(precision: 1))dB applied=\(appliedDB, format: .fixed(precision: 2))dB"
        )
    }

    func crossfadeSettingsDidChange() async {
        crossfadeConfig = await MainActor.run { crossfadeSettings.config }
        await refreshStandbyPreload()
        Logger.player.info(
            "[CROSSFADE] settings duration=\(self.crossfadeConfig.duration, format: .fixed(precision: 1))s keepAlbumTracksBackToBack=\(self.crossfadeConfig.disableForGapless, privacy: .public)"
        )
    }

    func setAutoExtendEnabled(_ enabled: Bool) async {
        if enabled {
            // Clear conflicting modes before enabling auto-extend to avoid an early fetch.
            if await MainActor.run(body: { state.repeatMode != .off }) {
                await setRepeatMode(.off)
            }
            if await MainActor.run(body: { state.isShuffled }) {
                await toggleShuffle()
            }
        }
        await MainActor.run { state.isAutoExtendEnabled = enabled }
        await playbackPreferences.setAutoExtendEnabled(enabled)
        if enabled {
            await evaluateAutoExtend()
        } else {
            autoExtendFetchTask?.cancel()
            autoExtendFetchTask = nil
            await truncateExtensions()
        }
        Logger.player.info("Auto-extend \(enabled ? "enabled" : "disabled", privacy: .public)")
    }

    // MARK: - Auto-extend

    private func evaluateAutoExtend() async {
        let expectedQueueGeneration = queueGeneration
        let (isEnabled, repeatMode, currentRadio, remaining, queueIds, seedTrackId) = await MainActor.run {
            let remaining = state.queue.count - state.currentIndex - 1
            return (state.isAutoExtendEnabled, state.repeatMode, state.currentRadio, remaining, Set(state.queue.map(\.id)), state.currentTrack?.id)
        }
        guard expectedQueueGeneration == queueGeneration else { return }
        guard isEnabled, await MainActor.run(body: { state.currentTrack?.usesSubsonicID != false }) else { return }
        guard repeatMode == .off else { return }
        guard currentRadio == nil else { return }
        guard autoExtendFetchTask == nil else { return }
        guard remaining <= 15 else { return }

        Logger.player.info("Auto-extend triggered: \(remaining) tracks remaining, fetching 50 seeded on '\(seedTrackId ?? "none", privacy: .public)'")

        autoExtendFetchGeneration &+= 1
        let fetchGeneration = autoExtendFetchGeneration
        autoExtendFetchTask = Task { [weak self] in
            await self?.performAutoExtendFetch(
                seedTrackId: seedTrackId,
                excludedIds: queueIds,
                queueGeneration: expectedQueueGeneration,
                fetchGeneration: fetchGeneration
            )
        }
    }

    private func performAutoExtendFetch(
        seedTrackId: String?,
        excludedIds: Set<String>,
        queueGeneration: UInt64,
        fetchGeneration: UInt64
    ) async {
        defer { clearAutoExtendFetchTask(fetchGeneration: fetchGeneration) }

        do {
            try Task.checkCancellation()
            let tracks = try await libraryService.endlessExtension(
                seedTrackId: seedTrackId,
                targetSize: 50,
                excludedIds: excludedIds
            )
            try Task.checkCancellation()
            guard !tracks.isEmpty else {
                Logger.player.debug("Auto-extend fetch returned empty — library exhausted or offline without downloads")
                return
            }
            guard await isAutoExtendContextValid(queueGeneration: queueGeneration) else {
                Logger.player.debug("Discarded stale auto-extend result")
                return
            }
            try Task.checkCancellation()
            let appendedCount = await commitAutoExtendedTracks(
                tracks,
                queueGeneration: queueGeneration
            )
            guard appendedCount > 0 else {
                Logger.player.debug("Discarded stale or duplicate auto-extend tracks")
                return
            }
            Logger.player.info("Auto-extend appended \(appendedCount) tracks to queue")
        } catch is CancellationError {
            Logger.player.debug("Auto-extend fetch cancelled")
        } catch {
            Logger.player.debug("Auto-extend fetch failed: \(error, privacy: .public)")
        }
    }

    private func clearAutoExtendFetchTask(fetchGeneration: UInt64) {
        guard fetchGeneration == autoExtendFetchGeneration else { return }
        autoExtendFetchTask = nil
    }

    private func isAutoExtendContextValid(queueGeneration: UInt64) async -> Bool {
        guard queueGeneration == self.queueGeneration else { return false }
        return await MainActor.run {
            state.queueGeneration == queueGeneration
                && state.isAutoExtendEnabled
                && state.repeatMode == .off
                && !state.isLiveStream
        }
    }

    private func commitAutoExtendedTracks(
        _ tracks: [DisplayableSong],
        queueGeneration: UInt64
    ) async -> Int {
        guard !tracks.isEmpty, queueGeneration == self.queueGeneration else { return 0 }
        let previousNextTrackID = await queuedNextTrackID()
        let appendedCount = await MainActor.run {
            guard state.queueGeneration == queueGeneration,
                  state.isAutoExtendEnabled,
                  state.repeatMode == .off,
                  !state.isLiveStream
            else { return 0 }

            let existingIDs = Set(state.queue.map(\.id))
            let freshTracks = tracks.filter { !existingIDs.contains($0.id) }
            guard !freshTracks.isEmpty else { return 0 }
            if state.originalQueueEndIndex == nil {
                state.originalQueueEndIndex = state.queue.count
            }
            state.queue.append(contentsOf: freshTracks)
            return freshTracks.count
        }
        guard queueGeneration == self.queueGeneration, appendedCount > 0 else { return 0 }
        await invalidatePrefetchIfNextTrackChanged(
            from: previousNextTrackID,
            reason: "auto-extend supplied a next track"
        )
        await saveSession()
        return appendedCount
    }

    /// Truncates generated tracks after endless play is disabled, retaining the current track.
    nonisolated static func truncationTarget(boundary: Int?, currentIndex: Int, queueCount: Int) -> Int? {
        guard let boundary, boundary < queueCount else { return nil }
        let target = currentIndex < boundary ? boundary : currentIndex + 1
        return target < queueCount ? target : nil
    }

    private func truncateExtensions() async {
        let previousNextTrackID = await queuedNextTrackID()
        let (boundary, currentIndex, queueCount) = await MainActor.run {
            (state.originalQueueEndIndex, state.currentIndex, state.queue.count)
        }
        guard let target = Self.truncationTarget(boundary: boundary, currentIndex: currentIndex, queueCount: queueCount) else {
            // Still clear the boundary: with endless play off it no longer marks anything, and leaving it
            // set would make a later re-enable anchor onto a stale index.
            await MainActor.run { state.originalQueueEndIndex = nil }
            return
        }
        await MainActor.run {
            state.queue = Array(state.queue[0..<target])
            state.originalQueueEndIndex = nil
        }
        await invalidatePrefetchIfNextTrackChanged(
            from: previousNextTrackID,
            reason: "auto-extend tail changed next track"
        )
        Logger.player.info("Auto-extend tail truncated to \(target) of \(queueCount) (currentIndex=\(currentIndex), boundary=\(boundary ?? -1))")
    }

    // MARK: - Pause / Resume

    func pause() async {
        diagnosticStreamProbeTask?.cancel()
        playbackDiagnostics.record(.command(.pause))
        playbackDiagnostics.record(.pauseRequested(origin: PlaybackCommandOrigin.current, recoveringAudio: audioSystemRecovery != nil))
        queueBuildGeneration &+= 1
        transportIntentGeneration &+= 1
        cancelSeekPreparation()
        cancelAudioSystemRecovery()
        let transportGeneration = transportIntentGeneration
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        pendingSystemResume = nil
        isRestoringSession = false
        Logger.player.info("[AUDIO-INTENT] pause origin=user-or-remote")

        await waitForTransitionCommit()
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        beginTransitionCommit()
        defer { endTransitionCommit() }

        playbackProgressTracker.breakContinuity()
        engine.pause()
        // Update the button before deactivating the audio session, which can block briefly.
        await MainActor.run { state.playbackState = .paused }
        playbackDiagnostics.record(.playbackStateChanged(.paused))
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        audioSession.deactivate()
        stopProgressTimer()
        stopPositionSaveTimer()
        await pushPositionSnapshot(rate: 0.0)
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        await saveSession()
    }

    func resume() async {
        playbackDiagnostics.record(.command(.resume))
        queueBuildGeneration &+= 1
        transportIntentGeneration &+= 1
        cancelSeekPreparation()
        cancelAudioSystemRecovery()
        let transportGeneration = transportIntentGeneration
        let interruptionGeneration = audioInterruptionGeneration
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        pendingSystemResume = nil
        Logger.player.info("[AUDIO-INTENT] play origin=user-or-system")
        // An explicit Play is a fresh user intent and must remain able to recover even when the
        // previous path already exhausted its automatic retry budget.
        networkRecoveryAttemptBudget.reset()
        unavailableTrackIDs.removeAll()
        isRestoringSession = false

        if let reference = await MainActor.run(body: { state.currentTrack?.localFile }) {
            do {
                guard let localMusicStore else { throw LocalMusicError.folderAccess }
                _ = try await localMusicStore.access(reference)
            } catch {
                guard transportGeneration == transportIntentGeneration else { return }
                engine.pause()
                await MainActor.run {
                    state.playbackState = .paused
                    toastService.showError(LocalMusicError.unavailable.localizedDescription)
                }
                return
            }
        }
        let wasStoppedAtEndOfQueue = stoppedAtEndOfQueue
        let transition = await queueTransitionSnapshot()
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        let resumePlan = PlaybackTransitionPlanner.plan(
            for: .resumeRequested(stoppedAtEndOfQueue: wasStoppedAtEndOfQueue),
            snapshot: transition.planner
        )
        if wasStoppedAtEndOfQueue {
            stoppedAtEndOfQueue = false
        }
        if resumePlan == .restartQueue {
            try? await executeTransitionPlan(resumePlan, queue: transition.queue)
            return
        }

        // Cold restore, runtime error and network handover all need a new AVPlayerItem. `isReady`
        // only means `currentItem == nil`; a wedged item remains non-nil, so the track-specific
        // network marker must participate in this decision too.
        let coldStartSource: MediaSource?
        let coldStartTrackID: String?
        let coldStartDuration: TimeInterval?
        let coldStartPosition: TimeInterval?
        let resumeSnapshot = await MainActor.run {
            (
                trackID: state.currentTrack?.id,
                media: state.diagnosticMedia,
                playbackState: state.playbackState,
                duration: state.duration,
                position: state.position
            )
        }
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        let stateRequiresFreshItem: Bool
        if case .error = resumeSnapshot.playbackState {
            stateRequiresFreshItem = true
        } else {
            stateRequiresFreshItem = false
        }
        let pathRequiresFreshItem = resumeSnapshot.trackID == networkReloadRequiredTrackID
        let shouldStartFresh = engine.isReady || stateRequiresFreshItem || pathRequiresFreshItem

        if shouldStartFresh, let source = currentSource {
            coldStartSource = await refreshedColdStartSource() ?? source
            guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
            coldStartTrackID = resumeSnapshot.trackID ?? "restored"
            coldStartDuration = resumeSnapshot.duration
            coldStartPosition = resumeSnapshot.position
        } else {
            coldStartSource = nil
            coldStartTrackID = nil
            coldStartDuration = nil
            coldStartPosition = nil
        }

        await waitForTransitionCommit()
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        beginTransitionCommit()
        defer { endTransitionCommit() }

        if isMutedForRestore {
            engine.volume = await playbackPreferences.restoredVolume
            isMutedForRestore = false
        }
        await MainActor.run { state.playbackState = .playing }
        playbackDiagnostics.record(.playbackStateChanged(.playing))
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        configureAudioSessionIfNeeded(resumingInterruption: interruptionGeneration)
        playbackProgressTracker.resume(at: engine.progress)

        if let freshSource = coldStartSource,
           let trackID = coldStartTrackID,
           let restoredDuration = coldStartDuration,
           let restartPosition = coldStartPosition {
            if let info = pendingRestoreInfo, info.pause {
                pendingRestoreInfo = (seekTime: info.seekTime, pause: false)
            } else if pendingRestoreInfo == nil {
                pendingRestoreInfo = (seekTime: restartPosition, pause: false)
            }
            if let info = pendingRestoreInfo, info.seekTime > 0 {
                engine.volume = 0
                isMutedForRestore = true
            }
            currentSource = freshSource
            engine.cancelPreload()
            let playbackToken = engine.play(
                trackID: trackID,
                url: freshSource.url,
                headers: freshSource.customHeaders
            )
            registerActiveEnginePlayback(
                playbackToken,
                media: resumeSnapshot.media,
                playbackGeneration: playbackGeneration,
                transportIntentGeneration: transportGeneration
            )
            if networkReloadRequiredTrackID == trackID {
                networkRecoveryValidationToken = playbackToken
            }
            engine.setTrackDuration(restoredDuration)
        } else {
            if let activeEnginePlayback {
                self.activeEnginePlayback = ActiveEnginePlayback(
                    token: activeEnginePlayback.token,
                    playbackGeneration: playbackGeneration,
                    transportIntentGeneration: transportGeneration
                )
            }
            engine.resume()
        }
        await pushPositionSnapshot(rate: 1.0)
        guard transportGeneration == transportIntentGeneration, !Task.isCancelled else { return }
        startProgressTimer()
        startPositionSaveTimer()
    }

    /// Fresh download > cache > stream resolution for the cold-start resume path.
    /// Returns nil (caller keeps the stored source) when the track or server is
    /// unknown or resolution fails — local copies resolve without any network.
    private func refreshedColdStartSource() async -> MediaSource? {
        guard let track = await MainActor.run(body: { state.currentTrack }) else { return nil }
        let serverId = await MainActor.run { serverService.state.activeServer?.id }
        do {
            return try await resolveSource(track, serverId: serverId)
        } catch {
            Logger.player.warning("[RESTORE] cold-start re-resolve failed — keeping stored source: \(error, privacy: .public)")
            return nil
        }
    }

    func play(preparingQueue: @escaping @Sendable () async throws -> PreparedPlaybackQueue) async throws {
        queueBuildGeneration &+= 1
        let request = queueBuildGeneration
        let transport = transportIntentGeneration
        let queue = try await preparingQueue()
        guard request == queueBuildGeneration, transport == transportIntentGeneration,
              !Task.isCancelled else { return }
        if let mode = queue.repeatMode {
            await setRepeatMode(mode)
            guard request == queueBuildGeneration, transport == transportIntentGeneration,
                  !Task.isCancelled else { return }
        }
        try await play(tracks: queue.tracks, startIndex: queue.startIndex,
                       preparedPlayback: nil, engineTransition: nil, requestedOrder: queue.order)
    }

    func togglePlayPause() async {
        let isPlaying = await MainActor.run { state.wantsPlayback }
        if isPlaying { await pause() } else { await resume() }
    }

    // MARK: - Stop

    func stop() async {
        diagnosticStreamProbeTask?.cancel()
        playbackDiagnostics.record(.command(.stop))
        queueBuildGeneration &+= 1
        playbackGeneration &+= 1
        transportIntentGeneration &+= 1
        cancelSeekPreparation()
        cancelAudioSystemRecovery()
        let generation = playbackGeneration
        let transportGeneration = transportIntentGeneration
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        pendingSystemResume = nil
        networkReloadRequiredTrackID = nil
        networkRecoveryAttemptBudget.reset()
        await waitForTransitionCommit()
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        beginTransitionCommit()
        defer { endTransitionCommit() }

        await recordCurrentTrackPlayback(trigger: "stopped")
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        cancelPendingScrobble()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        cancelPendingInstantMix()
        stopProgressTimer()
        stopPositionSaveTimer()
        if isMutedForRestore {
            engine.volume = await playbackPreferences.restoredVolume
            isMutedForRestore = false
        }
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        autoExtendFetchTask?.cancel()
        autoExtendFetchTask = nil
        engine.stop()
        activeEnginePlayback = nil
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        audioSession.deactivate()
        playbackProgressTracker.reset()
        engine.applyReplayGain(dB: 0)
        currentSource = nil
        pendingRestoreInfo = nil
        isRestoringSession = false
        await nowPlayingService?.stop()
        await sessionService.clear()
        queueGeneration &+= 1
        let stoppedQueueGeneration = queueGeneration
        await MainActor.run {
            state.queueGeneration = stoppedQueueGeneration
            state.playbackState = .idle
            state.currentTrack = nil
            state.currentRadio = nil
            state.isSmartShuffleActive = false
            state.originalQueueEndIndex = nil
            state.queue = []
            state.position = 0
            state.duration = 0
        }
    }

    // MARK: - Seek

    nonisolated static func clampedSeekTarget(
        requested: TimeInterval,
        stateDuration: TimeInterval,
        engineDuration: TimeInterval
    ) -> TimeInterval? {
        guard requested.isFinite else { return nil }
        let knownDuration = engineDuration.isFinite && engineDuration > 0
            ? engineDuration : (stateDuration.isFinite ? stateDuration : 0)
        let nonnegative = max(requested, 0)
        return knownDuration > 0 ? min(nonnegative, knownDuration) : nonnegative
    }

    func seek(to position: TimeInterval) async {
        let initialGeneration = playbackGeneration
        let initialTransport = transportIntentGeneration
        await waitForTransitionCommit()
        guard initialGeneration == playbackGeneration, initialTransport == transportIntentGeneration else { return }
        let stateDuration = await MainActor.run { state.duration }
        let engineDuration = engine.duration
        guard let target = Self.clampedSeekTarget(
            requested: position,
            stateDuration: stateDuration,
            engineDuration: engineDuration
        ) else {
            Logger.player.warning("seek ignored — non-finite target")
            return
        }
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("seek ignored — live stream mode")
            return
        }
        guard initialGeneration == playbackGeneration, initialTransport == transportIntentGeneration else { return }
        seekGeneration &+= 1
        if audioSystemRecovery != nil {
            cancelSeekPreparation()
            audioSystemRecovery?.position = target
            invalidateAudioRecoveryPlayback()
            await MainActor.run { state.position = target }
            await pushPositionSnapshot(rate: 0)
            return
        }
        let requestedSeekGeneration = seekGeneration
        let requestedPlaybackGeneration = playbackGeneration
        let before = engine.progress
        let wasSeekable = engine.isSeekable
        Logger.player.info(
            "[SEEK] request target=\(target, format: .fixed(precision: 3))s before=\(before, format: .fixed(precision: 3))s stateDuration=\(stateDuration, format: .fixed(precision: 3))s engineDuration=\(engineDuration, format: .fixed(precision: 3))s seekable=\(wasSeekable, privacy: .public)"
        )
        let requestToken = activeEnginePlayback?.token
        playbackDiagnostics.record(.seekRequested(item: requestToken, target: target, position: before))
        if let source = currentSource, source.needsCompleteFileForSeeking {
            await seekInCompletedTranscode(source, to: target, seekID: requestedSeekGeneration)
            return
        }
        cancelSeekPreparation()
        // A jump in either direction invalidates both playhead samples. Keep the
        // recovery marker and retry budget, but stop comparing across the seek.
        if let requestToken, isCurrentEngineEvent(requestToken) {
            preparingSeek = requestedSeekGeneration
            cancelNetworkRecoveryProbe()
            cancelNetworkRecoveryValidation()
            // A manual seek can supersede the saved position before the first
            // playing callback or while its own seek is suspended.
            if isMutedForRestore { pendingRestoreInfo = nil }
        }
        // Finalize the current segment and start a fresh one so that only
        // audio actually heard after the seek point is counted in played time.
        playbackProgressTracker.breakContinuity()
        let succeeded = await engine.seek(to: target)
        let landed = engine.progress
        if preparingSeek == requestedSeekGeneration { preparingSeek = nil }
        let stale = requestedSeekGeneration != seekGeneration || requestedPlaybackGeneration != playbackGeneration
            || requestToken != activeEnginePlayback?.token
        playbackDiagnostics.record(.seekCompleted(
            item: requestToken, target: target, position: landed, succeeded: succeeded,
            stale: stale
        ))
        guard !stale else {
            Logger.player.debug("[SEEK] discarded stale completion for target=\(target, format: .fixed(precision: 3))s")
            return
        }
        if isMutedForRestore, let requestToken, isCurrentEngineEvent(requestToken) {
            guard succeeded else {
                _ = await finishFailedPlayback(error: .playbackPositionUnavailable,
                                               expectedPlaybackGeneration: requestedPlaybackGeneration,
                                               expectedTransportGeneration: initialTransport)
                return
            }
            let volume = await playbackPreferences.restoredVolume
            guard requestedSeekGeneration == seekGeneration, isCurrentEngineEvent(requestToken) else { return }
            engine.volume = volume
            isMutedForRestore = false
            isRestoringSession = false
        }
        if let requestToken, isCurrentEngineEvent(requestToken), let trackID = networkReloadRequiredTrackID {
            networkRecoveryValidationToken = requestToken
            if activeEngineState == .playing {
                armNetworkRecoveryValidation(playbackToken: requestToken, trackID: trackID)
            } else {
                await armNetworkRecoveryProbe(trackID: trackID, delay: networkRecoveryTiming.stallGrace, requireStall: true)
            }
        }
        guard succeeded else {
            Logger.player.warning(
                "[SEEK] failed target=\(target, format: .fixed(precision: 3))s landed=\(landed, format: .fixed(precision: 3))s"
            )
            await MainActor.run { state.position = landed.isFinite ? max(landed, 0) : before }
            await pushPositionSnapshot()
            return
        }
        let confirmedPosition = landed.isFinite ? max(landed, 0) : target
        playbackProgressTracker.setBaseline(confirmedPosition)
        await MainActor.run { state.position = confirmedPosition }
        Logger.player.info(
            "[SEEK] completed target=\(target, format: .fixed(precision: 3))s landed=\(confirmedPosition, format: .fixed(precision: 3))s"
        )
        await pushPositionSnapshot()
    }

    private func cancelSeekPreparation() {
        seekPreparation?.task.cancel()
        seekPreparation = nil
        preparingSeek = nil
    }

    private func seekInCompletedTranscode(_ source: MediaSource, to target: Double, seekID: UInt64) async {
        let generation = playbackGeneration
        let transport = transportIntentGeneration
        let originalToken = activeEnginePlayback?.token
        preparingSeek = seekID
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        defer {
            if preparingSeek == seekID {
                preparingSeek = nil
                seekPreparation = nil
            }
        }
        let snapshot = await MainActor.run {
            (track: state.currentTrack, playing: state.wantsPlayback, volume: playbackPreferences.restoredVolume)
        }
        guard seekID == seekGeneration, generation == playbackGeneration,
              transport == transportIntentGeneration, let track = snapshot.track else { return }
        let preparation: SeekPreparation
        if let existing = seekPreparation,
           existing.playbackGeneration == generation, existing.transportGeneration == transport,
           existing.token == originalToken, !existing.task.isCancelled {
            preparation = existing
            Logger.player.info("[SEEK] reusing pending transcode preparation target=\(target, format: .fixed(precision: 3))s")
        } else {
            seekPreparation?.task.cancel()
            let loader = seekFileLoader
            preparation = SeekPreparation(
                task: Task { try await loader(source) },
                playbackGeneration: generation, transportGeneration: transport,
                token: originalToken, started: ProcessInfo.processInfo.systemUptime
            )
            seekPreparation = preparation
            playbackDiagnostics.record(.seekBuffer(started: true, seconds: 0))
        }
        let task = preparation.task
        let completed: MediaSource
        do {
            completed = try await task.value
        } catch {
            guard seekID == seekGeneration, generation == playbackGeneration,
                  transport == transportIntentGeneration else { return }
            playbackDiagnostics.record(.operationFailed(item: originalToken, failure: PlaybackDiagnosticFailure(error)))
            playbackDiagnostics.record(.seekCompleted(item: originalToken, target: target, position: engine.progress, succeeded: false, stale: false))
            preparingSeek = nil
            seekPreparation = nil
            await MainActor.run { toastService.showError(MinidiscError.playbackPositionUnavailable.localizedDescription) }
            if activeEngineState != .playing, let token = activeEnginePlayback?.token {
                await armRecoveryForUnexpectedEngineStall(playbackToken: token)
            }
            return
        }
        guard !task.isCancelled, seekID == seekGeneration, generation == playbackGeneration,
              transport == transportIntentGeneration, activeEnginePlayback?.token == originalToken else { return }
        playbackDiagnostics.record(.seekBuffer(started: false, seconds: ProcessInfo.processInfo.systemUptime - preparation.started))
        await waitForTransitionCommit()
        guard seekID == seekGeneration, generation == playbackGeneration,
              transport == transportIntentGeneration, activeEnginePlayback?.token == originalToken else { return }
        beginTransitionCommit()
        var ownsCommit = true
        defer { if ownsCommit { endTransitionCommit() } }
        playbackProgressTracker.breakContinuity()
        cancelPendingPrefetch()
        engine.cancelPreload()
        pendingRestoreInfo = nil
        engine.volume = 0
        isMutedForRestore = true
        currentSource = completed
        networkReloadRequiredTrackID = nil
        let token = engine.play(trackID: track.id, url: completed.url, headers: completed.customHeaders)
        engine.pause()
        registerActiveEnginePlayback(token, media: .init(track), playbackGeneration: generation, transportIntentGeneration: transport)
        engine.setTrackDuration(track.duration)
        let succeeded = await engine.seek(to: target)
        let landed = engine.progress
        let stale = seekID != seekGeneration || generation != playbackGeneration || transport != transportIntentGeneration
        playbackDiagnostics.record(.seekCompleted(item: token, target: target, position: landed, succeeded: succeeded, stale: stale))
        // Pause/skip may arrive while AVPlayer seeks. Never resume over that newer intent.
        guard activeEnginePlayback?.token == token else { return }
        engine.volume = snapshot.volume
        isMutedForRestore = false
        guard !stale else { return }
        guard succeeded, landed.isFinite, abs(landed - target) < 2 else {
            endTransitionCommit()
            ownsCommit = false
            _ = await finishFailedPlayback(error: .playbackPositionUnavailable,
                expectedPlaybackGeneration: generation, expectedTransportGeneration: transport)
            return
        }
        playbackProgressTracker.setBaseline(landed)
        if snapshot.playing { engine.resume() }
        await MainActor.run {
            state.position = landed
            state.waitingReason = nil
        }
        await pushPositionSnapshot()
    }

    // MARK: - Skip

    func skipToNext() async throws {
        playbackDiagnostics.record(.command(.next))
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("skipToNext ignored — live stream mode")
            return
        }
        let transition = await queueTransitionSnapshot()
        let nextIndex = transition.planner.currentIndex + 1
        Logger.player.info("[TRANSITION] skipToNext: currentIndex=\(transition.planner.currentIndex) nextIndex=\(nextIndex) queueCount=\(transition.queue.count)")
        let plan = PlaybackTransitionPlanner.plan(
            for: .nextRequested,
            snapshot: transition.planner
        )
        try await executeTransitionPlan(plan, queue: transition.queue)
    }

    func skipToPrevious() async throws {
        playbackDiagnostics.record(.command(.previous))
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("skipToPrevious ignored — live stream mode")
            return
        }
        let transition = await queueTransitionSnapshot()
        let plan = PlaybackTransitionPlanner.plan(
            for: .previousRequested(position: transition.position),
            snapshot: transition.planner
        )
        try await executeTransitionPlan(plan, queue: transition.queue)
    }

    func selectQueueTrack(_ selection: QueueTrackSelection) async throws -> Bool {
        guard selection.queueGeneration == queueGeneration else {
            Logger.player.debug("[TRANSITION] ignored stale queue selection generation")
            return false
        }

        let resolved = await MainActor.run { () -> (index: Int, queue: [DisplayableSong])? in
            guard !state.isLiveStream,
                  let index = selection.resolve(in: state) else {
                return nil
            }
            return (index, state.queue)
        }
        guard selection.queueGeneration == queueGeneration,
              let resolved else {
            Logger.player.debug("[TRANSITION] ignored stale queue selection snapshot")
            return false
        }

        try await executeTransitionPlan(
            .playQueueItem(index: resolved.index, currentTrackOutcome: .skipped),
            queue: resolved.queue
        )

        return await MainActor.run {
            state.queueGeneration == selection.queueGeneration
                && state.currentIndex == resolved.index
                && state.currentTrack?.id == selection.destinationTrackID
        }
    }

    private func queueTransitionSnapshot() async -> (
        queue: [DisplayableSong],
        planner: PlaybackTransitionPlanner.Snapshot,
        position: TimeInterval
    ) {
        await MainActor.run {
            (
                state.queue,
                .init(
                    queueCount: state.queue.count,
                    currentIndex: state.currentIndex,
                    repeatMode: state.repeatMode
                ),
                state.position
            )
        }
    }

    private func executeTransitionPlan(
        _ plan: PlaybackTransitionPlanner.Plan,
        queue: [DisplayableSong],
        engineTransition: AudioEngineTrackEnd? = nil
    ) async throws {
        switch plan {
        case .playQueueItem(let index, let currentTrackOutcome):
            guard queue.indices.contains(index) else { return }
            wasTrackCompletedNaturally = currentTrackOutcome == .completed
            let next = queue[index]
            let preparedPlayback = takePreparedNextPlayback(trackID: next.id, queueIndex: index)
            if let promotedTrackID = engineTransition?.promotedPlayback?.trackID,
               promotedTrackID != next.id {
                Logger.player.error(
                    "[TRANSITION] engine promoted '\(promotedTrackID, privacy: .public)' but queue expects '\(next.id, privacy: .public)' — rebuilding expected item"
                )
            }
            Logger.player.info(
                "[TRANSITION] queue item \(index) → id=\(next.id, privacy: .public) title=\(next.title, privacy: .public) outcome=\(String(describing: currentTrackOutcome), privacy: .public)"
            )
            try await play(
                tracks: queue,
                startIndex: index,
                preparedPlayback: preparedPlayback,
                engineTransition: engineTransition
            )

        case .restartCurrent:
            await seek(to: 0)

        case .repeatCurrent:
            wasTrackCompletedNaturally = true
            await recordCurrentTrackPlayback(trigger: "repeat_one")
            wasTrackCompletedNaturally = false
            playbackProgressTracker.startTrack()
            if let source = currentSource {
                let track = await MainActor.run { state.currentTrack }
                let playbackToken = engine.play(
                    trackID: track?.id ?? "repeat",
                    url: source.url,
                    headers: source.customHeaders
                )
                registerActiveEnginePlayback(
                    playbackToken,
                    media: track.map { .init($0) },
                    playbackGeneration: playbackGeneration,
                    transportIntentGeneration: transportIntentGeneration
                )
            }

        case .stopAtEnd(let currentTrackOutcome):
            wasTrackCompletedNaturally = currentTrackOutcome == .completed
            await pauseAtEndOfQueue()

        case .restartQueue:
            guard !queue.isEmpty else { return }
            pendingRestoreInfo = nil
            try await play(tracks: queue, startIndex: 0)

        case .resumeCurrent:
            break
        }
    }

    // MARK: - Queue management

    func setRepeatMode(_ mode: RepeatMode) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("setRepeatMode ignored — live stream mode")
            return
        }
        if mode != .off, await MainActor.run(body: { state.isAutoExtendEnabled }) {
            await setAutoExtendEnabled(false)
        }
        let previousMode = await MainActor.run { state.repeatMode }
        await MainActor.run { state.repeatMode = mode }
        if previousMode == .one || mode == .one {
            invalidateStandbyPreload(reason: "repeat mode changed")
        }
        if previousMode == .off && mode != .off {
            await truncateExtensions()
        }
        // Deactivating loop may newly satisfy the auto-extend repeat guard — re-evaluate.
        if previousMode != .off && mode == .off {
            await evaluateAutoExtend()
        }
        await saveSession()
    }

    func toggleShuffle() async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("toggleShuffle ignored — live stream mode")
            return
        }
        let previousNextTrackID = await queuedNextTrackID()
        let isCurrentlyShuffled = await MainActor.run { state.isShuffled }
        if isCurrentlyShuffled {
            await restoreOriginalQueueOrder()
            await MainActor.run { state.isShuffled = false }
        } else {
            if await MainActor.run(body: { state.isAutoExtendEnabled }) {
                await setAutoExtendEnabled(false)
            }
            await shuffleUpNext()
            await MainActor.run { state.isShuffled = true }
        }
        await invalidatePrefetchIfNextTrackChanged(
            from: previousNextTrackID,
            reason: "shuffle order changed"
        )
        await saveSession()
    }

    private func shuffleUpNext() async {
        let (queue, currentIndex) = await MainActor.run { (state.queue, state.currentIndex) }
        originalQueueOrder = queue
        guard currentIndex + 1 < queue.count else { return }
        let head = Array(queue[...currentIndex])
        let shuffled = Array(queue[(currentIndex + 1)...]).shuffled()
        await MainActor.run { state.queue = head + shuffled }
    }

    private func restoreOriginalQueueOrder() async {
        guard let original = originalQueueOrder,
              let currentTrack = await MainActor.run(body: { state.currentTrack }),
              let restoredIndex = original.firstIndex(where: { $0.id == currentTrack.id })
        else { return }
        await MainActor.run {
            state.queue = original
            state.currentIndex = restoredIndex
        }
        originalQueueOrder = nil
    }

    func appendToQueue(_ tracks: [DisplayableSong]) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("appendToQueue ignored — live stream mode")
            return
        }
        let previousNextTrackID = await queuedNextTrackID()
        await MainActor.run {
            state.queue.append(contentsOf: tracks)
            // Once the user edits an already extended tail, a single integer can no longer distinguish
            // generated and intentional entries safely. Preserve everything rather than deleting user work.
            if state.originalQueueEndIndex != nil {
                state.originalQueueEndIndex = state.queue.count
            }
        }
        await invalidatePrefetchIfNextTrackChanged(
            from: previousNextTrackID,
            reason: "queue append changed next track"
        )
        await saveSession()
    }

    func playNext(_ songs: [DisplayableSong]) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("playNext ignored — live stream mode")
            return
        }
        let previousNextTrackID = await queuedNextTrackID()
        let (queue, currentIndex) = await MainActor.run { (state.queue, state.currentIndex) }
        if queue.isEmpty {
            do {
                try await play(tracks: songs, startIndex: 0)
            } catch {
                Logger.player.error("[PLAYBACK] playNext: play() failed on empty queue: \(error, privacy: .public)")
            }
        } else {
            let insertAt = min(currentIndex + 1, queue.count)
            await MainActor.run {
                state.queue.insert(contentsOf: songs, at: insertAt)
                if let boundary = state.originalQueueEndIndex, insertAt <= boundary {
                    state.originalQueueEndIndex = boundary + songs.count
                }
            }
            Logger.player.info("Inserted \(songs.count) song(s) at queue position \(insertAt)")
            await invalidatePrefetchIfNextTrackChanged(
                from: previousNextTrackID,
                reason: "Play Next changed next track"
            )
            await saveSession()
            if !songs.isEmpty {
                await presentQueueConfirmation(
                    String(localized: "\(songs.count) songs playing next"),
                    coverArtId: songs.first?.coverArtId
                )
            }
        }
    }

    func playNext(_ song: DisplayableSong) async {
        await playNext([song])
    }

    func addToQueue(_ songs: [DisplayableSong]) async {
        await appendToQueue(songs)
        // appendToQueue is also the silent leaf for background auto-extend, so the confirmation
        // lives here on the user-facing path. Re-check live stream: appendToQueue no-ops on radio.
        guard !songs.isEmpty,
              await MainActor.run(body: { !state.isLiveStream }) else { return }
        await presentQueueConfirmation(
            String(localized: "\(songs.count) songs added to queue"),
            coverArtId: songs.first?.coverArtId
        )
    }

    func addToQueue(_ song: DisplayableSong) async {
        await addToQueue([song])
    }

    private func presentQueueConfirmation(_ message: String, coverArtId: String? = nil) async {
        await MainActor.run { toastService.showConfirmation(message, coverArtId: coverArtId) }
    }

    func removeQueueTrack(_ selection: QueueTrackSelection) async -> QueueRemoval? {
        guard selection.queueGeneration == queueGeneration else { return nil }
        let previousNextTrackID = await queuedNextTrackID()
        guard let removal = await MainActor.run(body: { QueueEditing.remove(selection, from: state) }) else { return nil }
        guard removal.queueGeneration == queueGeneration else { return nil }
        originalQueueOrder = nil
        await invalidatePrefetchIfNextTrackChanged(from: previousNextTrackID, reason: "queue swipe removed next track")
        await saveSession()
        return removal
    }

    func restoreQueueTrack(_ removal: QueueRemoval) async -> Bool {
        guard removal.queueGeneration == queueGeneration else { return false }
        let previousNextTrackID = await queuedNextTrackID()
        guard await MainActor.run(body: { QueueEditing.restore(removal, in: state) }) else { return false }
        guard removal.queueGeneration == queueGeneration else { return false }
        originalQueueOrder = nil
        await invalidatePrefetchIfNextTrackChanged(from: previousNextTrackID, reason: "queue undo restored next track")
        await saveSession()
        return true
    }

    func moveQueueTrack(_ selection: QueueTrackSelection, toIndex: Int) async {
        guard selection.queueGeneration == queueGeneration else { return }
        let previousNextTrackID = await queuedNextTrackID()
        guard await MainActor.run(body: { QueueEditing.move(selection, to: toIndex, in: state) }),
              selection.queueGeneration == queueGeneration else { return }
        originalQueueOrder = nil
        await invalidatePrefetchIfNextTrackChanged(from: previousNextTrackID, reason: "queue drag changed next track")
        await saveSession()
    }

    func removeFromQueue(at index: Int) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("removeFromQueue ignored — live stream mode")
            return
        }
        let previousNextTrackID = await queuedNextTrackID()
        let (queueCount, currentIndex, isShuffled) = await MainActor.run {
            (state.queue.count, state.currentIndex, state.isShuffled)
        }
        guard index >= 0, index < queueCount else { return }
        guard index != currentIndex else {
            Logger.player.warning("removeFromQueue: index \(index) is current track — ignored")
            return
        }
        await MainActor.run {
            state.queue.remove(at: index)
            if index < state.currentIndex { state.currentIndex -= 1 }
            if let boundary = state.originalQueueEndIndex, index < boundary {
                state.originalQueueEndIndex = max(0, boundary - 1)
            }
        }
        if isShuffled { originalQueueOrder = nil }
        await invalidatePrefetchIfNextTrackChanged(
            from: previousNextTrackID,
            reason: "queue removal changed next track"
        )
        let newIdx = await MainActor.run { state.currentIndex }
        Logger.player.info("Removed track at \(index), currentIndex now \(newIdx)")
        await saveSession()
    }

    func moveInQueue(fromIndex: Int, toIndex: Int) async {
        guard await MainActor.run(body: { !state.isLiveStream }) else {
            Logger.player.debug("moveInQueue ignored — live stream mode")
            return
        }
        let previousNextTrackID = await queuedNextTrackID()
        let (queueCount, currentIndex, isShuffled) = await MainActor.run {
            (state.queue.count, state.currentIndex, state.isShuffled)
        }
        guard fromIndex >= 0, fromIndex < queueCount else { return }
        guard toIndex >= 0, toIndex <= queueCount else { return }
        guard fromIndex != toIndex else { return }
        await MainActor.run {
            // Replicates Array.move(fromOffsets:toOffset:) semantics without SwiftUI:
            // element ends up at toIndex-1 when fromIndex < toIndex, or toIndex otherwise.
            let song = state.queue.remove(at: fromIndex)
            let dest = fromIndex < toIndex ? toIndex - 1 : toIndex
            state.queue.insert(song, at: dest)
            if fromIndex == currentIndex {
                state.currentIndex = fromIndex < toIndex ? toIndex - 1 : toIndex
            } else if fromIndex < currentIndex && toIndex > currentIndex {
                state.currentIndex -= 1
            } else if fromIndex > currentIndex && toIndex <= currentIndex {
                state.currentIndex += 1
            }
            // Moving across the boundary destroys the contiguous-tail invariant. Keeping the queue is
            // safer than allowing a later toggle to truncate an intentional track.
            state.originalQueueEndIndex = nil
        }
        if isShuffled { originalQueueOrder = nil }
        await invalidatePrefetchIfNextTrackChanged(
            from: previousNextTrackID,
            reason: "queue reorder changed next track"
        )
        let newIdx = await MainActor.run { state.currentIndex }
        Logger.player.info("Moved track \(fromIndex)→\(toIndex), currentIndex now \(newIdx)")
        await saveSession()
    }

    // MARK: - Session persistence

    /// Lightweight position-only flush — called from scenePhase .inactive on iOS
    /// to protect the current position against a fast process kill.
    func saveCurrentPosition() async {
        guard await MainActor.run(body: { !state.isLiveStream && state.currentTrack != nil }) else { return }
        let pos = engine.progress
        guard pos > 0 else { return }
        await sessionService.savePosition(pos)
    }

    private func saveSession() async {
        let snapshot = await MainActor.run {
            SessionPayload(
                currentIndex: state.currentIndex,
                currentPosition: state.position,
                queue: state.queue,
                currentTrack: state.currentTrack,
                repeatMode: state.repeatMode,
                serverId: serverService.state.activeServer?.id
            )
        }
        await sessionService.save(playerState: snapshot)
    }

    func restoreSession() async {
        queueBuildGeneration &+= 1
        playbackGeneration &+= 1
        transportIntentGeneration &+= 1
        cancelSeekPreparation()
        cancelAudioSystemRecovery()
        let generation = playbackGeneration
        let transportGeneration = transportIntentGeneration

        let serverID = await MainActor.run { serverService.state.activeServer?.id }
        guard let data = await sessionService.loadRestoredSession(serverID: serverID) else { return }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ), data.queue.indices.contains(data.currentIndex) else { return }

        let track = data.queue[data.currentIndex]
        let restoredDuration = max(data.currentTrackDuration, track.duration)
        let nonnegativePosition = max(data.currentPosition, 0)
        let restoredPosition = restoredDuration > 0
            ? min(nonnegativePosition, restoredDuration)
            : nonnegativePosition
        queueGeneration &+= 1
        let restoredQueueGeneration = queueGeneration
        await MainActor.run {
            state.queueGeneration = restoredQueueGeneration
            state.queue = data.queue
            state.currentIndex = data.currentIndex
            state.currentTrack = track
            state.currentRadio = nil
            state.position = restoredPosition
            state.duration = restoredDuration
            state.repeatMode = data.repeatMode
            state.playbackState = .paused
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }

        // A session parked at the final duration resumes from queue index zero.
        if data.repeatMode == .off,
           data.currentIndex == data.queue.count - 1,
           data.currentTrackDuration > 0,
           data.currentPosition >= data.currentTrackDuration - 0.1 {
            stoppedAtEndOfQueue = true
            Logger.player.info("[RESTORE] session was parked at end of queue — resume will restart from track 0")
        }

        await prepareCurrentTrackForRestoration(
            track: track,
            position: restoredPosition,
            generation: generation,
            transportGeneration: transportGeneration
        )
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        Logger.player.info("Session restored: \(data.queue.count) tracks, index \(data.currentIndex), pos=\(restoredPosition, format: .fixed(precision: 1))s")
    }

    private func prepareCurrentTrackForRestoration(
        track: DisplayableSong,
        position: TimeInterval,
        generation: UInt64,
        transportGeneration: UInt64
    ) async {
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        // Set the guard immediately — before any await — so a network-path event cannot
        // race in during mediaResolver.resolve() and trigger a second play() call that would
        // consume pendingRestoreInfo before the deferred seek is applied.
        isRestoringSession = true
        defer {
            if generation == playbackGeneration,
               transportGeneration == transportIntentGeneration {
                isRestoringSession = false
            }
        }

        let activeServerID = await MainActor.run { serverService.state.activeServer?.id }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let serverId = track.usesSubsonicID ? activeServerID : nil
        guard serverId != nil || !track.usesSubsonicID else {
            Logger.player.warning("Session restore: no active server, skipping player prep")
            return
        }

        let source: MediaSource
        do {
            source = try await resolveSource(track, serverId: serverId)
        } catch {
            guard isCurrentPlaybackIntent(
                playbackGeneration: generation,
                transportIntentGeneration: transportGeneration
            ) else { return }
            Logger.player.error("Session restore: failed to resolve media — \(error)")
            await MainActor.run { state.isPlaybackAvailable = false }
            return
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }

        stopProgressTimer()
        currentSource = source
        networkReloadRequiredTrackID = nil
        cancelNetworkRecoveryValidation()
        networkRecoveryAttemptBudget.reset()
        // Seek to saved position on first play; pause flag cleared in resume() when user
        // explicitly starts playback, or kept if user hasn't tapped play yet.
        pendingRestoreInfo = (seekTime: position, pause: true)

        let config = await MainActor.run { replayGainSettings.config }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        engine.applyReplayGain(dB: ReplayGainService.gainDB(track: track, config: config))
        Logger.player.debug("[RESTORE] ReplayGain applied for '\(track.title, privacy: .public)'")

        // Session activation is intentionally deferred to the first user-triggered play.
        // Activating here would grab the audio route from other devices (e.g. Mac+AirPods)
        // before the user has indicated intent to listen.

        await MainActor.run { state.isPlaybackAvailable = true }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        Logger.player.info("Session restore: '\(track.title)' queued at \(position, format: .fixed(precision: 1))s (playback deferred)")

        // Install base metadata before resume sends its first position-only update.
        let duration = await MainActor.run { state.duration }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let artworkURL = await resolveArtworkURL(for: track)
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        let artworkHeaders: [String: String]
        do {
            artworkHeaders = try await serverService.activeConnection().credentials.customHeaders
        } catch {
            Logger.player.warning("[CREDENTIALS] activeCredentials failed, using empty headers: \(error, privacy: .public)")
            artworkHeaders = [:]
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: generation,
            transportIntentGeneration: transportGeneration
        ) else { return }
        await nowPlayingService?.update(with: NowPlayingSnapshot(
            title: track.title,
            artist: track.artist,
            album: track.albumName,
            duration: duration,
            position: position,
            playbackRate: 0.0,
            artworkURL: artworkURL,
            artworkHeaders: artworkHeaders,
            coverArtId: track.coverArtId,
            isLiveStream: false,
            radioStationName: nil,
            songId: track.id
        ))
    }

    // MARK: - Network-path recovery

    func handleNetworkPathChanged(_ event: NetworkPathEvent) async {
        if !event.isOnline { diagnosticStreamProbeTask?.cancel() }
        // Generation zero is the launch baseline. Reject duplicate or out-of-order events too: the
        // AsyncStream is newest-only and a cancelled SwiftUI task can finish after its replacement.
        guard event.generation > 0,
              event.generation > latestNetworkPathEvent.generation else { return }

        latestNetworkPathEvent = event
        guard audioSystemRecovery == nil else { return }
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        cancelPendingCacheDownload()
        // Local audio is independent of the network. AudioStreaming also keeps its remote
        // queue and reconnects natively; AVPlayer still needs a fresh remote standby item.
        let retainPreparedSource = preparedNextPlayback.map {
            $0.source.url.isFileURL || engine.preservesPreloadOnNetworkChange
        } ?? false
        if !retainPreparedSource {
            cancelPendingPrefetch()
            if !engine.preservesPreloadOnNetworkChange { engine.cancelPreload() }
        }

        let generation = playbackGeneration
        let transportGeneration = transportIntentGeneration
        let snapshot = await MainActor.run {
            (
                track: state.currentTrack,
                playbackState: state.playbackState,
                position: state.position,
                duration: state.duration,
                isAvailable: state.isPlaybackAvailable
            )
        }
        guard generation == playbackGeneration,
              transportGeneration == transportIntentGeneration else { return }

        // Preserve cold-session restoration: unlike an active stream failure, this path has no
        // AVPlayerItem yet and `isPlaybackAvailable` explicitly records that resolution failed.
        if event.isOnline,
           !snapshot.isAvailable,
           let track = snapshot.track,
           !isRestoringSession {
            Logger.player.info("Network path restored — re-preparing '\(track.title, privacy: .public)'")
            await prepareCurrentTrackForRestoration(
                track: track,
                position: snapshot.position,
                generation: generation,
                transportGeneration: transportGeneration
            )
            return
        }

        guard let track = snapshot.track else {
            networkReloadRequiredTrackID = nil
            return
        }
        let sourceIsRemote = currentSourceIsRemoteStream
        let action = Self.networkRecoveryAction(
            sourceIsRemoteStream: sourceIsRemote,
            isOnline: event.isOnline,
            playbackState: snapshot.playbackState
        )
        guard action != .none else {
            networkReloadRequiredTrackID = nil
            return
        }

        // Keep consuming any already-buffered audio while offline. The marker forces a fresh item
        // on explicit Resume, or arms recovery when AVPlayer later reports a real stall.
        networkReloadRequiredTrackID = track.id
        playbackDiagnostics.record(
            .networkRecovery(
                .marked(
                    pathGeneration: event.generation,
                    automatic: action == .armAutomaticRecovery
                )
            )
        )
        Logger.player.info(
            "[NETWORK-RECOVERY] path generation=\(event.generation, privacy: .public) online=\(event.isOnline, privacy: .public) marked track='\(track.id, privacy: .public)'"
        )

        guard action == .armAutomaticRecovery else { return }
        switch snapshot.playbackState {
        case .error:
            await armNetworkRecoveryProbe(trackID: track.id, delay: .seconds(1), requireStall: false)
        case .playing:
            // The engine may have emitted `.paused` while the path was offline. NWPath returning
            // online does not guarantee another KVO callback, so explicitly reassert the still-live
            // user intent now. `play()` is idempotent if buffered audio never stopped.
            if Self.shouldReassertPlaybackOnOnlinePath(
                sourceIsRemoteStream: sourceIsRemote,
                isOnline: event.isOnline,
                playbackState: snapshot.playbackState,
                position: snapshot.position,
                duration: snapshot.duration
            ) {
                configureAudioSessionIfNeeded()
                engine.resume()
                playbackDiagnostics.record(
                    .networkRecovery(.playbackReasserted(pathGeneration: event.generation))
                )
                Logger.player.info(
                    "[NETWORK-RECOVERY] reasserted playback on online path track='\(track.id, privacy: .public)'"
                )
            }
            // A satisfied Wi-Fi path can be published before DNS, the proxy, or the media server is
            // usable. Keep the audible item and rebuild only if its playhead actually stops moving.
            await armNetworkRecoveryProbe(trackID: track.id, delay: .seconds(2), requireStall: true)
        case .idle, .loading, .paused:
            // A seamless handover stays audible. Do not manufacture a gap; explicit Play rebuilds.
            break
        }
    }

    private func cancelNetworkRecoveryProbe() {
        networkRecoveryTask?.cancel()
        networkRecoveryTask = nil
        networkRecoveryTaskGeneration &+= 1
    }

    private func cancelNetworkRecoveryValidation() {
        networkRecoveryValidationTask?.cancel()
        networkRecoveryValidationTask = nil
        networkRecoveryValidationGeneration &+= 1
        networkRecoveryValidationToken = nil
    }

    /// A transient `.playing` is not enough to prove that a rebuilt HTTP item survived the new
    /// interface. Validate actual playhead movement after the restore seek before clearing the marker.
    private func armNetworkRecoveryValidation(
        playbackToken: AudioEnginePlaybackToken,
        trackID: String
    ) {
        guard preparingSeek == nil, networkRecoveryValidationTask == nil,
              networkRecoveryValidationToken == playbackToken,
              networkReloadRequiredTrackID == trackID else { return }

        let validationGeneration = networkRecoveryValidationGeneration
        let pathGeneration = latestNetworkPathEvent.generation
        let expectedPlaybackGeneration = playbackGeneration
        let expectedTransportGeneration = transportIntentGeneration
        let baselineProgress = engine.progress
        let validationDelay = networkRecoveryTiming.validationDelay

        networkRecoveryValidationTask = Task { [weak self] in
            do {
                try await Task.sleep(for: validationDelay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.performNetworkRecoveryValidation(
                playbackToken: playbackToken,
                trackID: trackID,
                pathGeneration: pathGeneration,
                expectedPlaybackGeneration: expectedPlaybackGeneration,
                expectedTransportGeneration: expectedTransportGeneration,
                validationGeneration: validationGeneration,
                baselineProgress: baselineProgress
            )
        }
    }

    private func performNetworkRecoveryValidation(
        playbackToken: AudioEnginePlaybackToken,
        trackID: String,
        pathGeneration: UInt64,
        expectedPlaybackGeneration: UInt64,
        expectedTransportGeneration: UInt64,
        validationGeneration: UInt64,
        baselineProgress: TimeInterval
    ) async {
        defer {
            if validationGeneration == networkRecoveryValidationGeneration {
                networkRecoveryValidationTask = nil
            }
        }
        guard !Task.isCancelled,
              validationGeneration == networkRecoveryValidationGeneration,
              pathGeneration == latestNetworkPathEvent.generation,
              (latestNetworkPathEvent.isOnline || !currentSourceIsRemoteStream),
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration,
              networkRecoveryValidationToken == playbackToken,
              networkReloadRequiredTrackID == trackID,
              isCurrentEngineEvent(playbackToken) else { return }

        let snapshot = await MainActor.run {
            (trackID: state.currentTrack?.id, playbackState: state.playbackState, duration: state.duration)
        }
        guard !Task.isCancelled,
              validationGeneration == networkRecoveryValidationGeneration,
              isCurrentEngineEvent(playbackToken),
              snapshot.trackID == trackID else { return }

        guard snapshot.playbackState == .playing else {
            // User/system pause wins. Keep the track marker so a later explicit Play opens a fresh item.
            networkRecoveryValidationToken = nil
            return
        }

        guard activeEngineState == .playing else {
            // A brief `.playing` followed by another wait must not validate the item merely because
            // it managed to move by a fraction of a second. The buffering callback owns the probe.
            networkRecoveryValidationToken = nil
            return
        }

        let progress = engine.progress
        switch Self.networkProgressValidationOutcome(
            baseline: baselineProgress,
            current: progress,
            duration: snapshot.duration
        ) {
        case .validated:
            networkRecoveryValidationToken = nil
            networkReloadRequiredTrackID = nil
            networkRecoveryAttemptBudget.reset()
            cancelNetworkRecoveryProbe()
            playbackDiagnostics.record(
                .networkRecovery(.progressValidated(pathGeneration: pathGeneration))
            )
            Logger.player.info(
                "[NETWORK-RECOVERY] rebuilt item validated by progress track='\(trackID, privacy: .public)'"
            )
            return
        case .deferToEndOfTrack:
            // Let the normal EOF transition own a clock parked at the end.
            networkRecoveryValidationToken = nil
            return
        case .retry:
            break
        }

        networkRecoveryValidationToken = nil
        playbackDiagnostics.record(
            .networkRecovery(.progressStalled(pathGeneration: pathGeneration))
        )
        Logger.player.warning(
            "[NETWORK-RECOVERY] rebuilt item did not advance track='\(trackID, privacy: .public)' — retrying"
        )
        // Startup grace may delay this probe for several seconds. Recheck that
        // the clock is still stalled before replacing a now-healthy item.
        await armNetworkRecoveryProbe(trackID: trackID, delay: .milliseconds(250), requireStall: true)
    }

    private func armNetworkRecoveryProbe(
        trackID: String,
        delay: Duration,
        requireStall: Bool
    ) async {
        // Keep one deadline per stalled item. KVO emits several paused/buffering callbacks
        // during a load: they must neither shorten the startup grace nor cancel a rebuild
        // already suspended in the resolver. Budget exhaustion is decided AFTER the wait.
        guard audioSystemRecovery == nil, preparingSeek == nil || activeEnginePlayback == nil,
              networkRecoveryTask == nil else { return }
        let pathGeneration = latestNetworkPathEvent.generation
        let requestGeneration = networkRecoveryTaskGeneration
        let expectedPlaybackGeneration = playbackGeneration
        let expectedTransportGeneration = transportIntentGeneration
        let baselineProgress = engine.progress
        let remainingStartupGrace = activeEnginePlayback == nil ? Duration.zero
            : networkRecoveryTiming.startupGrace - activeEngineStartedAt.duration(to: .now)
        let probeDelay = max(delay, remainingStartupGrace)
        let delayComponents = probeDelay.components
        playbackDiagnostics.record(.recoveryScheduled(
            item: activeEnginePlayback?.token, path: pathGeneration,
            delay: Double(delayComponents.seconds) + Double(delayComponents.attoseconds) / 1e18,
            baseline: baselineProgress, requireStall: requireStall
        ))

        networkRecoveryTask = Task { [weak self] in
            do {
                try await Task.sleep(for: probeDelay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            await self.performNetworkRecoveryProbe(
                trackID: trackID,
                pathGeneration: pathGeneration,
                expectedPlaybackGeneration: expectedPlaybackGeneration,
                expectedTransportGeneration: expectedTransportGeneration,
                requestGeneration: requestGeneration,
                baselineProgress: baselineProgress,
                requireStall: requireStall
            )
        }
    }

    private func performNetworkRecoveryProbe(
        trackID: String,
        pathGeneration: UInt64,
        expectedPlaybackGeneration: UInt64,
        expectedTransportGeneration: UInt64,
        requestGeneration: UInt64,
        baselineProgress: TimeInterval,
        requireStall: Bool
    ) async {
        defer {
            if requestGeneration == networkRecoveryTaskGeneration {
                networkRecoveryTask = nil
            }
        }
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              pathGeneration == latestNetworkPathEvent.generation,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration,
              networkReloadRequiredTrackID == trackID else { return }

        let snapshot = await MainActor.run {
            (
                track: state.currentTrack,
                playbackState: state.playbackState,
                position: state.position,
                duration: state.duration,
                serverID: state.currentTrack?.usesSubsonicID == true ? serverService.state.activeServer?.id : nil,
                replayGainConfig: replayGainSettings.config
            )
        }
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              pathGeneration == latestNetworkPathEvent.generation,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration,
              snapshot.track?.id == trackID,
              let track = snapshot.track,
              track.aurralFile != nil || snapshot.serverID != nil else { return }

        switch snapshot.playbackState {
        case .playing, .error:
            break
        case .idle, .loading, .paused:
            // A user pause/stop always wins. Keep the marker for the next explicit Resume.
            return
        }

        let currentProgress = engine.progress
        if requireStall, currentProgress > baselineProgress + 0.1 {
            await preserveAdvancingPlayback(trackID: trackID, pathGeneration: pathGeneration)
            return
        }

        // A stream URL is constructed locally; resolving it again cannot detect a deleted song.
        startDiagnosticStreamProbeIfNeeded()
        // Query getSong after a real failure/stall, while keeping the current item alive.
        let localSource: MediaSource? = if let serverID = snapshot.serverID {
            await mediaResolver.localSource(songId: trackID, serverId: serverID)
        } else { nil }
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration else { return }
        // A copy may have completed after this stream started. It can take over without
        // waiting for a server probe, including when the cellular path has gone offline.
        guard localSource != nil || latestNetworkPathEvent.isOnline else { return }
        let availability = if localSource != nil { MediaAvailability.available }
            else if let serverID = snapshot.serverID { await mediaResolver.availability(songId: trackID, serverId: serverID) }
            else { MediaAvailability.unknown }
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              pathGeneration == latestNetworkPathEvent.generation,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration,
              networkReloadRequiredTrackID == trackID else { return }
        playbackDiagnostics.record(.mediaAvailabilityChecked(availability, playbackGeneration: expectedPlaybackGeneration))

        // The server lookup itself may take time. Do not replace audio that recovered meanwhile.
        if engine.progress > currentProgress + 0.1 {
            await preserveAdvancingPlayback(trackID: trackID, pathGeneration: pathGeneration)
            return
        }
        if availability == .missing {
            networkRecoveryTask = nil
            networkRecoveryTaskGeneration &+= 1
            await handleUnavailableTrack(
                trackID: trackID,
                expectedPlaybackGeneration: expectedPlaybackGeneration,
                expectedTransportGeneration: expectedTransportGeneration
            )
            return
        }

        guard networkRecoveryAttemptBudget.canAttempt(trackID: trackID, pathGeneration: pathGeneration) else {
            playbackDiagnostics.record(.networkRecovery(.retryBudgetExhausted(pathGeneration: pathGeneration)))
            networkRecoveryTask = nil
            networkRecoveryTaskGeneration &+= 1
            _ = await finishFailedPlayback(
                error: .timeout,
                expectedPlaybackGeneration: expectedPlaybackGeneration,
                expectedTransportGeneration: expectedTransportGeneration
            )
            return
        }
        guard let attempt = networkRecoveryAttemptBudget.beginAttempt(
            trackID: trackID,
            pathGeneration: pathGeneration
        ) else { return }
        playbackDiagnostics.record(
            .networkRecovery(
                .attemptStarted(number: attempt, pathGeneration: pathGeneration)
            )
        )
        await MainActor.run {
            guard state.currentTrack?.id == trackID, state.wantsPlayback else { return }
            state.waitingReason = .reconnecting
        }
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration else { return }

        let freshSource: MediaSource
        do {
            if let localSource {
                freshSource = localSource
            } else {
                freshSource = try await resolveSource(track, serverId: snapshot.serverID)
            }
        } catch {
            guard !Task.isCancelled,
                  requestGeneration == networkRecoveryTaskGeneration,
                  expectedPlaybackGeneration == playbackGeneration,
                  expectedTransportGeneration == transportIntentGeneration else { return }
            playbackDiagnostics.record(.operationFailed(
                item: activeEnginePlayback?.token, failure: PlaybackDiagnosticFailure(error)
            ))
            playbackDiagnostics.record(
                .networkRecovery(
                    .sourceRefreshFailed(number: attempt, pathGeneration: pathGeneration)
                )
            )
            Logger.player.warning(
                "[NETWORK-RECOVERY] source refresh attempt=\(attempt, privacy: .public) failed track='\(trackID, privacy: .public)': \(error, privacy: .public)"
            )
            networkRecoveryTask = nil
            networkRecoveryTaskGeneration &+= 1
            await armNetworkRecoveryProbe(trackID: trackID, delay: networkRecoveryTiming.retryDelay, requireStall: false)
            return
        }
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              pathGeneration == latestNetworkPathEvent.generation,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration,
              networkReloadRequiredTrackID == trackID else { return }

        await waitForTransitionCommit()
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              pathGeneration == latestNetworkPathEvent.generation,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration,
              networkReloadRequiredTrackID == trackID else { return }

        // Resolution and the transition gate can suspend while the existing decoder recovers.
        // Check the clock again at the commit point, before cancelling buffers or muting audio.
        let latestProgress = engine.progress
        if latestProgress > currentProgress + 0.1 {
            await preserveAdvancingPlayback(trackID: trackID, pathGeneration: pathGeneration)
            return
        }
        let resumePosition = max(max(currentProgress, snapshot.position), latestProgress.isFinite ? latestProgress : 0)
        beginTransitionCommit()
        var ownsTransitionCommit = true
        defer {
            if ownsTransitionCommit {
                endTransitionCommit()
            }
        }

        // This is the same logical track, not a skip: preserve queue/index, stats and scrobble state.
        // The existing `.playing` callback consumes pendingRestoreInfo, seeks, then unmutes.
        playbackProgressTracker.breakContinuity()
        stopProgressTimer()
        stopPositionSaveTimer()
        cancelPendingPrefetch()
        cancelNetworkRecoveryValidation()
        engine.cancelPreload()

        pendingRestoreInfo = (seekTime: resumePosition, pause: false)
        if resumePosition > 0 {
            engine.volume = 0
            isMutedForRestore = true
        }
        currentSource = freshSource
        playbackDiagnostics.record(.sourcePrepared(diagnosticSourceKind(freshSource)))
        engine.applyReplayGain(dB: ReplayGainService.gainDB(track: track, config: snapshot.replayGainConfig))
        configureAudioSessionIfNeeded()
        let token = engine.play(
            trackID: trackID,
            url: freshSource.url,
            headers: freshSource.customHeaders
        )
        registerActiveEnginePlayback(
            token,
            media: .init(track),
            playbackGeneration: expectedPlaybackGeneration,
            transportIntentGeneration: expectedTransportGeneration
        )
        networkRecoveryValidationToken = token
        engine.setTrackDuration(snapshot.duration)

        await MainActor.run {
            state.playbackState = .playing
            state.isPlaybackAvailable = true
            state.position = resumePosition
        }
        guard expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration else { return }
        startProgressTimer()
        startPositionSaveTimer()
        endTransitionCommit()
        ownsTransitionCommit = false
        await pushPositionSnapshot(rate: 1.0)
        playbackDiagnostics.record(
            .networkRecovery(
                .itemRebuilt(number: attempt, pathGeneration: pathGeneration)
            )
        )
        Logger.player.info(
            "[NETWORK-RECOVERY] rebuild attempt=\(attempt, privacy: .public) track='\(trackID, privacy: .public)' at \(resumePosition, format: .fixed(precision: 1))s"
        )
        guard !Task.isCancelled,
              requestGeneration == networkRecoveryTaskGeneration,
              expectedPlaybackGeneration == playbackGeneration,
              expectedTransportGeneration == transportIntentGeneration else { return }
        // Every attempt, including the last, gets a full startup window even if no more
        // callbacks arrive. Retire this task without cancelling the task executing this method.
        networkRecoveryTask = nil
        networkRecoveryTaskGeneration &+= 1
        await armNetworkRecoveryProbe(trackID: trackID, delay: networkRecoveryTiming.stallGrace, requireStall: true)
    }

    private func preserveAdvancingPlayback(trackID: String, pathGeneration: UInt64) async {
        if activeEngineState == .playing {
            cancelNetworkRecoveryValidation()
            networkReloadRequiredTrackID = nil
            networkRecoveryAttemptBudget.reset()
            playbackDiagnostics.record(.networkRecovery(.progressValidated(pathGeneration: pathGeneration)))
            return
        }
        // AudioStreaming may report buffering while decoded audio is still being rendered.
        // Keep observing it: clearing the watchdog would miss a later stall with no new callback.
        networkRecoveryTask = nil
        networkRecoveryTaskGeneration &+= 1
        await armNetworkRecoveryProbe(trackID: trackID, delay: networkRecoveryTiming.stallGrace, requireStall: true)
    }

    /// Serializes terminal failure against an in-flight play/skip commit. Stale timeouts can
    /// never stop a newer track or overwrite a user pause.
    private func finishFailedPlayback(
        error: MinidiscError,
        resume: PlaybackDiagnosticFailure.Resume? = nil,
        expectedPlaybackGeneration: UInt64,
        expectedTransportGeneration: UInt64
    ) async -> Bool {
        await waitForTransitionCommit()
        guard isCurrentPlaybackIntent(
            playbackGeneration: expectedPlaybackGeneration,
            transportIntentGeneration: expectedTransportGeneration
        ) else { return false }
        beginTransitionCommit()
        defer { endTransitionCommit() }
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        networkReloadRequiredTrackID = nil
        playbackProgressTracker.breakContinuity()
        stopProgressTimer()
        stopPositionSaveTimer()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        pendingRestoreInfo = nil
        playbackDiagnostics.record(.operationFailed(item: activeEnginePlayback?.token,
                                                    failure: PlaybackDiagnosticFailure(error, resume: resume)))
        engine.stop()
        activeEnginePlayback = nil
        activeEngineState = nil
        if isMutedForRestore {
            engine.volume = await playbackPreferences.restoredVolume
            isMutedForRestore = false
        }
        guard isCurrentPlaybackIntent(
            playbackGeneration: expectedPlaybackGeneration,
            transportIntentGeneration: expectedTransportGeneration
        ) else { return false }
        await MainActor.run { state.playbackState = .error(error) }
        playbackDiagnostics.record(.playbackStateChanged(.error))
        await pushPositionSnapshot(rate: 0)
        return isCurrentPlaybackIntent(
            playbackGeneration: expectedPlaybackGeneration,
            transportIntentGeneration: expectedTransportGeneration
        )
    }

    private func handleUnavailableTrack(
        trackID: String,
        expectedPlaybackGeneration: UInt64,
        expectedTransportGeneration: UInt64
    ) async {
        guard await finishFailedPlayback(
            error: .mediaNotFound(songId: trackID),
            expectedPlaybackGeneration: expectedPlaybackGeneration,
            expectedTransportGeneration: expectedTransportGeneration
        ) else { return }
        let transition = await queueTransitionSnapshot()
        guard isCurrentPlaybackIntent(
            playbackGeneration: expectedPlaybackGeneration,
            transportIntentGeneration: expectedTransportGeneration
        ) else { return }
        unavailableTrackIDs.insert(trackID)
        let nextIndex = PlaybackTransitionPlanner.nextIndexAfterUnavailableTrack(
            trackIDs: transition.queue.map(\.id),
            currentIndex: transition.planner.currentIndex,
            repeatMode: transition.planner.repeatMode,
            unavailableTrackIDs: unavailableTrackIDs
        )
        playbackDiagnostics.record(.unavailableTrackSkipped(hasNext: nextIndex != nil))
        await toastService.show(
            String(localized: "This song is no longer available on the server."),
            style: .error
        )
        guard let nextIndex,
              isCurrentPlaybackIntent(
                  playbackGeneration: expectedPlaybackGeneration,
                  transportIntentGeneration: expectedTransportGeneration
              ) else { return }
        do {
            try await play(
                tracks: transition.queue,
                startIndex: nextIndex,
                preparedPlayback: nil,
                engineTransition: nil,
                skippingUnavailableTracks: true
            )
        } catch {
            // play restores the prior error if source resolution fails. Keep the queue and
            // explicit transport controls available instead of recursing on uncertain failures.
            Logger.player.warning("[PLAYBACK] could not advance after an unavailable song")
        }
    }

    // MARK: - Position save timer

    private func startPositionSaveTimer() {
        stopPositionSaveTimer()
        positionSaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { break }
                await self.performPositionSaveTick()
            }
        }
    }

    private func performPositionSaveTick() async {
        guard !isRestoringSession else { return }
        // Non-seekable streams cannot restore position; skip persistence and the MainActor hop.
        guard engine.isSeekable else { return }
        let (isPlaying, pos) = await MainActor.run {
            (state.playbackState == .playing, state.position)
        }
        guard isPlaying else { return }
        await sessionService.savePosition(pos)
    }

    private func stopPositionSaveTimer() {
        positionSaveTask?.cancel()
        positionSaveTask = nil
    }

    // MARK: - Progress timer

    private func startDiagnosticStreamProbeIfNeeded() {
        let now = ProcessInfo.processInfo.systemUptime
        guard playbackDiagnostics.networkProbesEnabled, latestNetworkPathEvent.isOnline,
              now - lastDiagnosticStreamProbeAt >= 300,
              case .stream(let url, let headers) = currentSource else { return }
        lastDiagnosticStreamProbeAt = now
        diagnosticStreamProbeTask?.cancel()
        let diagnostics = playbackDiagnostics
        let token = activeEnginePlayback?.token
        diagnostics.record(.streamProbeStarted(item: token))
        diagnosticStreamProbeTask = Task {
            let result = await PlaybackStreamProbe.run(url: url, headers: headers)
            diagnostics.record(.streamProbe(item: token, result: result))
        }
    }

    private func startProgressTimer() {
        stopProgressTimer()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self else { break }
                await self.performProgressTick()
            }
        }
    }

    private func performProgressTick() async {
        // A replacement item starts at zero. Until its restore seek completes, that clock is
        // not the listening position and must not overwrite the checkpoint used by the next retry.
        guard audioSystemRecovery == nil, pendingRestoreInfo == nil, !isMutedForRestore else { return }
        let progress = engine.progress
        let audioDuration = engine.duration
        if activeEngineState == .playing {
            let outputs = currentAudioRouteOutputs()
            if !outputs.isEmpty { lastKnownAudioOutputs = outputs }
            playbackDiagnostics.recordProgress(progress)
        }
        let durationSnapshot = await MainActor.run {
            // Catalogue durations are only the initial fallback. A parsed duration can be
            // shorter as well as longer; retaining the largest estimate misaligns the scrubber
            // with EOF. Preserve sub-second precision and ignore unavailable/invalid values.
            let shouldRefineEngineDuration = audioDuration.isFinite && audioDuration > 0
                && (!state.duration.isFinite || abs(audioDuration - state.duration) > 0.05)
            if shouldRefineEngineDuration {
                state.duration = audioDuration
            }
            // Never turn the playhead into a fake duration. If an estimate is too short,
            // growing duration to `progress` leaves the player permanently at -0:00 and makes
            // a seek-to-end target the current position. Keep both facts independently visible.
            state.position = max(progress, 0)
            return (
                trackID: state.currentTrack?.id,
                duration: state.duration,
                shouldRefineEngineDuration: shouldRefineEngineDuration
            )
        }
        if durationSnapshot.shouldRefineEngineDuration {
            engine.setTrackDuration(audioDuration)
        }
        if let trackID = durationSnapshot.trackID,
           progress > durationSnapshot.duration + 0.5 {
            logDurationMismatchIfNeeded(
                trackID: trackID,
                progress: progress,
                stateDuration: durationSnapshot.duration,
                engineDuration: audioDuration
            )
        }
        await accumulatePlaybackProgress(progress)
        await periodicNowPlayingPush(elapsed: progress)
        await checkScrobbleThreshold()
        await checkPrefetchThreshold()
    }

    private func stopProgressTimer() {
        progressTask?.cancel()
        progressTask = nil
    }

    private func logDurationMismatchIfNeeded(
        trackID: String,
        progress: Double,
        stateDuration: Double,
        engineDuration: Double
    ) {
        guard durationMismatchLoggedTrackID != trackID else { return }
        durationMismatchLoggedTrackID = trackID
        Logger.player.warning(
            "[DURATION] playhead exceeded advertised duration — track=\(trackID, privacy: .public) position=\(progress, format: .fixed(precision: 3))s stateDuration=\(stateDuration, format: .fixed(precision: 3))s engineDuration=\(engineDuration, format: .fixed(precision: 3))s"
        )
    }

    // MARK: - Scrobble

    private func cancelPendingScrobble() {
        subsonicPlayingNowTask?.cancel()
        subsonicPlayingNowTask = nil
        playingNowTask?.cancel()
        playingNowTask = nil
        lastFMNowPlayingTask?.cancel()
        lastFMNowPlayingTask = nil
    }

    private func checkScrobbleThreshold() async {
        guard let song = await MainActor.run(body: { state.currentTrack }) else { return }
        if playbackProgressTracker.shouldReportNowPlaying() {
            lastFMNowPlayingTask?.cancel()
            lastFMNowPlayingTask = Task { @MainActor [state, lastFMService] in
                guard state.playbackState == .playing, !state.isLiveStream,
                      state.currentTrack?.id == song.id else { return }
                await lastFMService.notifyTrackStarted(song: song)
            }
        }
        fireScrobbleIfThresholdMet(song: song)
    }

    // Synchronous split keeps the tracker's one-shot threshold mutation free of reentrancy.
    private func fireScrobbleIfThresholdMet(song: DisplayableSong) {
        let songId = song.id
        guard let startDate = playbackProgressTracker.scrobbleStartDateIfThresholdMet(
            trackDuration: song.duration
        ) else {
            return
        }
        if song.usesSubsonicID {
            Task { [libraryService] in
                await libraryService.scrobble(songId: songId, submission: true)
            }
        }
        Task { [listenBrainzService] in
            await listenBrainzService.notifyScrobbleThreshold(song: song, startDate: startDate)
        }
        Task { [lastFMService] in
            await lastFMService.notifyScrobbleThreshold(song: song, startDate: startDate)
        }
    }

    private func cancelPendingCacheDownload() {
        cacheDownloadTask?.cancel()
        cacheDownloadTask = nil
    }

    // MARK: - Crossfade prefetch

    private func cancelPendingPrefetch() {
        prefetchGeneration &+= 1
        prefetchScheduled = false
        preparedNextPlayback = nil
    }

    private func invalidateStandbyPreload(reason: String) {
        let hadPendingWork = prefetchScheduled || preparedNextPlayback != nil
        cancelPendingPrefetch()
        engine.cancelPreload()
        if hadPendingWork {
            Logger.player.debug("[PREFETCH] invalidated standby: \(reason, privacy: .public)")
        }
    }

    private func refreshStandbyPreload() async {
        guard let prepared = preparedNextPlayback else {
            // A pending resolver captured the old settings; let the next tick retry it.
            cancelPendingPrefetch()
            return
        }
        let next = await MainActor.run {
            let index = state.currentIndex + 1
            return state.queue.indices.contains(index) ? state.queue[index] : nil
        }
        guard let next, next.id == prepared.trackID else { return }
        await preloadNextForGapless(
            nextSong: next, serverId: prepared.serverID,
            generation: prepared.playbackGeneration,
            prefetchGeneration: prepared.prefetchGeneration,
            resolvedSource: prepared.source
        )
    }

    private func queuedNextTrackID() async -> String? {
        await MainActor.run {
            let index = state.currentIndex + 1
            return state.queue.indices.contains(index) ? state.queue[index].id : nil
        }
    }

    private func invalidatePrefetchIfNextTrackChanged(
        from previousNextTrackID: String?,
        reason: String
    ) async {
        let currentNextTrackID = await queuedNextTrackID()
        guard previousNextTrackID != currentNextTrackID else { return }
        invalidateStandbyPreload(reason: reason)
    }

    private func takePreparedNextPlayback(
        trackID: String,
        queueIndex: Int
    ) -> PreparedNextPlayback? {
        guard let preparedNextPlayback,
              preparedNextPlayback.trackID == trackID,
              preparedNextPlayback.playbackGeneration == playbackGeneration,
              preparedNextPlayback.prefetchGeneration == prefetchGeneration,
              preparedNextPlayback.expectedCurrentIndex + 1 == queueIndex else { return nil }
        self.preparedNextPlayback = nil
        return preparedNextPlayback
    }

    nonisolated static func shouldSchedulePrefetch(crossfadeDuration: Double, remaining: Double) -> Bool {
        remaining <= max(0, crossfadeDuration) + 15.0
    }

    nonisolated static func shouldProtectTransitionFromCaching(crossfadeDuration: Double, remaining: Double) -> Bool {
        remaining <= max(0, crossfadeDuration) + 30.0
    }

    nonisolated static func effectiveCrossfadeOverlap(
        duration: Double,
        disableForGapless: Bool,
        isGaplessPair: Bool
    ) -> Double {
        guard duration > 0 else { return 0 }
        return disableForGapless && isGaplessPair ? 0 : duration
    }

    private func checkPrefetchThreshold() async {
        updatePlaybackRoute(outputs: currentAudioRouteOutputs())
        guard !prefetchScheduled else { return }
        // Read only tick scalars here; copying a large queue every 500 ms is unnecessary.
        let (currentIndex, duration, position, hasNextTrack, repeatMode) = await MainActor.run {
            let nextIndex = state.currentIndex + 1
            return (
                state.currentIndex,
                state.duration,
                state.position,
                state.queue.indices.contains(nextIndex),
                state.repeatMode
            )
        }
        guard duration > 0, hasNextTrack, repeatMode != .one else { return }
        let remaining = duration - position
        if cacheDownloadTask != nil,
           PlayerService.shouldProtectTransitionFromCaching(
               crossfadeDuration: crossfadeConfig.duration,
               remaining: remaining
           ) {
            Logger.player.debug(
                "[CACHE] cancelling background download before standby preload (remaining=\(String(format: "%.1f", remaining))s)"
            )
            cancelPendingCacheDownload()
        }
        guard PlayerService.shouldSchedulePrefetch(crossfadeDuration: crossfadeConfig.duration, remaining: remaining) else { return }

        let nextIndex = currentIndex + 1
        let resolved: (nextSong: DisplayableSong, serverId: UUID?)? = await MainActor.run {
            guard state.queue.indices.contains(nextIndex) else { return nil }
            let next = state.queue[nextIndex]
            let serverId = next.usesSubsonicID ? serverService.state.activeServer?.id : nil
            guard !next.usesSubsonicID || serverId != nil else { return nil }
            return (next, serverId)
        }
        guard let resolved else { return }

        prefetchScheduled = true
        Logger.player.debug("[PREFETCH] scheduling standby preload for '\(resolved.nextSong.title, privacy: .public)' (remaining=\(String(format: "%.1f", remaining))s)")
        let generation = playbackGeneration
        let requestedPrefetchGeneration = prefetchGeneration
        await preloadNextForGapless(
            nextSong: resolved.nextSong,
            serverId: resolved.serverId,
            generation: generation,
            prefetchGeneration: requestedPrefetchGeneration
        )
    }

    /// Preloads the next item except under Repeat One; album pairs can suppress crossfade.
    private func preloadNextForGapless(
        nextSong: DisplayableSong,
        serverId: UUID?,
        generation: UInt64,
        prefetchGeneration: UInt64,
        resolvedSource: MediaSource? = nil
    ) async {
        let songId = nextSong.id
        guard await isPrefetchContextValid(
            songId: songId,
            serverId: serverId,
            generation: generation,
            prefetchGeneration: prefetchGeneration
        ) else { return }
        let repeatMode = await MainActor.run { state.repeatMode }
        guard repeatMode != .one else { return }

        let isPair = await isNextAlbumSequencePair(songId: songId)
        let source: MediaSource
        if let resolvedSource {
            source = resolvedSource
        } else if let resolved = try? await resolveSource(nextSong, serverId: serverId) {
            source = resolved
        } else {
            Logger.player.warning("[CROSSFADE] unable to resolve next track '\(songId, privacy: .public)' for preload")
            return
        }
        guard await isPrefetchContextValid(
            songId: songId,
            serverId: serverId,
            generation: generation,
            prefetchGeneration: prefetchGeneration
        ) else {
            Logger.player.debug("[PREFETCH] discarded stale preload for '\(songId, privacy: .public)'")
            return
        }
        let replayGainConfig = await MainActor.run { replayGainSettings.config }
        guard await isPrefetchContextValid(
            songId: songId,
            serverId: serverId,
            generation: generation,
            prefetchGeneration: prefetchGeneration
        ) else {
            Logger.player.debug("[PREFETCH] discarded stale ReplayGain preload for '\(songId, privacy: .public)'")
            return
        }
        let replayGainDB = ReplayGainService.gainDB(track: nextSong, config: replayGainConfig)
        let expectedCurrentIndex = await MainActor.run { state.currentIndex }
        guard await isPrefetchContextValid(
            songId: songId,
            serverId: serverId,
            generation: generation,
            prefetchGeneration: prefetchGeneration
        ) else { return }
        // A route/settings change may occur while resolution is suspended.
        let overlap = playbackRoute == .airPlay ? 0 : Self.effectiveCrossfadeOverlap(
            duration: crossfadeConfig.duration,
            disableForGapless: crossfadeConfig.disableForGapless,
            isGaplessPair: isPair
        )
        engine.preloadNext(
            trackID: songId,
            url: source.url,
            headers: source.customHeaders,
            crossfadeDuration: overlap,
            replayGainDB: replayGainDB
        )
        playbackDiagnostics.record(.audioSession(.transitionPrepared(crossfade: overlap > 0)))
        preparedNextPlayback = PreparedNextPlayback(
            trackID: songId,
            serverID: serverId,
            source: source,
            playbackGeneration: generation,
            prefetchGeneration: prefetchGeneration,
            expectedCurrentIndex: expectedCurrentIndex
        )
        Logger.player.info(
            "[CROSSFADE] preloaded next='\(songId, privacy: .public)' configured=\(self.crossfadeConfig.duration, format: .fixed(precision: 1))s gaplessPair=\(isPair, privacy: .public) overlap=\(overlap, format: .fixed(precision: 1))s replayGain=\(replayGainDB, format: .fixed(precision: 2))dB"
        )
    }

    private func isPrefetchContextValid(
        songId: String,
        serverId: UUID?,
        generation: UInt64,
        prefetchGeneration: UInt64
    ) async -> Bool {
        guard generation == playbackGeneration,
              prefetchGeneration == self.prefetchGeneration,
              !Task.isCancelled else { return false }
        let valid = await MainActor.run {
            let nextIndex = state.currentIndex + 1
            return state.queue.indices.contains(nextIndex)
                && (!state.queue[nextIndex].usesSubsonicID || serverService.state.activeServer?.id == serverId)
                && state.queue[nextIndex].id == songId
                && state.currentTrack != nil
        }
        return valid && generation == playbackGeneration
            && prefetchGeneration == self.prefetchGeneration && !Task.isCancelled
    }

    private func isNextAlbumSequencePair(songId: String) async -> Bool {
        await MainActor.run {
            let nextIndex = state.currentIndex + 1
            guard let current = state.currentTrack,
                  state.queue.indices.contains(nextIndex) else { return false }
            let next = state.queue[nextIndex]
            guard next.id == songId else { return false }
            return PlayerService.isAlbumSequencePair(
                currentAlbumId: current.albumId ?? current.aurralFile?.albumKey,
                currentDiscNumber: current.discNumber,
                currentTrackNumber: current.trackNumber,
                nextAlbumId: next.albumId ?? next.aurralFile?.albumKey,
                nextDiscNumber: next.discNumber,
                nextTrackNumber: next.trackNumber
            )
        }
    }

    // MARK: - Album sequence pairing

    /// Identifies adjacent album tracks without pretending the server exposes a true gapless tag.
    /// It handles ordinary track increments and the common disc N → disc N+1, track 1 boundary.
    nonisolated static func isAlbumSequencePair(
        currentAlbumId: String?,
        currentDiscNumber: Int?,
        currentTrackNumber: Int?,
        nextAlbumId: String?,
        nextDiscNumber: Int?,
        nextTrackNumber: Int?
    ) -> Bool {
        guard let cAlbum = currentAlbumId,
              let nAlbum = nextAlbumId,
              let cTrack = currentTrackNumber,
              let nTrack = nextTrackNumber else { return false }
        guard cAlbum == nAlbum else { return false }
        let currentDisc = currentDiscNumber ?? 1
        let nextDisc = nextDiscNumber ?? 1
        if currentDisc == nextDisc {
            return nTrack == cTrack + 1
        }
        return nextDisc == currentDisc + 1 && nTrack == 1
    }

    /// Returns true when the route outputs represent a personal listening device whose
    /// disconnection must auto-pause playback (never continue on the built-in speaker).
    /// Includes AirPlay/CarPlay so their disconnects keep today's pause behavior.
    nonisolated static func isPersonalAudioRoute(portTypes: [AVAudioSession.Port]) -> Bool {
        let personal: Set<AVAudioSession.Port> = [
            .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP, .airPlay, .carAudio
        ]
        return portTypes.contains(where: { personal.contains($0) })
    }

    /// An ambiguous route notification must never manufacture a user pause. Suspend only when a
    /// known personal output disappeared and iOS actually fell back to a non-personal route.
    nonisolated static func shouldSuspendForRouteDisconnect(
        previous: [AVAudioSession.Port],
        current: [AVAudioSession.Port]
    ) -> Bool {
        !previous.isEmpty
            && isPersonalAudioRoute(portTypes: previous)
            && !isPersonalAudioRoute(portTypes: current)
    }

    /// Automatic route recovery is allowed only on a personal output compatible with the one that
    /// disappeared. An explicit Play remains available if the user deliberately wants the speaker.
    nonisolated static func canResumeOnPersonalRoute(
        expected: [AVAudioSession.Port],
        current: [AVAudioSession.Port]
    ) -> Bool {
        guard isPersonalAudioRoute(portTypes: current) else { return false }
        let expectedPersonal = expected.filter { isPersonalAudioRoute(portTypes: [$0]) }
        return expectedPersonal.isEmpty || current.contains(where: expectedPersonal.contains)
    }

    // MARK: - Play-time accumulator

    private func accumulatePlaybackProgress(_ progress: TimeInterval) async {
        let shouldCount = await MainActor.run {
            state.playbackState == .playing && !state.isLiveStream
        }
        playbackProgressTracker.record(progress: progress, isPlaying: shouldCount)
    }

    // MARK: - Stats recording

    private func recordCurrentTrackPlayback(
        trigger: String = "unknown",
        finalProgress: TimeInterval? = nil
    ) async {
        guard let song = await MainActor.run(body: { state.currentTrack }), song.usesSubsonicID else { return }
        guard let serverId = await MainActor.run(body: { serverService.state.activeServer?.id }) else { return }
        await accumulatePlaybackProgress(finalProgress ?? engine.progress)
        let trackDuration = await MainActor.run { state.duration }
        guard let dto = playbackProgressTracker.playbackEvent(
            song: song,
            trackDuration: trackDuration,
            wasCompleted: wasTrackCompletedNaturally,
            serverId: serverId
        ) else {
            let durationListened = playbackProgressTracker.accumulatedTime
            Logger.player.debug("[STATS] Skip — durationListened=\(durationListened, format: .fixed(precision: 1))s < 30s for '\(song.title, privacy: .public)'")
            return
        }

        await statsService.recordPlayback(dto, trigger: trigger)
        let artistIdForLog = song.artistId ?? "nil"
        let durationForLog = String(format: "%.1f", dto.durationListened)
        let trackDurationForLog = String(format: "%.1f", trackDuration)
        Logger.player.debug(
            "[STATS] Recorded: trigger=\(trigger, privacy: .public) trackId=\(song.id, privacy: .public) artistId=\(artistIdForLog, privacy: .public) durationListened=\(durationForLog, privacy: .public)s trackDuration=\(trackDurationForLog, privacy: .public)s startedAt=\(dto.timestamp, privacy: .public) completed=\(dto.wasCompleted, privacy: .public)"
        )
    }

    // MARK: - End of track

    func handleEndOfTrack(_ engineTransition: AudioEngineTrackEnd) async {
        let playbackToken = engineTransition.endedPlaybackToken
        playbackDiagnostics.record(.trackBoundary(ended: playbackToken, promoted: engineTransition.promotedPlayback?.playbackToken))
        guard isCurrentEngineEvent(playbackToken) else {
            playbackDiagnostics.record(.boundaryIgnored(playbackToken, .stale))
            Logger.player.debug("[END-OF-TRACK] ignored stale engine callback")
            return
        }
        let isQueuePlayback = await MainActor.run { !state.isLiveStream }
        guard isCurrentEngineEvent(playbackToken) else {
            playbackDiagnostics.record(.boundaryIgnored(playbackToken, .stale))
            return
        }
        guard isQueuePlayback else {
            playbackDiagnostics.record(.boundaryIgnored(playbackToken, .liveStream))
            Logger.player.debug("[END-OF-TRACK] ignored — live stream mode")
            return
        }
        guard !isRestoringSession else {
            playbackDiagnostics.record(.boundaryIgnored(playbackToken, .restoring))
            Logger.player.warning("[END-OF-TRACK] suppressed — session restore in progress")
            return
        }
        guard endOfTrackEventsInProgress.insert(playbackToken).inserted else {
            playbackDiagnostics.record(.boundaryIgnored(playbackToken, .duplicate))
            Logger.player.warning("[END-OF-TRACK] already handling — skipping duplicate")
            return
        }
        defer { endOfTrackEventsInProgress.remove(playbackToken) }
        let transition = await queueTransitionSnapshot()
        guard isCurrentEngineEvent(playbackToken) else {
            playbackDiagnostics.record(.boundaryIgnored(playbackToken, .stale))
            return
        }
        let plan = PlaybackTransitionPlanner.plan(
            for: .trackEnded,
            snapshot: transition.planner
        )
        playbackDiagnostics.record(.boundaryPlan(playbackToken, transition.planner, plan))
        do {
            try await executeTransitionPlan(
                plan,
                queue: transition.queue,
                engineTransition: engineTransition
            )
        } catch {
            playbackDiagnostics.record(.boundaryFailed(playbackToken, AudioEngineFailure(error: error)))
            Logger.player.error("[TRANSITION] handleEndOfTrack failed: \(error, privacy: .public)")
        }
    }

    /// Retains the queue at its final position. Resume restarts from index zero.
    private func pauseAtEndOfQueue() async {
        await recordCurrentTrackPlayback(trigger: "end_of_queue")
        wasTrackCompletedNaturally = false
        playbackProgressTracker.reset()

        stopProgressTimer()
        stopPositionSaveTimer()
        engine.stop()
        activeEnginePlayback = nil
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        audioSession.deactivate()
        pendingRestoreInfo = nil
        stoppedAtEndOfQueue = true

        Logger.player.info("[PLAYBACK] End of queue (repeat off) — stopped cleanly at end; resume restarts from track 0")

        let duration = await MainActor.run { state.duration }
        await MainActor.run {
            state.playbackState = .paused
            state.position = duration
        }
        await pushPositionSnapshot(rate: 0)
        await saveSession()
    }

    // MARK: - Delegate callbacks

    func handleEngineState(
        _ newState: AudioEngineState,
        playbackToken: AudioEnginePlaybackToken
    ) async {
        guard isCurrentEngineEvent(playbackToken) else { return }
        activeEngineState = newState
        let diagnosticState: PlaybackDiagnostics.EngineStatus = switch newState {
        case .playing: .playing
        case .buffering: .buffering
        case .paused: .paused
        case .stopped: .stopped
        case .error: .error
        }
        playbackDiagnostics.record(.engineStateChanged(diagnosticState))
        // The reload marker also arms a watchdog during every ordinary stream startup.
        // It only represents a reconnection once we actually retry or rebuild the item.
        let isRecovering = networkReloadRequiredTrackID != nil && networkRecoveryAttemptBudget.attempts > 0
        await MainActor.run {
            guard state.wantsPlayback else { return }
            switch newState {
            case .playing: state.waitingReason = nil
            case .buffering, .paused:
                if isRecovering { state.waitingReason = .reconnecting }
                else if state.waitingReason == nil { state.waitingReason = .buffering }
            case .error: state.waitingReason = isRecovering ? .reconnecting : .buffering
            case .stopped: break
            }
        }
        guard isCurrentEngineEvent(playbackToken) else { return }
        switch newState {
        case .playing:
            if let info = pendingRestoreInfo {
                pendingRestoreInfo = nil
                // Both engines confirm the completed seek; isSeekable may still be warming up.
                let restoringTransportGeneration = transportIntentGeneration
                let recoveringAudio = audioSystemRecovery?.token == playbackToken
                if info.seekTime > 0 {
                    let requestedSeekGeneration = seekGeneration
                    let started = ProcessInfo.processInfo.systemUptime
                    let succeeded = await engine.seek(to: info.seekTime)
                    guard isCurrentEngineEvent(playbackToken), requestedSeekGeneration == seekGeneration,
                          restoringTransportGeneration == transportIntentGeneration else { return }
                    if !succeeded {
                        if recoveringAudio {
                            invalidateAudioRecoveryPlayback()
                        } else {
                            // Never make the new item audible at zero after a failed restore.
                            // Keep state.position intact so an explicit Play can retry that point.
                            Logger.player.warning("[RESTORE] position restore failed — stopping before unmuting")
                            _ = await finishFailedPlayback(
                                error: .playbackPositionUnavailable,
                                resume: .init(target: info.seekTime, elapsed: ProcessInfo.processInfo.systemUptime - started),
                                expectedPlaybackGeneration: playbackGeneration,
                                expectedTransportGeneration: transportIntentGeneration
                            )
                        }
                        return
                    }
                    Logger.player.info(
                        "[RESTORE] seek target=\(info.seekTime, format: .fixed(precision: 3))s completed=\(succeeded, privacy: .public) landed=\(self.engine.progress, format: .fixed(precision: 3))s"
                    )
                    playbackProgressTracker.setBaseline(engine.progress)
                }
                if info.pause {
                    // seek() has already confirmed the rendered position. A further delay
                    // silently consumes audio and risks pausing a newer Resume on the same token.
                    engine.pause()
                    let volume = await playbackPreferences.restoredVolume
                    guard isCurrentEngineEvent(playbackToken),
                          restoringTransportGeneration == transportIntentGeneration else { return }
                    engine.volume = volume
                    isMutedForRestore = false
                    await MainActor.run { state.playbackState = .paused }
                    stopProgressTimer()
                    isRestoringSession = false
                    Logger.player.info("[RESTORE] seek landed — paused at \(self.engine.progress, format: .fixed(precision: 1))s")
                    break
                }
                if isMutedForRestore {
                    let volume = await playbackPreferences.restoredVolume
                    guard isCurrentEngineEvent(playbackToken) else { return }
                    engine.volume = volume
                    isMutedForRestore = false
                }
                isRestoringSession = false
            } else {
                // A second playing callback can arrive while the first is awaiting its seek.
                // It cannot validate recovery or count progress from the temporary zero position.
                guard !isMutedForRestore else { return }
                playbackProgressTracker.establishBaselineIfNeeded(engine.progress)
            }

            if audioSystemRecovery?.token == playbackToken, !isMutedForRestore {
                audioSystemRecovery?.restored = true
            }

            if networkRecoveryValidationToken == playbackToken {
                let trackID = await MainActor.run { state.currentTrack?.id }
                guard isCurrentEngineEvent(playbackToken) else { return }
                if let trackID, networkReloadRequiredTrackID == trackID {
                    armNetworkRecoveryValidation(
                        playbackToken: playbackToken,
                        trackID: trackID
                    )
                }
            }
        case .buffering, .paused:
            playbackProgressTracker.breakContinuity()
            await armRecoveryForUnexpectedEngineStall(playbackToken: playbackToken)
            if newState == .paused {
                await resumeAfterNetworkPauseIfNeeded(playbackToken: playbackToken)
            }
        case .stopped:
            playbackProgressTracker.breakContinuity()
        case .error:
            await handleEngineError(AudioEngineFailure(error: nil), playbackToken: playbackToken)
        }
    }

    /// Reasserts Play after an unexpected network pause. Explicit user pauses remain authoritative.
    private func resumeAfterNetworkPauseIfNeeded(
        playbackToken: AudioEnginePlaybackToken
    ) async {
        guard audioSystemRecovery == nil else { return }
        guard currentSourceIsRemoteStream,
              latestNetworkPathEvent.isOnline else { return }
        let snapshot = await MainActor.run {
            (
                playbackState: state.playbackState,
                trackID: state.currentTrack?.id,
                duration: state.duration
            )
        }
        guard isCurrentEngineEvent(playbackToken),
              snapshot.playbackState == .playing,
              let trackID = snapshot.trackID,
              networkReloadRequiredTrackID == trackID else { return }

        let progress = engine.progress
        if snapshot.duration > 0,
           progress >= snapshot.duration - 1.5 {
            // A pause at the end belongs to the normal queue transition, not network recovery.
            return
        }

        engine.resume()
        Logger.player.info(
            "[NETWORK-RECOVERY] resumed transient pause track='\(trackID, privacy: .public)' at \(progress, format: .fixed(precision: 1))s"
        )
    }

    private func armRecoveryForUnexpectedEngineStall(
        playbackToken: AudioEnginePlaybackToken
    ) async {
        guard audioSystemRecovery == nil else { return }
        let snapshot = await MainActor.run {
            (track: state.currentTrack, playbackState: state.playbackState, serverID: serverService.state.activeServer?.id)
        }
        guard audioSystemRecovery == nil, isCurrentEngineEvent(playbackToken),
              let track = snapshot.track, track.aurralFile != nil || snapshot.serverID != nil,
              currentSourceIsRemoteStream, snapshot.playbackState == .playing else { return }
        let trackID = track.id
        let localSource: MediaSource? = if track.usesSubsonicID, let serverID = snapshot.serverID {
            await mediaResolver.localSource(songId: trackID, serverId: serverID)
        } else { nil }
        guard isCurrentEngineEvent(playbackToken), audioSystemRecovery == nil,
              localSource != nil || latestNetworkPathEvent.isOnline else { return }

        let isNewStall = networkReloadRequiredTrackID != trackID
        if isNewStall {
            networkReloadRequiredTrackID = trackID
            networkRecoveryAttemptBudget.reset()
            playbackDiagnostics.record(
                .networkRecovery(
                    .marked(pathGeneration: latestNetworkPathEvent.generation, automatic: true)
                )
            )
            Logger.player.warning(
                "[NETWORK-RECOVERY] remote item stalled without a path change track='\(trackID, privacy: .public)'"
            )
        }

        // A later `.playing` callback must be validated by real playhead movement. AVPlayer can
        // transiently claim to be playing before falling straight back into the same wait state.
        if networkRecoveryValidationToken == playbackToken {
            cancelNetworkRecoveryValidation()
        }
        networkRecoveryValidationToken = playbackToken
        await armNetworkRecoveryProbe(
            trackID: trackID,
            // A cached copy removes the need for a server probe, not for observing a real stall.
            delay: networkRecoveryTiming.stallGrace,
            requireStall: true
        )
    }

    func handleEngineError(
        _ failure: AudioEngineFailure,
        playbackToken: AudioEnginePlaybackToken
    ) async {
        guard isCurrentEngineEvent(playbackToken) else { return }
        if failure.isMediaServicesReset {
            playbackDiagnostics.record(.engineFailure(failure, playbackToken: playbackToken))
            await handleMediaServicesReset(failedPlaybackToken: playbackToken)
            return
        }
        await waitForTransitionCommit()
        guard isCurrentEngineEvent(playbackToken) else { return }
        beginTransitionCommit()
        var ownsTransitionCommit = true
        defer { if ownsTransitionCommit { endTransitionCommit() } }
        let engineSnapshot = await MainActor.run {
            (isLive: state.isLiveStream, trackID: state.currentTrack?.id, stationName: state.currentRadio?.name)
        }
        guard isCurrentEngineEvent(playbackToken) else { return }
        playbackDiagnostics.record(.engineFailure(failure, playbackToken: playbackToken))
        cancelAudioSystemRecovery()
        cancelNetworkRecoveryValidation()
        if currentSourceIsRemoteStream, let trackID = engineSnapshot.trackID {
            networkReloadRequiredTrackID = trackID
        }
        playbackProgressTracker.breakContinuity()
        stopProgressTimer()
        stopPositionSaveTimer()
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        engine.stop()
        activeEnginePlayback = nil
        activeEngineState = .error
        Logger.player.error("[PLAYER] engine failure: \(failure.diagnosticDescription, privacy: .public)")
        endTransitionCommit()
        ownsTransitionCommit = false
        if engineSnapshot.isLive {
            await handleLiveStreamFailure(stationName: engineSnapshot.stationName ?? "", error: nil)
        } else if let trackID = networkReloadRequiredTrackID, latestNetworkPathEvent.isOnline {
            // Keep Play intent through a bounded recovery. Only terminal failure returns an error.
            await armNetworkRecoveryProbe(
                trackID: trackID,
                delay: networkRecoveryTiming.retryDelay,
                requireStall: false
            )
        } else {
            await MainActor.run { state.playbackState = .error(.timeout) }
            playbackDiagnostics.record(.playbackStateChanged(.error))
            await pushPositionSnapshot(rate: 0)
        }
    }

    // MARK: - Next track artwork pre-load

    private func preloadNextTrackArtwork() {
        Task {
            let (queue, currentIndex) = await MainActor.run { (state.queue, state.currentIndex) }
            let nextIndex = currentIndex + 1
            guard nextIndex < queue.count else { return }
            let nextTrack = queue[nextIndex]
            await artworkImageCache.load(coverArtId: nextTrack.coverArtId ?? nextTrack.id)
        }
    }

    // MARK: - Artwork / NowPlaying helpers

    private func resolveArtworkURL(for song: DisplayableSong) async -> URL? {
        if !song.usesSubsonicID {
            await artworkImageCache.load(coverArtId: song.coverArtId, tier: .hero)
            return nil
        }
        guard let client = try? await serverService.activeConnection().makeSwiftSonicClient() else { return nil }
        let artId = song.coverArtId ?? song.id
        return client.coverArtURL(id: artId, size: await artworkImageCache.quality.pixels)
    }

    // MARK: - Cache download helpers

    private func cacheStreamAfterDelay(
        songId: String,
        media: PlaybackDiagnostics.Preview.Media,
        serverId: UUID,
        streamURL: URL,
        customHeaders: [String: String],
        allowCellular: Bool,
        generation: UInt64
    ) async {
        defer {
            if generation == playbackGeneration {
                cacheDownloadTask = nil
            }
        }

        do {
            try await Task.sleep(for: .seconds(30))
        } catch {
            playbackDiagnostics.record(.cache(.cancelled))
            return
        }
        guard !Task.isCancelled, generation == playbackGeneration else { return }
        if await mediaResolver.localSource(songId: songId, serverId: serverId) != nil {
            playbackDiagnostics.record(.cache(.alreadyLocal))
            return
        }

        let isExpensive = await MainActor.run { serverService.state.isExpensive }
        if isExpensive && !allowCellular {
            playbackDiagnostics.record(.cache(.skippedCellular))
            Logger.player.debug("Cache skipped — cellular for '\(songId, privacy: .public)'")
            return
        }

        do {
            try Task.checkCancellation()
            playbackDiagnostics.record(.cache(.started))
            try await downloadAndCache(
                songId: songId,
                serverId: serverId,
                streamURL: streamURL,
                customHeaders: customHeaders,
                allowCellular: allowCellular,
                using: cacheSession
            )
        } catch {
            if Task.isCancelled {
                playbackDiagnostics.record(.cache(.cancelled))
                Logger.player.debug("Cache download cancelled for '\(songId, privacy: .public)'")
            } else {
                playbackDiagnostics.record(.cache(.failed(code: (error as NSError).code)), media: media)
                Logger.player.debug("Cache download failed for '\(songId, privacy: .public)': \(error, privacy: .public)")
            }
        }
    }

    private func downloadAndCache(
        songId: String,
        serverId: UUID,
        streamURL: URL,
        customHeaders: [String: String],
        allowCellular: Bool,
        using session: URLSession
    ) async throws {
        let request = Self.cacheDownloadRequest(
            url: streamURL, headers: customHeaders, allowCellular: allowCellular
        )

        let (tempURL, response) = try await session.download(for: request)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            struct CacheDownloadError: Error, Sendable { let statusCode: Int }
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw CacheDownloadError(statusCode: code)
        }

        try AudioResponseValidator.validate(fileAt: tempURL, response: response, songId: songId, logger: Logger.cache)

        let ext = streamURL.pathExtension
        let mimeType = response.mimeType ?? (ext.isEmpty ? "audio/mpeg" : "audio/\(ext)")
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int64) ?? 0

        _ = try await audioStreamCache.store(
            fileAt: tempURL,
            forSongId: songId,
            serverId: serverId,
            mimeType: mimeType
        )

        playbackDiagnostics.record(.cache(.stored))
        Logger.player.info("Cached '\(songId, privacy: .public)' from stream (\(fileSize) bytes, \(mimeType, privacy: .public))")
    }

    /// A cache download needs the actual response length. A stream URL may request an
    /// estimated Content-Length for AVPlayer; inheriting that can truncate a transcode
    /// or make URLSession/validation reject a complete file as incomplete.
    nonisolated static func cacheDownloadRequest(
        url: URL, headers: [String: String], allowCellular: Bool
    ) -> URLRequest {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        // Preserve encoded IDs and authentication parameters byte-for-byte (notably %2B).
        var query = components?.percentEncodedQuery?.components(separatedBy: "&") ?? []
        query.removeAll {
            $0.split(separator: "=", maxSplits: 1).first?.removingPercentEncoding == "estimateContentLength"
        }
        query.append("estimateContentLength=false")
        components?.percentEncodedQuery = query.joined(separator: "&")
        var request = URLRequest(url: components?.url ?? url)
        request.allowsCellularAccess = allowCellular
        request.networkServiceType = .background
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        return request
    }

    // MARK: - NowPlaying position push

    private func pushPositionSnapshot(rate: Float? = nil) async {
        let (track, position, playbackState, duration) = await MainActor.run {
            (state.currentTrack, state.position, state.playbackState, state.duration)
        }
        guard let track else { return }

        let resolvedRate: Float
        if let rate {
            resolvedRate = rate
        } else if case .playing = playbackState {
            resolvedRate = 1.0
        } else {
            resolvedRate = 0.0
        }

        let snapshot = NowPlayingSnapshot(
            title: track.title,
            artist: track.artist,
            album: track.albumName,
            duration: duration,
            position: max(position, 0),
            playbackRate: resolvedRate,
            artworkURL: nil,
            artworkHeaders: [:],
            coverArtId: nil,
            isLiveStream: false,
            radioStationName: nil,
            songId: track.id
        )
        await nowPlayingService?.update(with: snapshot)
    }

    /// Called from the progress timer to keep MPNowPlayingInfoCenter in sync.
    /// Guards ensure we only push during live playback — not during transitions, live streams,
    /// or when elapsed is out of range — so we never send a stale or impossible position.
    private func periodicNowPlayingPush(elapsed: TimeInterval) async {
        let (playbackState, duration, isLiveStream, songId) = await MainActor.run {
            (state.playbackState, state.duration, state.isLiveStream, state.currentTrack?.id)
        }
        guard case .playing = playbackState, !isLiveStream, let songId else { return }
        guard elapsed >= 0, duration > 0 else { return }
        if let last = lastNowPlayingPushElapsed,
           elapsed >= last,
           elapsed - last < 1.0 {
            return
        }
        lastNowPlayingPushElapsed = elapsed
        await nowPlayingService?.pushPosition(
            elapsed: elapsed,
            rate: 1.0,
            duration: duration,
            songId: songId
        )
    }

    // nonisolated: safe — only called during app termination
    nonisolated func stopAudioEngineSync() {
        engine.stop()
    }
}

// MARK: - iOS Audio Session

extension PlayerService {
    private func activateAudioSession() throws {
        try audioSession.activate()
        let outputs = currentAudioRouteOutputs()
        updatePlaybackRoute(outputs: outputs)
        if audioSystemRecovery == nil {
            if !outputs.isEmpty { lastKnownAudioOutputs = outputs }
        }
    }

    private func confirmAudioSessionReactivation(resumingInterruption generation: UInt64?) {
        guard let generation, generation == audioInterruptionGeneration,
              isAudioSessionInterrupted else { return }
        // iOS need not deliver an interruption-ended notification after a disconnection.
        // A successful activation for a newer Play resolves that old interruption, not one
        // which arrived while this playback request was resolving its source.
        isAudioSessionInterrupted = false
        playbackDiagnostics.record(.audioSession(.interruptionSupersededByPlayback))
    }

    private func retryAudioSessionActivation(
        playbackGeneration: UInt64, transportGeneration: UInt64,
        interruptionGeneration: UInt64, resumingInterruption: UInt64?
    ) {
        guard audioSystemRecovery == nil,
              playbackGeneration == self.playbackGeneration,
              transportGeneration == transportIntentGeneration,
              interruptionGeneration == audioInterruptionGeneration else { return }
        do {
            try activateAudioSession()
            confirmAudioSessionReactivation(resumingInterruption: resumingInterruption)
        } catch {
            Logger.player.error("AVAudioSession retry failed: \(error, privacy: .public)")
        }
    }

    func configureAudioSessionIfNeeded(resumingInterruption: UInt64? = nil) {
        if mediaServicesResetObserver == nil {
            mediaServicesResetObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.mediaServicesWereResetNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] _ in
                Task { await self?.handleMediaServicesReset() }
            }
        }
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        do {
            try activateAudioSession()
            confirmAudioSessionReactivation(resumingInterruption: resumingInterruption)
        } catch let error as NSError {
            Logger.player.warning(
                "AVAudioSession configuration failed (code \(error.code, privacy: .public)) — retrying in 0.5s"
            )
            let playback = playbackGeneration
            let transport = transportIntentGeneration
            let interruption = audioInterruptionGeneration
            sessionActivationRetryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(0.5))
                guard !Task.isCancelled else { return }
                await self?.retryAudioSessionActivation(
                    playbackGeneration: playback, transportGeneration: transport,
                    interruptionGeneration: interruption, resumingInterruption: resumingInterruption
                )
            }
        }
        if interruptionObserver == nil {
            interruptionObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                guard let self, let event = AudioSessionInterruptionEvent(notification: notification) else {
                    return
                }
                Task { await self.handleAudioSessionInterruption(event) }
            }
        }
        if routeChangeObserver == nil {
            routeChangeObserver = NotificationCenter.default.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                guard let self else { return }
                guard let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let changeReason = AVAudioSession.RouteChangeReason(rawValue: reason) else { return }
                // AVAudioSessionRouteDescription is not Sendable — extract value-only route data
                // here on the main queue before hopping to the actor.
                let previousOutputs = (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey]
                    as? AVAudioSessionRouteDescription)?.outputs.map {
                        AudioRouteOutputSnapshot(uid: $0.uid, portType: $0.portType)
                    } ?? []
                Task {
                    await self.handleRouteChange(
                        changeReason,
                        previousRouteOutputs: previousOutputs
                    )
                }
            }
        }
    }

    private func cancelAudioSystemRecovery() {
        audioSystemRecoveryTask?.cancel()
        audioSystemRecoveryTask = nil
        audioSystemRecovery = nil
        audioSystemRecoveryGeneration &+= 1
    }

    private func isCurrentAudioRecovery(_ id: UInt64) -> Bool {
        guard let recovery = audioSystemRecovery else { return false }
        return recovery.id == id
            && recovery.playbackGeneration == playbackGeneration
            && recovery.transportIntentGeneration == transportIntentGeneration
            && !Task.isCancelled
    }

    /// Discard every object backed by the old media service, including the standby deck.
    /// The queue, selected track, and listener's transport generation are unchanged.
    private func invalidateAudioRecoveryPlayback() {
        activeEnginePlayback = nil
        activeEngineState = nil
        pendingRestoreInfo = nil
        audioSystemRecovery?.token = nil
        audioSystemRecovery?.restored = false
        audioSystemRecovery?.progressBaseline = nil
        audioSession.invalidateConfiguration()
        engine.resetAfterMediaServicesReset()
    }

    /// Global reset notifications and typed item failures share one incident. A system suspension
    /// can retain Play intent even when PlayerState temporarily says paused.
    func handleMediaServicesReset(failedPlaybackToken: AudioEnginePlaybackToken? = nil) async {
        playbackDiagnostics.record(.audioSession(.resetReceived(failedItem: failedPlaybackToken)))
        await waitForTransitionCommit()
        if let failedPlaybackToken, !isCurrentEngineEvent(failedPlaybackToken) { return }
        beginTransitionCommit()
        defer { endTransitionCommit() }

        let generation = playbackGeneration
        let transport = transportIntentGeneration
        let hasNewerIntent = lastCommittedAudioIntent.map {
            $0.playback != generation || $0.transport != transport
        } ?? true
        let pendingResume = pendingSystemResume.flatMap {
            $0.playbackGeneration == generation && $0.transportIntentGeneration == transport ? $0 : nil
        }
        let position = max(engine.progress, pendingRestoreInfo?.seekTime ?? 0)
        cancelNetworkRecoveryProbe()
        cancelNetworkRecoveryValidation()
        networkReloadRequiredTrackID = nil
        networkRecoveryAttemptBudget.reset()
        sessionActivationRetryTask?.cancel()
        sessionActivationRetryTask = nil
        liveStreamStallTask?.cancel()
        liveStreamStallTask = nil
        cancelPendingCacheDownload()
        cancelPendingPrefetch()
        stopProgressTimer()
        stopPositionSaveTimer()
        playbackProgressTracker.breakContinuity()

        // Notification + error keep the first checkpoint, route and budget.
        let existingRecovery = audioSystemRecovery
        invalidateAudioRecoveryPlayback()
        playbackDiagnostics.record(.audioSession(.mediaServicesReset))
        if let existingRecovery, isCurrentAudioRecovery(existingRecovery.id) { return }

        let snapshot = await MainActor.run {
            (trackID: state.currentTrack?.id ?? state.currentRadio?.id,
             wantsPlayback: state.wantsPlayback,
             position: state.position, duration: state.duration, isLive: state.isLiveStream)
        }
        guard generation == playbackGeneration, transport == transportIntentGeneration else { return }
        let checkpoint = snapshot.isLive ? 0 : max(snapshot.position, position)
        await MainActor.run {
            if checkpoint.isFinite {
                state.position = snapshot.duration > 0 ? min(checkpoint, snapshot.duration) : checkpoint
            }
        }
        guard generation == playbackGeneration, transport == transportIntentGeneration else { return }
        // A Next still resolving its source owns the next commit. Never restart the previous song.
        guard !hasNewerIntent, snapshot.wantsPlayback || pendingResume != nil,
              let trackID = snapshot.trackID, let source = currentSource else { return }

        var expectedOutputs = lastKnownAudioOutputs
        if let pendingResume, pendingResume.requiresPersonalRoute {
            expectedOutputs = pendingResume.expectedPersonalRouteUIDs.map {
                AudioRouteOutputSnapshot(uid: $0, portType: pendingResume.expectedPersonalPortTypes.first ?? .bluetoothA2DP)
            }
            if expectedOutputs.isEmpty {
                expectedOutputs = pendingResume.expectedPersonalPortTypes.map {
                    AudioRouteOutputSnapshot(uid: "", portType: $0)
                }
            }
        }
        if expectedOutputs.isEmpty { expectedOutputs = currentAudioRouteOutputs() }
        pendingSystemResume = nil
        audioSystemRecoveryGeneration &+= 1
        let id = audioSystemRecoveryGeneration
        audioSystemRecovery = AudioSystemRecovery(
            id: id,
            deadline: .now + audioRecoveryTiming.routeGrace
                + (audioRecoveryTiming.startupGrace + audioRecoveryTiming.retryDelay) * AudioSystemRecovery.maximumAttempts,
            playbackGeneration: generation, transportIntentGeneration: transport,
            trackID: trackID, source: source, duration: snapshot.duration,
            position: checkpoint.isFinite ? max(0, checkpoint) : 0, expectedOutputs: expectedOutputs,
            resumeAfterRouteDisconnect: pendingResume?.requiresPersonalRoute == true
        )
        await MainActor.run {
            state.playbackState = .playing
            state.waitingReason = .buffering
        }
        guard isCurrentAudioRecovery(id) else { return }
        audioSystemRecoveryTask = Task { [weak self] in
            await self?.runAudioSystemRecovery(id: id)
        }
    }

    /// Each rebuilt player gets its full startup window. Neither HTTP probes nor repeated reset
    /// callbacks can reset the incident's finite attempt budget.
    private func runAudioSystemRecovery(id: UInt64) async {
        while isCurrentAudioRecovery(id) {
            do { try await Task.sleep(for: audioRecoveryTiming.retryDelay) } catch { return }
            guard isCurrentAudioRecovery(id), let recovery = audioSystemRecovery else { return }
            guard recovery.attempts < AudioSystemRecovery.maximumAttempts,
                  ContinuousClock.now < recovery.deadline else { break }

            let routeDeadline = min(recovery.deadline, ContinuousClock.now + audioRecoveryTiming.routeGrace)
            while isCurrentAudioRecovery(id), isAudioSessionInterrupted {
                if ContinuousClock.now >= routeDeadline {
                    _ = await finishAudioSystemRecovery(id: id, succeeded: false)
                    return
                }
                do { try await Task.sleep(for: audioRecoveryTiming.pollInterval) } catch { return }
            }
            guard isCurrentAudioRecovery(id) else { return }
            // Activation itself may restore the route; it must be checked again before any Play.
            do {
                try activateAudioSession()
            } catch {
                audioSystemRecovery?.attempts += 1
                playbackDiagnostics.record(.audioSession(.recoveryActivationFailed(code: (error as NSError).code)))
                continue
            }
            if !recovery.acceptsRoute(currentAudioRouteOutputs()) {
                playbackDiagnostics.record(.audioSession(.recoveryWaitingForRoute))
            }
            while isCurrentAudioRecovery(id),
                  isAudioSessionInterrupted || !(audioSystemRecovery?.acceptsRoute(currentAudioRouteOutputs()) ?? false) {
                if ContinuousClock.now >= routeDeadline {
                    _ = await finishAudioSystemRecovery(id: id, succeeded: false)
                    return
                }
                do { try await Task.sleep(for: audioRecoveryTiming.pollInterval) } catch { return }
            }
            let (volume, media) = await MainActor.run { (playbackPreferences.restoredVolume, state.diagnosticMedia) }
            guard isCurrentAudioRecovery(id) else { return }
            await waitForTransitionCommit()
            guard isCurrentAudioRecovery(id), var attempt = audioSystemRecovery else { return }
            beginTransitionCommit()
            guard !isAudioSessionInterrupted, attempt.acceptsRoute(currentAudioRouteOutputs()) else {
                endTransitionCommit()
                continue
            }
            // A reset can arrive while waiting for Bluetooth and invalidate session configuration.
            do {
                try activateAudioSession()
            } catch {
                audioSystemRecovery?.attempts += 1
                playbackDiagnostics.record(.audioSession(.recoveryActivationFailed(code: (error as NSError).code)))
                endTransitionCommit()
                continue
            }
            guard attempt.acceptsRoute(currentAudioRouteOutputs()) else {
                endTransitionCommit()
                continue
            }
            attempt.attempts += 1
            audioSystemRecovery = attempt
            engine.volume = attempt.position > 0 ? 0 : volume
            isMutedForRestore = attempt.position > 0
            pendingRestoreInfo = (seekTime: attempt.position, pause: false)
            let token = engine.play(trackID: attempt.trackID, url: attempt.source.url, headers: attempt.source.customHeaders)
            registerActiveEnginePlayback(
                token, media: media, playbackGeneration: attempt.playbackGeneration,
                transportIntentGeneration: attempt.transportIntentGeneration
            )
            engine.setTrackDuration(attempt.duration)
            audioSystemRecovery?.token = token
            playbackDiagnostics.record(.audioSession(.recoveryAttemptStarted(number: attempt.attempts)))
            endTransitionCommit()

            let deadline = ContinuousClock.now + audioRecoveryTiming.startupGrace
            while isCurrentAudioRecovery(id), audioSystemRecovery?.token == token {
                guard let current = audioSystemRecovery else { return }
                if isAudioSessionInterrupted || !current.acceptsRoute(currentAudioRouteOutputs()) {
                    invalidateAudioRecoveryPlayback()
                    break
                }
                if current.restored, activeEngineState == .playing {
                    let progress = engine.progress
                    if let baseline = current.progressBaseline, progress > baseline + 0.25 {
                        if await finishAudioSystemRecovery(id: id, succeeded: true) { return }
                        break
                    }
                    if current.progressBaseline == nil, progress.isFinite {
                        audioSystemRecovery?.progressBaseline = progress
                    }
                } else {
                    audioSystemRecovery?.progressBaseline = nil
                }
                if ContinuousClock.now >= min(deadline, current.deadline) { break }
                do { try await Task.sleep(for: audioRecoveryTiming.pollInterval) } catch { return }
            }
            guard isCurrentAudioRecovery(id) else { return }
            if audioSystemRecovery?.token != nil { invalidateAudioRecoveryPlayback() }
        }
        _ = await finishAudioSystemRecovery(id: id, succeeded: false)
    }

    /// Returns false only when a proposed success lost its route before the commit.
    private func finishAudioSystemRecovery(id: UInt64, succeeded: Bool, interrupted: Bool = false) async -> Bool {
        await waitForTransitionCommit()
        guard isCurrentAudioRecovery(id), let recovery = audioSystemRecovery else { return true }
        beginTransitionCommit()
        defer { endTransitionCommit() }
        let transport = transportIntentGeneration
        if succeeded, isAudioSessionInterrupted || !recovery.acceptsRoute(currentAudioRouteOutputs()) {
            invalidateAudioRecoveryPlayback()
            return false
        }
        audioSystemRecovery = nil
        audioSystemRecoveryTask = nil
        if succeeded {
            lastKnownAudioOutputs = currentAudioRouteOutputs()
            playbackProgressTracker.setBaseline(engine.progress)
            await MainActor.run { state.waitingReason = nil }
            guard transport == transportIntentGeneration else { return true }
            playbackDiagnostics.record(.audioSession(.recoveryProgressValidated))
            startProgressTimer()
            startPositionSaveTimer()
            await pushPositionSnapshot(rate: 1)
        } else {
            engine.stop()
            activeEnginePlayback = nil
            pendingRestoreInfo = nil
            playbackDiagnostics.record(.audioSession(interrupted ? .recoveryInterrupted : .recoveryExhausted))
            await MainActor.run { state.playbackState = interrupted ? .paused : .error(.audioSystemUnavailable) }
            guard transport == transportIntentGeneration else { return true }
            await pushPositionSnapshot(rate: 0)
        }
        return true
    }

    func handleAudioSessionInterruption(_ event: AudioSessionInterruptionEvent) async {
        switch event {
        case .began(let routeDisconnected):
            playbackDiagnostics.record(
                .audioSession(.interruptionBegan(routeDisconnected: routeDisconnected))
            )
            isAudioSessionInterrupted = true
            audioInterruptionGeneration &+= 1
            sessionActivationRetryTask?.cancel()
            sessionActivationRetryTask = nil
            if audioSystemRecovery != nil {
                let canResumeAfterDisconnect = audioSystemRecovery?.resumeAfterRouteDisconnect == true || routeDisconnected
                audioSystemRecovery?.resumeAfterRouteDisconnect = canResumeAfterDisconnect
                invalidateAudioRecoveryPlayback()
                return
            }
            await suspendPlaybackForSystem(
                reason: "interruption",
                requiresPersonalRoute: routeDisconnected,
                expectedRouteOutputs: []
            )
            Logger.player.info(
                "[INTERRUPTION] began routeDisconnect=\(routeDisconnected, privacy: .public)"
            )

        case .ended(let shouldResume):
            playbackDiagnostics.record(
                .audioSession(.interruptionEnded(shouldResume: shouldResume))
            )
            let wasInterrupted = isAudioSessionInterrupted
            isAudioSessionInterrupted = false
            if let recovery = audioSystemRecovery {
                // A delayed end for an interruption already superseded by explicit Play
                // must not pause a newer recovery incident on the same logical track.
                guard wasInterrupted else { return }
                if !shouldResume, !recovery.resumeAfterRouteDisconnect {
                    _ = await finishAudioSystemRecovery(id: recovery.id, succeeded: false, interrupted: true)
                }
                return
            }
            let requiresPersonalRoute = pendingSystemResume?.requiresPersonalRoute == true
            Logger.player.info(
                "[INTERRUPTION] ended shouldResume=\(shouldResume, privacy: .public) requiresPersonalRoute=\(requiresPersonalRoute, privacy: .public)"
            )
            if shouldResume || requiresPersonalRoute {
                await resumeSystemPauseIfEligible(trigger: "interruption-ended")
            } else {
                pendingSystemResume = nil
                Logger.player.info("[INTERRUPTION] ended — staying paused")
            }
        }
    }

    func handleRouteChange(
        _ reason: AVAudioSession.RouteChangeReason,
        previousOutputs: [AVAudioSession.Port] = []
    ) async {
        await handleRouteChange(
            reason,
            previousRouteOutputs: previousOutputs.map {
                AudioRouteOutputSnapshot(uid: "", portType: $0)
            }
        )
    }

    func handleRouteChange(
        _ reason: AVAudioSession.RouteChangeReason,
        previousRouteOutputs: [AudioRouteOutputSnapshot]
    ) async {
        let currentOutputs = currentAudioRouteOutputs()
        updatePlaybackRoute(outputs: currentOutputs)
        let previousTypes = previousRouteOutputs.map(\.portType)
        let currentTypes = currentOutputs.map(\.portType)
        playbackDiagnostics.record(
            .audioSession(
                .routeChanged(
                    reasonCode: reason.rawValue,
                    outputs: Array(Set(currentTypes.map(Self.diagnosticAudioOutputKind)))
                )
            )
        )
        let outputDescription = currentTypes.map(\.rawValue).joined(separator: ",")
        Logger.player.info(
            "[ROUTE] routeChange reason=\(reason.logDescription, privacy: .public) outputs=[\(outputDescription, privacy: .public)]"
        )

        if let recovery = audioSystemRecovery {
            if !recovery.acceptsRoute(currentOutputs), recovery.token != nil {
                invalidateAudioRecoveryPlayback()
            }
            return
        }
        switch reason {
        case .oldDeviceUnavailable:
            guard PlayerService.shouldSuspendForRouteDisconnect(
                previous: previousTypes,
                current: currentTypes
            ) else {
                Logger.player.info(
                    "[ROUTE] ignored ambiguous/non-personal disconnect previousCount=\(previousTypes.count, privacy: .public)"
                )
                break
            }
            await suspendPlaybackForSystem(
                reason: "personal-route-disconnect",
                requiresPersonalRoute: true,
                expectedRouteOutputs: previousRouteOutputs
            )

        case .newDeviceAvailable, .routeConfigurationChange, .wakeFromSleep:
            do {
                try activateAudioSession()
            } catch {
                Logger.player.warning(
                    "[ROUTE] audio-session activation failed during route recovery: \(error, privacy: .public)"
                )
            }
            await resumeSystemPauseIfEligible(trigger: reason.logDescription)

        default:
            break
        }
    }

    private func updatePlaybackRoute(outputs: [AudioRouteOutputSnapshot]) {
        guard let route = AudioPlaybackRoute(outputs: outputs), playbackRoute != route else { return }
        let airPlayChanged = (playbackRoute == .airPlay) != (route == .airPlay)
        playbackRoute = route
        if airPlayChanged && !engine.preservesPreloadOnAirPlayChange {
            // AVPlayer discards its preparation when AirPlay changes. AudioStreaming adapts
            // the same prepared source and must keep the service's matching hand-off metadata.
            cancelPendingPrefetch()
        }
        engine.setPlaybackRoute(route)
        if airPlayChanged {
            playbackDiagnostics.record(.audioSession(.transitionModeChanged(airPlay: route == .airPlay)))
        }
    }

    private func currentAudioRouteOutputs() -> [AudioRouteOutputSnapshot] {
        audioSession.outputs
    }

    private func suspendPlaybackForSystem(
        reason: String,
        requiresPersonalRoute: Bool,
        expectedRouteOutputs: [AudioRouteOutputSnapshot]
    ) async {
        let snapshot = await MainActor.run {
            (trackID: state.currentTrack?.id, playbackState: state.playbackState)
        }

        if var pending = pendingSystemResume,
           pending.playbackGeneration == playbackGeneration,
           pending.transportIntentGeneration == transportIntentGeneration,
           pending.trackID == snapshot.trackID {
            pending.requiresPersonalRoute = pending.requiresPersonalRoute || requiresPersonalRoute
            pending.expectedPersonalRouteUIDs.formUnion(
                expectedRouteOutputs
                    .filter { PlayerService.isPersonalAudioRoute(portTypes: [$0.portType]) }
                    .map(\.uid)
                    .filter { !$0.isEmpty }
            )
            pending.expectedPersonalPortTypes.formUnion(
                expectedRouteOutputs
                    .map(\.portType)
                    .filter { PlayerService.isPersonalAudioRoute(portTypes: [$0]) }
            )
            pendingSystemResume = pending
        } else {
            pendingSystemResume = nil
            guard snapshot.playbackState == .playing, let trackID = snapshot.trackID else { return }
            pendingSystemResume = PendingSystemResume(
                trackID: trackID,
                playbackGeneration: playbackGeneration,
                transportIntentGeneration: transportIntentGeneration,
                startedAt: Date(),
                requiresPersonalRoute: requiresPersonalRoute,
                expectedPersonalRouteUIDs: Set(
                    expectedRouteOutputs
                        .filter { PlayerService.isPersonalAudioRoute(portTypes: [$0.portType]) }
                        .map(\.uid)
                        .filter { !$0.isEmpty }
                ),
                expectedPersonalPortTypes: Set(
                    expectedRouteOutputs
                        .map(\.portType)
                        .filter { PlayerService.isPersonalAudioRoute(portTypes: [$0]) }
                )
            )
        }

        guard snapshot.playbackState == .playing else { return }
        playbackDiagnostics.record(
            .audioSession(.systemPauseArmed(requiresPersonalRoute: requiresPersonalRoute))
        )
        playbackProgressTracker.breakContinuity()
        engine.pause()
        await MainActor.run { state.playbackState = .paused }
        stopProgressTimer()
        stopPositionSaveTimer()
        await pushPositionSnapshot(rate: 0)
        await saveSession()
        Logger.player.info(
            "[AUDIO-INTENT] suspended origin=\(reason, privacy: .public) pendingResume=true"
        )
    }

    private func resumeSystemPauseIfEligible(trigger: String) async {
        guard audioSystemRecovery == nil,
              !isAudioSessionInterrupted, let pending = pendingSystemResume else { return }

        guard Date().timeIntervalSince(pending.startedAt) <= Self.personalRouteReconnectGrace else {
            pendingSystemResume = nil
            Logger.player.info("[AUDIO-INTENT] system resume expired trigger=\(trigger, privacy: .public)")
            return
        }

        let snapshot = await MainActor.run {
            (trackID: state.currentTrack?.id, playbackState: state.playbackState)
        }
        guard pending.playbackGeneration == playbackGeneration,
              pending.transportIntentGeneration == transportIntentGeneration,
              pending.trackID == snapshot.trackID,
              snapshot.playbackState != .idle else {
            pendingSystemResume = nil
            return
        }

        if pending.requiresPersonalRoute {
            let currentOutputs = currentAudioRouteOutputs()
            let currentTypes = currentOutputs.map(\.portType)
            guard PlayerService.canResumeOnPersonalRoute(
                expected: Array(pending.expectedPersonalPortTypes),
                current: currentTypes
            ) else {
                Logger.player.info(
                    "[AUDIO-INTENT] waiting for personal route trigger=\(trigger, privacy: .public)"
                )
                return
            }

            if !pending.expectedPersonalRouteUIDs.isEmpty {
                let currentPersonalUIDs = Set(
                    currentOutputs
                        .filter { PlayerService.isPersonalAudioRoute(portTypes: [$0.portType]) }
                        .map(\.uid)
                )
                guard !pending.expectedPersonalRouteUIDs.isDisjoint(with: currentPersonalUIDs) else {
                    Logger.player.info(
                        "[AUDIO-INTENT] personal route differs from disconnected output — staying paused"
                    )
                    return
                }
            }
        }

        pendingSystemResume = nil
        playbackDiagnostics.record(.audioSession(.systemResumeAttempted))
        Logger.player.info("[AUDIO-INTENT] automatic resume trigger=\(trigger, privacy: .public)")
        await resume()
    }

    private nonisolated static func diagnosticAudioOutputKind(
        _ port: AVAudioSession.Port
    ) -> PlaybackDiagnostics.AudioOutputKind {
        switch port {
        case .airPlay: .airPlay
        case .bluetoothA2DP: .bluetoothA2DP
        case .bluetoothHFP: .bluetoothHFP
        case .bluetoothLE: .bluetoothLE
        case .builtInReceiver, .builtInSpeaker: .builtIn
        case .carAudio: .carAudio
        case .headphones, .headsetMic: .headphones
        case .HDMI: .hdmi
        case .usbAudio: .usb
        default: .other
        }
    }
}

/// Bridges the neutral `AudioEngineDelegate` callbacks (on the engine's callback thread) onto the
/// `PlayerService` actor. The concrete engine already maps its own
/// callbacks into the neutral events.
private nonisolated final class WeakPlayerServiceBox {
    weak var service: PlayerService?
}

nonisolated final class AudioEngineBridge: AudioEngineDelegate, Sendable {
    private let service = Mutex(WeakPlayerServiceBox())

    func connect(to service: PlayerService) {
        self.service.withLock {
            $0.service = service
        }
    }

    func audioEngineDidChangeState(
        _ state: AudioEngineState,
        playbackToken: AudioEnginePlaybackToken
    ) {
        guard let service = currentService() else { return }
        Task { await service.handleEngineState(state, playbackToken: playbackToken) }
    }

    func audioEngineDidReachEndOfTrack(_ transition: AudioEngineTrackEnd) {
        guard let service = currentService() else { return }
        Task { await service.handleEndOfTrack(transition) }
    }

    func audioEngineDidError(_ failure: AudioEngineFailure, playbackToken: AudioEnginePlaybackToken) {
        guard let service = currentService() else { return }
        Task { await service.handleEngineError(failure, playbackToken: playbackToken) }
    }

    private func currentService() -> PlayerService? {
        service.withLock { $0.service }
    }
}

// MARK: - iOS logging helpers (file-private)

private extension AVAudioSession.RouteChangeReason {
    nonisolated var logDescription: String {
        switch self {
        case .unknown: return "unknown"
        case .newDeviceAvailable: return "newDeviceAvailable"
        case .oldDeviceUnavailable: return "oldDeviceUnavailable"
        case .categoryChange: return "categoryChange"
        case .override: return "override"
        case .wakeFromSleep: return "wakeFromSleep"
        case .noSuitableRouteForCategory: return "noSuitableRouteForCategory"
        case .routeConfigurationChange: return "routeConfigurationChange"
        @unknown default: return "unknown(\(rawValue))"
        }
    }
}
