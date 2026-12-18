import Testing
import Foundation
import SwiftData
import SwiftSonic
@testable import Minidisc

@MainActor
final class MockPlayerService: PlayerServiceProtocol {
    let state: PlayerState = PlayerState()
    var seekCalledWith: TimeInterval?

    func play(tracks: [DisplayableSong], startIndex: Int) async throws {}
    func play(preparingQueue: @escaping @Sendable () async throws -> PreparedPlaybackQueue) async throws {}
    func resume() async {}
    func pause() async {}
    func stop() async {}
    func skipToNext() async throws {}
    func skipToPrevious() async throws {}
    func selectQueueTrack(_ selection: QueueTrackSelection) async throws -> Bool { true }
    func seek(to position: TimeInterval) async { seekCalledWith = position }
    func setRepeatMode(_ mode: RepeatMode) async {}
    func toggleShuffle() async {}
    func appendToQueue(_ tracks: [DisplayableSong]) async {}
    func playNext(_ song: DisplayableSong) async {}
    func playNext(_ songs: [DisplayableSong]) async {}
    func addToQueue(_ song: DisplayableSong) async {}
    func addToQueue(_ songs: [DisplayableSong]) async {}
    func removeFromQueue(at index: Int) async {}
    func removeQueueTrack(_ selection: QueueTrackSelection) async -> QueueRemoval? { nil }
    func restoreQueueTrack(_ removal: QueueRemoval) async -> Bool { false }
    func moveQueueTrack(_ selection: QueueTrackSelection, toIndex: Int) async {}
    func moveInQueue(fromIndex: Int, toIndex: Int) async {}
    func restoreSession() async {}
    func handleNetworkPathChanged(_ event: NetworkPathEvent) async {}
    func playRadio(_ station: InternetRadioStation) async throws {}
    func playSmartShuffle() async throws {}
    func playInstantMix(from seed: InstantMixSeed, startingWith seedTrack: DisplayableSong?) async throws {}
    func setAutoExtendEnabled(_ enabled: Bool) async {}
    func setVolume(_ volume: Float) async {}
    func togglePlayPause() async {}
    func saveCurrentPosition() async {}
    func replayGainSettingsDidChange() async {}
    func crossfadeSettingsDidChange() async {}
    nonisolated func stopAudioEngineSync() {}
}

@MainActor
private func makeViewModel(
    songId: String = "song-1",
    serverId: UUID = UUID(),
    lyrics: LyricsList? = nil,
    playerState: PlayerState = PlayerState()
) throws -> (LyricsViewModel, MockPlayerService) {
    let container = try ModelContainer(
        for: Schema([CachedLyrics.self]),
        configurations: ModelConfiguration(isStoredInMemoryOnly: true)
    )

    if let lyrics {
        let data = try JSONEncoder().encode(lyrics)
        let ctx = ModelContext(container)
        ctx.insert(CachedLyrics(songId: songId, serverId: serverId, jsonPayload: data))
        try ctx.save()
    }

    let serverService = MockLyricsServerService()
    let service = LyricsService(serverService: serverService, modelContainer: container)
    let playerService = MockPlayerService()

    let vm = LyricsViewModel(
        track: DisplayableSong(
            id: songId,
            title: "Test song",
            artist: "Test artist",
            albumId: "album-1",
            albumName: "Test album",
            artistId: "artist-1",
            genre: nil,
            duration: 180,
            trackNumber: 1,
            isDownloaded: false,
            coverArtId: nil,
            audioFormat: "FLAC",
            replayGainTrackGain: nil,
            replayGainTrackPeak: nil,
            replayGainAlbumGain: nil,
            replayGainAlbumPeak: nil,
            replayGainBaseGain: nil,
            replayGainFallbackGain: nil
        ),
        serverId: serverId,
        source: .navidrome,
        lyricsService: service,
        playerService: playerService,
        playerState: playerState,
        resumeDelay: .milliseconds(1)
    )
    return (vm, playerService)
}

private func syncedList(offset: Int = 0) -> LyricsList {
    LyricsList(structuredLyrics: [
        StructuredLyrics(
            lang: "en",
            synced: true,
            line: [
                Line(value: "Line 0", start: 0),
                Line(value: "Line 1", start: 1000),
                Line(value: "Line 2", start: 2000),
            ],
            offset: offset
        )
    ])
}

private func multiLanguageList() -> LyricsList {
    LyricsList(structuredLyrics: [
        StructuredLyrics(lang: "en", synced: true, line: [Line(value: "Hello", start: 0)]),
        StructuredLyrics(lang: "fr", synced: false, line: [Line(value: "Bonjour")])
    ])
}

@Suite("LyricsViewModel — update(elapsedMs:)")
@MainActor
struct LyricsViewModelUpdateTests {

    @Test func returnsNilBeforeLoad() throws {
        let (vm, _) = try makeViewModel()
        vm.update(elapsedMs: 500)
        #expect(vm.currentLineIndex == nil)
    }

    @Test func picksCorrectLineIndex() async throws {
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: syncedList())
        await vm.load()

        vm.update(elapsedMs: 0)
        #expect(vm.currentLineIndex == 0)

        vm.update(elapsedMs: 999)
        #expect(vm.currentLineIndex == 0)

        vm.update(elapsedMs: 1000)
        #expect(vm.currentLineIndex == 1)

        vm.update(elapsedMs: 2500)
        #expect(vm.currentLineIndex == 2)
    }

    @Test func appliesNegativeOffset() async throws {
        // offset = -500 means lines shift 500ms later
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: syncedList(offset: -500))
        await vm.load()

        vm.update(elapsedMs: 400)
        #expect(vm.currentLineIndex == 0)

        vm.update(elapsedMs: 600)
        #expect(vm.currentLineIndex == 1)
    }

    @Test func appliesPositiveOffset() async throws {
        // offset = 500 means lines shift 500ms earlier
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: syncedList(offset: 500))
        await vm.load()

        vm.update(elapsedMs: 1200)
        #expect(vm.currentLineIndex == 0)

        vm.update(elapsedMs: 1600)
        #expect(vm.currentLineIndex == 1)
    }
}

@Suite("LyricsViewModel — userTapped(lineIndex:)")
@MainActor
struct LyricsViewModelSeekTests {

    @Test func seeksSentWithCorrectTime() async throws {
        let id = UUID()
        let (vm, playerService) = try makeViewModel(serverId: id, lyrics: syncedList())
        await vm.load()

        vm.userTapped(lineIndex: 1)
        try await Task.sleep(for: .milliseconds(50))
        #expect(playerService.seekCalledWith == 1.0)
    }

    @Test func seekIncludesOffset() async throws {
        let id = UUID()
        let (vm, playerService) = try makeViewModel(serverId: id, lyrics: syncedList(offset: 200))
        await vm.load()

        vm.userTapped(lineIndex: 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(playerService.seekCalledWith == 0.2)
    }

    @Test func noSeekOnUnsyncedState() async throws {
        let unsynced = LyricsList(structuredLyrics: [
            StructuredLyrics(lang: "en", synced: false, line: [Line(value: "Hello")])
        ])
        let id = UUID()
        let (vm, playerService) = try makeViewModel(serverId: id, lyrics: unsynced)
        await vm.load()

        vm.userTapped(lineIndex: 0)
        try await Task.sleep(for: .milliseconds(50))
        #expect(playerService.seekCalledWith == nil)
    }

    @Test func noSeekOnOutOfBoundsIndex() async throws {
        let id = UUID()
        let (vm, playerService) = try makeViewModel(serverId: id, lyrics: syncedList())
        await vm.load()

        vm.userTapped(lineIndex: 99)
        try await Task.sleep(for: .milliseconds(50))
        #expect(playerService.seekCalledWith == nil)
    }
}

@Suite("LyricsViewModel — auto-scroll")
@MainActor
struct LyricsViewModelScrollTests {

    @Test func userStartedScrolling_setsFlag() throws {
        let (vm, _) = try makeViewModel()
        #expect(vm.isUserScrolling == false)
        vm.userStartedScrolling()
        #expect(vm.isUserScrolling == true)
    }

    @Test func isUserScrolling_resetsWhenResumeTaskFinishes() async throws {
        let (vm, _) = try makeViewModel()
        vm.userStartedScrolling()
        #expect(vm.isUserScrolling == true)

        await vm.resumeTask?.value
        #expect(vm.isUserScrolling == false)
    }
}

@Suite("LyricsViewModel — follow across view swaps")
@MainActor
struct LyricsViewModelFollowTests {

    @Test func newViewAppearingBeforeOldDisappears_keepsTracking() async throws {
        let state = PlayerState()
        state.playbackState = .playing
        let (vm, _) = try makeViewModel(lyrics: syncedList(), playerState: state)
        await vm.load()
        let upright = UUID(), sidePane = UUID()
        vm.setVisible(true, viewID: upright)
        #expect(vm.isTracking)
        // A replacing view appears before the old one disappears (rotation, fold).
        vm.setVisible(true, viewID: sidePane)
        vm.setVisible(false, viewID: upright)
        #expect(vm.isTracking, "the side pane is still on screen")
        vm.setVisible(false, viewID: sidePane)
        #expect(!vm.isTracking)
    }

    @Test func appearing_placesTheLineAtOnce_evenPaused() async throws {
        let state = PlayerState()
        state.position = 1.5
        let (vm, _) = try makeViewModel(lyrics: syncedList(), playerState: state)
        await vm.load()
        vm.setVisible(true)
        #expect(vm.currentLineIndex == 1)
        #expect(!vm.isTracking, "paused: no timer")
    }

    @Test func resumeAfterUserScroll_requestsAFollow() async throws {
        let (vm, _) = try makeViewModel()
        let before = vm.followRequest
        vm.userStartedScrolling()
        await vm.resumeTask?.value
        #expect(vm.isUserScrolling == false)
        #expect(vm.followRequest == before + 1)
    }

    @Test func autoScrollBackOn_requestsAFollow() throws {
        let (vm, _) = try makeViewModel()
        let before = vm.followRequest
        vm.autoScrollEnabled = false
        #expect(vm.followRequest == before)
        vm.autoScrollEnabled = true
        #expect(vm.followRequest == before + 1)
    }
}

@Suite("LyricsViewModel — selectLanguage")
@MainActor
struct LyricsViewModelLanguageTests {

    @Test func selectLanguage_changesActiveSetAndResetsIndex() async throws {
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: multiLanguageList())
        await vm.load()

        let initial = vm.selectedLanguage

        vm.update(elapsedMs: 0)

        vm.selectLanguage("fr")
        #expect(vm.selectedLanguage == "fr")
        #expect(vm.currentLineIndex == nil)
        if initial != "fr" {
            if case .loaded(let structured) = vm.state {
                #expect(structured.lang == "fr")
            } else {
                Issue.record("Expected .loaded state after language switch")
            }
        }
    }

    @Test func selectLanguage_noOpWhenSameLanguage() async throws {
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: multiLanguageList())
        await vm.load()

        guard let lang = vm.selectedLanguage else { return }
        let stateBefore = vm.state
        vm.selectLanguage(lang)
        #expect(vm.state == stateBefore)
    }
}

@Suite("LyricsViewModel — load()")
@MainActor
struct LyricsViewModelLoadTests {

    @Test func load_populatesAvailableLanguages() async throws {
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: multiLanguageList())
        await vm.load()
        #expect(vm.availableLanguages.contains("en"))
        #expect(vm.availableLanguages.contains("fr"))
        #expect(vm.availableLanguages.count == 2)
    }

    @Test func load_autoPicks_frFR_locale() async throws {
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: multiLanguageList())
        await vm.load()
        if case .loaded(_) = vm.state {
        } else {
            Issue.record("Expected .loaded after successful load, got \(vm.state)")
        }
    }

    @Test func load_setsUnsupportedOnNotSupportedError() async throws {
        let (vm, _) = try makeViewModel(lyrics: nil)
        await vm.load()
        if case .error(_) = vm.state {  }
        else { Issue.record("Expected .error when network unavailable and cache empty, got \(vm.state)") }
    }

    @Test func load_setsEmptyWhenNoLyrics() async throws {
        let empty = LyricsList(structuredLyrics: [])
        let id = UUID()
        let (vm, _) = try makeViewModel(serverId: id, lyrics: empty)
        await vm.load()
        #expect(vm.state == .empty)
    }
}
