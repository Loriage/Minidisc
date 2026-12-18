import SwiftUI
import SwiftSonic

@Observable
@MainActor
final class LyricsViewModel {
    private let lyricsService: LyricsService
    private let playerService: any PlayerServiceProtocol
    private let playerState: PlayerState
    private let track: DisplayableSong
    private let serverId: UUID
    private let source: LyricsSource

    private(set) var state: State = .loading
    private(set) var currentLineIndex: Int?
    private(set) var availableLanguages: [String] = []
    var selectedLanguage: String?
    var autoScrollEnabled: Bool = true {
        didSet { if autoScrollEnabled && !oldValue { followRequest &+= 1 } }
    }
    private(set) var isUserScrolling: Bool = false
    /// Bumped when the view should scroll back to the playing line without waiting for the next line change.
    private(set) var followRequest = 0

    private var lyricsList: LyricsList?
    private var trackingTask: Task<Void, Never>?
    private(set) var resumeTask: Task<Void, Never>?
    private let resumeDelay: Duration
    /// One entry per LyricsView on screen; a replacing view can appear before the old one disappears.
    private var shownViews: Set<UUID> = []
    nonisolated static let defaultViewID = UUID()
    var isTracking: Bool { trackingTask != nil }

    nonisolated enum State: Equatable {
        case loading
        case loaded(StructuredLyrics)
        case empty
        case unsupported
        case error(String)
    }

    init(
        track: DisplayableSong,
        serverId: UUID,
        source: LyricsSource,
        lyricsService: LyricsService,
        playerService: any PlayerServiceProtocol,
        playerState: PlayerState,
        resumeDelay: Duration = .seconds(3)
    ) {
        self.track = track
        self.serverId = serverId
        self.source = source
        self.lyricsService = lyricsService
        self.playerService = playerService
        self.playerState = playerState
        self.resumeDelay = resumeDelay
    }

    isolated deinit {
        trackingTask?.cancel()
        resumeTask?.cancel()
    }

    func load() async {
        state = .loading
        do {
            let list = try await lyricsService.fetchLyrics(
                for: track,
                serverId: serverId,
                source: source
            )
            lyricsList = list
            applyCurrentLanguage()
        } catch LyricsError.notSupportedByServer {
            state = .unsupported
        } catch LyricsError.notFound {
            state = .empty
        } catch let error as LyricsError {
            state = .error(networkErrorMessage(from: error))
        } catch {
            state = .error(error.localizedDescription)
        }
    }

    func update(elapsedMs: Int) {
        guard case .loaded(let structured) = state, structured.synced else {
            currentLineIndex = nil
            return
        }
        let adjustedMs = elapsedMs - structured.offset
        var newIndex: Int? = nil
        for (index, line) in structured.line.enumerated() {
            guard let start = line.start else { continue }
            if start <= adjustedMs {
                newIndex = index
            } else {
                break
            }
        }
        if newIndex != currentLineIndex {
            currentLineIndex = newIndex
        }
    }

    func userTapped(lineIndex: Int) {
        guard case .loaded(let structured) = state, structured.synced else { return }
        guard lineIndex < structured.line.count else { return }
        guard let startMs = structured.line[lineIndex].start else { return }
        let targetSeconds = TimeInterval(startMs + structured.offset) / 1000.0
        Task { [weak self] in
            await self?.playerService.seek(to: targetSeconds)
        }
    }

    func userStartedScrolling() {
        isUserScrolling = true
        resumeTask?.cancel()
        resumeTask = Task { [weak self, resumeDelay] in
            try? await Task.sleep(for: resumeDelay)
            guard !Task.isCancelled, let self else { return }
            self.isUserScrolling = false
            self.followRequest &+= 1
        }
    }

    func userStoppedScrolling() {
        userStartedScrolling()
    }

    func selectLanguage(_ lang: String) {
        guard selectedLanguage != lang else { return }
        selectedLanguage = lang
        currentLineIndex = nil
        applyCurrentLanguage()
    }

    var isPlaying: Bool { playerState.playbackState == .playing }

    private var hasSyncedLyrics: Bool {
        if case .loaded(let structured) = state { return structured.synced }
        return false
    }

    /// Called when the lyrics view appears/disappears. The auto-scroll resume task is torn down on hide.
    func setVisible(_ visible: Bool, viewID: UUID = LyricsViewModel.defaultViewID) {
        if visible {
            shownViews.insert(viewID)
        } else {
            shownViews.remove(viewID)
        }
        if shownViews.isEmpty {
            resumeTask?.cancel()
            resumeTask = nil
            isUserScrolling = false
        }
        reconcileTracking()
    }

    func reconcileTracking() {
        let isShown = !shownViews.isEmpty
        // Place the line now, also while paused.
        if isShown && hasSyncedLyrics {
            update(elapsedMs: Int(playerState.position * 1000))
        }
        if isShown && isPlaying && hasSyncedLyrics {
            startTimer()
        } else {
            stopTimer()
        }
    }

    private func startTimer() {
        guard trackingTask == nil else { return }
        trackingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                } catch {
                    return
                }
                guard let self else { return }
                self.update(elapsedMs: Int(self.playerState.position * 1000))
            }
        }
    }

    private func stopTimer() {
        trackingTask?.cancel()
        trackingTask = nil
    }

    private func applyCurrentLanguage() {
        guard let list = lyricsList else { return }
        var seen = Set<String>()
        availableLanguages = list.structuredLyrics
            .compactMap { $0.lang }
            .filter { seen.insert($0).inserted }
        let best = lyricsService.selectBestLanguage(from: list, preferred: selectedLanguage)
        currentLineIndex = nil
        state = best.map { .loaded($0) } ?? .empty
        reconcileTracking()
    }

    private func networkErrorMessage(from error: LyricsError) -> String {
        if case .networkError(let msg) = error { return msg }
        return error.localizedDescription
    }
}
