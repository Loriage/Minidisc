import AudioStreaming
import AVFoundation
import Foundation
import Testing
import SwiftSonic
@testable import Minidisc

@Suite("Playback diagnostics")
struct PlaybackDiagnosticsTests {
    private func report(_ diagnostics: PlaybackDiagnostics) -> String {
        diagnostics.makeReport(context: .init(
            appVersion: "test", appBuild: "0", operatingSystem: "test", playbackStatus: .loading,
            isPlaybackAvailable: true, networkPath: nil, connectionVersion: nil
        ))
    }

    @Test func reportSeparatesCurrentSettingsFromEngineObservations() {
        let output = PlaybackDiagnostics().makeReport(context: .init(
            appVersion: "test", appBuild: "0", operatingSystem: "test", playbackStatus: .playing,
            isPlaybackAvailable: true, networkPath: nil, connectionVersion: nil,
            settings: .init(wifiQuality: .original, cellularQuality: .mp3_192, selectedQuality: .mp3_192,
                offlineMode: false, cacheFormat: .matchStream, cacheOverCellular: false,
                cacheCapacityMB: 512, offlineFavorites: true,
                crossfade: .init(duration: 0, disableForGapless: true),
                replayGain: .init(enabled: false, mode: .track, preAmp: 0, preventClipping: true)),
            queueCount: 12, queueIndex: 2, position: 0, duration: 180, waitingReason: .buffering,
            lowPowerMode: true, thermalState: .nominal
        ))
        #expect(output.contains("visible-wait=buffering"))
        #expect(output.contains("wifi=original cellular=mp3_192 selected-now=mp3_192"))
        #expect(output.contains("count=12 index=2 (zero-based)"))
        #expect(output.contains("Device: low-power=true thermal=nominal"))
        #expect(output.contains("No active engine observation available"))
    }

    @Test func requestParametersAreAllowlistedAndDoNotPromiseOriginalAudio() throws {
        let url = try #require(URL(string: "https://user:password@secret.example/private/SONG?u=PRIVATE_USER&t=PRIVATE_TOKEN&format=mp3&maxBitRate=192&estimateContentLength=true"))
        let request = PlaybackRequestDiagnostics(url: url, headerCount: 2)
        #expect(request.requestedFormat == .mp3)
        #expect(request.maxBitRate == 192)
        #expect(request.estimateContentLength == true)
        let diagnostics = PlaybackDiagnostics()
        diagnostics.record(.sourceRequest(.init(rawValue: 7), request))
        let output = report(diagnostics)
        #expect(output.contains("requested-format=mp3 max-kbps=192"))
        for secret in ["password", "secret.example", "SONG", "PRIVATE_USER", "PRIVATE_TOKEN"] {
            #expect(!output.contains(secret))
        }
        let original = PlaybackRequestDiagnostics(url: URL(string: "https://secret.example/rest/stream?id=SECRET")!, headerCount: 0)
        #expect(original.requestedFormat == .serverDefault)
        #expect(original.maxBitRate == nil)
        let hostile = PlaybackRequestDiagnostics(url: URL(string: "https://secret.example/?format=SECRET&maxBitRate=SECRET&timeOffset=nan&estimateContentLength=SECRET")!, headerCount: 0)
        #expect(hostile.requestedFormat == .other)
        #expect(hostile.timeOffset == nil)
        #expect(!hostile.description.contains("SECRET"))
    }

    @Test func serverFailuresKeepStatusButExcludePayloadsAndHosts() {
        let diagnostics = PlaybackDiagnostics()
        diagnostics.record(.serverProbeCompleted(request: 1, seconds: 2.5, availability: .unknown,
            failure: PlaybackDiagnosticFailure(SwiftSonicError.httpError(statusCode: 503, endpoint: "PRIVATE_ENDPOINT", serverHost: "PRIVATE_HOST"))))
        diagnostics.record(.operationFailed(item: .init(rawValue: 9), failure: PlaybackDiagnosticFailure(
            SwiftSonicError.insecureRedirect(from: URL(string: "https://PRIVATE_HOST/PRIVATE_TOKEN")!, to: URL(string: "https://PRIVATE_DESTINATION")!))))
        let output = report(diagnostics)
        #expect(output.contains("getSong request=1 completed elapsed=2.50s"))
        #expect(output.contains("kind=http status=503"))
        #expect(output.contains("kind=redirectBlocked"))
        #expect(!output.contains("PRIVATE_"))
        let denied = PlaybackDiagnosticFailure(MinidiscError.connectionFailed(underlying: URLError(.dataNotAllowed)))
        #expect(denied.description.contains("cellular-data-not-allowed"))
        #expect(PlaybackDiagnosticFailure(MinidiscError.timeout).kind == .timeout)
    }

    @Test func noisyEventsAreGroupedAndFailuresSurviveTimelineEviction() {
        let diagnostics = PlaybackDiagnostics(capacity: 2)
        diagnostics.record(.engineFailure(AudioEngineFailure(error: URLError(.timedOut)), playbackToken: .init(rawValue: 4)))
        for _ in 0..<10 { diagnostics.record(.engineStateChanged(.buffering)) }
        diagnostics.record(.engineStateChanged(.playing))
        let output = report(diagnostics)
        #expect(output.contains("repeated 10x"))
        #expect(output.contains("received=12 rows=2/2 evicted-events=1"))
        #expect(output.contains("[ERROR] [ENGINE] engine failure item=4"))
        #expect(output.contains("meaning=request-timeout"))
        let timeline = output.components(separatedBy: "=== TIMELINE").last ?? ""
        #expect(!timeline.contains("engine failure"))
    }

    @Test func previewSkipsRoutineEventsAndNeverReadsArchives() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diagnostics = PlaybackDiagnostics(persistenceDirectory: directory)
        diagnostics.record(.engineStateChanged(.playing))
        diagnostics.record(.operationFailed(item: nil, failure: .init(CancellationError())))
        diagnostics.record(.serverProbeCompleted(request: 1, seconds: 1, availability: .unknown,
                                                 failure: .init(URLError(.cancelled))))
        diagnostics.record(.seekCompleted(item: nil, target: 20, position: 0, succeeded: false, stale: true))
        diagnostics.flush()
        // The archive reader discards malformed files. Refresh must never invoke it.
        let unread = directory.appendingPathComponent("unread.json")
        try Data("invalid".utf8).write(to: unread)
        #expect(diagnostics.preview().issues.isEmpty)
        #expect(FileManager.default.fileExists(atPath: unread.path))
        #expect(report(diagnostics).contains("=== PREVIOUS LAUNCHES ==="))
        #expect(!FileManager.default.fileExists(atPath: unread.path))
    }

    @Test func previewGroupsFailuresAcrossItemsAndKeepsOnlyTheFiveLatestProblems() {
        let diagnostics = PlaybackDiagnostics(capacity: 2)
        for code in 501...506 {
            let failure = PlaybackDiagnosticFailure(SwiftSonicError.httpError(
                statusCode: code, endpoint: "PRIVATE_ENDPOINT", serverHost: "PRIVATE_HOST"))
            diagnostics.record(.operationFailed(item: .init(rawValue: UInt64(code)), failure: failure))
        }
        let repeated = PlaybackDiagnosticFailure(SwiftSonicError.httpError(
            statusCode: 501, endpoint: "PRIVATE_OTHER", serverHost: "PRIVATE_SERVER"))
        for _ in 0..<2 {
            diagnostics.record(.operationFailed(item: .init(rawValue: 9), failure: repeated))
        }
        diagnostics.record(.engineStateChanged(.buffering))
        diagnostics.record(.engineStateChanged(.playing))
        let issues = diagnostics.preview().issues
        #expect(issues.compactMap(\.problem.code) == ["HTTP 501", "HTTP 506", "HTTP 505", "HTTP 504", "HTTP 503"])
        #expect(issues.map(\.count) == [3, 1, 1, 1, 1])
        #expect(issues.allSatisfy { $0.isError })
        #expect(!String(describing: issues).contains("PRIVATE_"))
        #expect(report(diagnostics).contains("status=502"))
    }

    @Test func previewPrefersAnActionableFailureOverItsStateChanges() throws {
        let diagnostics = PlaybackDiagnostics()
        diagnostics.record(.engineStateChanged(.error))
        #expect(diagnostics.preview().issues.count == 1)
        diagnostics.record(.engineFailure(.init(error: URLError(.timedOut)), playbackToken: .init(rawValue: 1)))
        diagnostics.record(.playbackStateChanged(.error))
        let preview = diagnostics.preview()
        let issue = try #require(preview.issues.first)
        #expect(preview.issues.count == 1)
        #expect(issue.count == 1)
        #expect(issue.problem.title.key == "Connection Timed Out")
        #expect(issue.detail?.key == "The operation timed out. Please check your connection and try again.")
    }

    @Test func previewClearsOldOutputAndRetainsGroupedWarnings() throws {
        let diagnostics = PlaybackDiagnostics()
        let token = AudioEnginePlaybackToken(rawValue: 1)
        diagnostics.record(.streamingEngineSnapshot(.init(
            token: token, state: .playing, position: 1, duration: 30, renderedFrames: 44100,
            intended: true, seeking: false, queued: false, overlapping: false, route: .airPlay, outputMode: .renderer
        )))
        #expect(diagnostics.preview().output == "Renderer · AirPlay")
        diagnostics.record(.health(token, .clockStopped, seconds: 10))
        diagnostics.record(.health(token, .progressRecovered, seconds: 12))
        diagnostics.record(.activeItem(.init(rawValue: 2), source: .remoteStream))
        diagnostics.record(.health(.init(rawValue: 2), .clockStopped, seconds: 11))
        let preview = diagnostics.preview()
        #expect(preview.output == nil)
        let warning = try #require(preview.issues.first)
        #expect(preview.issues.count == 1)
        #expect(!warning.isError)
        #expect(warning.count == 2)
    }

    @Test func previewDistinguishesFailedResumeFromManualSeekAndKeepsLatestAttempt() throws {
        let diagnostics = PlaybackDiagnostics()
        let token = AudioEnginePlaybackToken(rawValue: 1)
        let song = PlaybackDiagnostics.Preview.Media(id: "PRIVATE_ID", title: "PRIVATE_TITLE")
        diagnostics.record(.activeItem(token, source: .cache), media: song)
        for elapsed in [7.95, 8.04] {
            let failure = PlaybackDiagnosticFailure(MinidiscError.playbackPositionUnavailable,
                                                    resume: .init(target: 124.92, elapsed: elapsed))
            diagnostics.record(.operationFailed(item: token, failure: failure))
            diagnostics.record(.playbackStateChanged(.error))
        }
        diagnostics.record(.seekCompleted(item: token, target: 124.92, position: 0, succeeded: false, stale: false))
        diagnostics.record(.seekCompleted(item: token, target: 10, position: 0, succeeded: false, stale: false))
        diagnostics.record(.activeItem(.init(rawValue: 2), source: .remoteStream), media: song)
        let issues = diagnostics.preview().issues
        #expect(issues.map(\.count) == [1, 1, 2])
        #expect(issues.first?.problem.title.key == "Couldn’t jump to %@")
        let resume = try #require(issues.last)
        #expect(resume.source == .cache)
        #expect(resume.problem.title.key == "Couldn’t resume at %@")
        #expect(String(localized: resume.problem.title).contains("2:05"))
        #expect(resume.detail?.key == "Playback stopped after %@ without confirming the saved position.")
        #expect(resume.latestEvent.contains("resume-target=124.92s elapsed=8.04s"))
        #expect(!resume.latestEvent.contains("PRIVATE_"))
        let text = report(diagnostics)
        #expect(text.contains(resume.latestEvent))
        #expect(!text.contains("PRIVATE_"))
    }

    @Test func previewGroupsOnlyMatchingSourcesAndKeepsServerMessagesPrivate() {
        let diagnostics = PlaybackDiagnostics()
        let song = PlaybackDiagnostics.Preview.Media(id: "PRIVATE_ID", title: "PRIVATE_TITLE")
        let failure = PlaybackDiagnosticFailure(SwiftSonicError.httpError(
            statusCode: 429, endpoint: "PRIVATE_ENDPOINT", serverHost: "PRIVATE_HOST"))
        for source in [PlaybackDiagnostics.SourceKind.remoteStream, .cache] {
            let token = AudioEnginePlaybackToken(rawValue: source == .cache ? 1 : 2)
            diagnostics.record(.activeItem(token, source: source), media: song)
            diagnostics.record(.operationFailed(item: token, failure: failure))
        }
        let issues = diagnostics.preview().issues
        #expect(issues.compactMap(\.source) == [.cache, .remoteStream])
        #expect(issues.allSatisfy { $0.problem.code == "HTTP 429" && $0.count == 1 })
        #expect(issues.allSatisfy { $0.detail?.key == "Too many requests. Please wait before trying again." })
        #expect(issues.allSatisfy { !$0.latestEvent.contains("PRIVATE_") })
    }

    @Test func previewRetainsMediaPerIssueWithoutExportingIt() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let diagnostics = PlaybackDiagnostics(persistenceDirectory: directory)
        let first = PlaybackDiagnostics.Preview.Media(id: "PRIVATE_ID", title: "PRIVATE_TITLE", artist: "PRIVATE_ARTIST")
        let second = PlaybackDiagnostics.Preview.Media(id: "PRIVATE_OTHER", title: first.title, artist: first.artist)
        let radio = PlaybackDiagnostics.Preview.Media(id: "radio:PRIVATE_ID", title: "PRIVATE_STATION")
        let interruption = PlaybackDiagnostics.Event.audioSession(.interruptionBegan(routeDisconnected: false))
        diagnostics.record(.activeItem(.init(rawValue: 1), source: .remoteStream), media: first)
        diagnostics.record(interruption)
        diagnostics.record(.activeItem(.init(rawValue: 2), source: .cache), media: second)
        diagnostics.record(interruption)
        diagnostics.record(interruption)
        diagnostics.record(.activeItem(.init(rawValue: 3), source: .liveStream), media: radio)
        diagnostics.record(interruption)
        diagnostics.record(.command(.stop))
        diagnostics.record(interruption)
        let issues = diagnostics.preview().issues
        #expect(issues.compactMap(\.media) == [radio, second, first])
        #expect(issues.map(\.count) == [1, 1, 2, 1])
        #expect(!report(diagnostics).contains("PRIVATE_"))
        diagnostics.flush()
        let archived = report(PlaybackDiagnostics(persistenceDirectory: directory))
        #expect(archived.contains("=== LAST RECORDED CONTEXT ==="))
        #expect(!archived.contains("PRIVATE_"))
    }

    @Test func previewDoesNotAttributeALateFailureToTheNewSong() {
        let diagnostics = PlaybackDiagnostics()
        let first = AudioEnginePlaybackToken(rawValue: 1)
        let next = AudioEnginePlaybackToken(rawValue: 2)
        let song = PlaybackDiagnostics.Preview.Media(id: "song", title: "Current")
        diagnostics.record(.activeItem(next, source: .remoteStream), media: song)
        diagnostics.record(.health(next, .clockStopped, seconds: 10))
        diagnostics.record(.health(first, .clockStopped, seconds: 10))
        let issues = diagnostics.preview().issues
        #expect(issues.count == 2)
        #expect(issues.first?.media == nil)
        #expect(issues.last?.media == song)
    }

    @Test func previewOnlyShowsRequestsForTheActiveItem() {
        let diagnostics = PlaybackDiagnostics()
        let first = AudioEnginePlaybackToken(rawValue: 1)
        let next = AudioEnginePlaybackToken(rawValue: 2)
        let remote = PlaybackRequestDiagnostics(url: URL(string: "https://example.org/?format=opus")!, headerCount: 1)
        let local = PlaybackRequestDiagnostics(url: URL(fileURLWithPath: "/tmp/example.flac"), headerCount: 0)
        diagnostics.record(.activeItem(first, source: .remoteStream), request: remote)
        diagnostics.record(.sourceRequest(next, local))
        #expect(diagnostics.preview().source == .remoteStream)
        #expect(diagnostics.preview().request == remote)
        diagnostics.record(.activeItem(next, source: .download))
        diagnostics.record(.sourceRequest(first, remote))
        #expect(diagnostics.preview().request == local)
        diagnostics.record(.activeItem(.init(rawValue: 3), source: .cache))
        #expect(diagnostics.preview().request == nil)
        diagnostics.record(.command(.stop))
        #expect(diagnostics.preview().source == nil)
        #expect(diagnostics.preview().request == nil)
    }

    @Test func exportedSummaryDoesNotPresentThePreviousTrackAsCurrent() {
        let diagnostics = PlaybackDiagnostics()
        let item = AVPlayerItem(url: URL(fileURLWithPath: "/tmp/private-song.flac"))
        diagnostics.record(.engineSnapshot(AudioEngineDiagnosticSnapshot(
            trigger: .sample, token: .init(rawValue: 1), role: .active, player: AVQueuePlayer(), item: item,
            intendedPlayback: true, airPlay: false, replayGainTap: false
        )))
        #expect(report(diagnostics).contains("Observed"))
        diagnostics.record(.activeItem(.init(rawValue: 2), source: .remoteStream))
        #expect(report(diagnostics).contains("No active engine observation available"))
    }

    @Test func bufferedDurationDoesNotCountDataBeyondAGap() {
        func range(_ start: Double, _ duration: Double) -> CMTimeRange {
            CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                        duration: CMTime(seconds: duration, preferredTimescale: 600))
        }
        let ranges = [range(20, 10), range(8, 4), range(0, 10), range(12, 3)]
        #expect(AudioEngineDiagnosticSnapshot.bufferedSeconds(aheadOf: 5, ranges: ranges) == 10)
        #expect(AudioEngineDiagnosticSnapshot.bufferedSeconds(aheadOf: 17, ranges: ranges) == 0)
        #expect(AudioEngineDiagnosticSnapshot.bufferedSeconds(aheadOf: 22, ranges: ranges) == 8)
        #expect(AudioEngineDiagnosticSnapshot.bufferedSeconds(aheadOf: .nan, ranges: ranges) == 0)
    }

    @Test func engineSnapshotExcludesAssetURLsAndUnknownWaitingReasons() {
        let secret = "PRIVATE_TOKEN_AND_SONG"
        let item = AVPlayerItem(url: URL(string: "https://secret.example/\(secret)?token=\(secret)")!)
        let snapshot = AudioEngineDiagnosticSnapshot(
            trigger: .stalled, token: .init(rawValue: 42), role: .queued,
            player: AVQueuePlayer(), item: item, intendedPlayback: true,
            airPlay: true, replayGainTap: false
        )
        let diagnostics = PlaybackDiagnostics()
        diagnostics.record(.engineSnapshot(snapshot))
        diagnostics.record(.activeItem(.init(rawValue: 42), source: .remoteStream))
        diagnostics.record(.nowPlayingRequested(.init(rawValue: 42)))
        let report = diagnostics.makeReport(context: .init(
            appVersion: "test", appBuild: "0", operatingSystem: "test", playbackStatus: .loading,
            isPlaybackAvailable: true, networkPath: nil, connectionVersion: nil
        ))
        #expect(report.contains("trigger=stalled item=42 role=queued"))
        #expect(report.contains("airplay=true"))
        #expect(report.contains("duration=unknown"))
        #expect(report.contains("access={unavailable}"))
        #expect(report.contains("active-item=42 source=remoteStream"))
        #expect(report.contains("now-playing-requested item=42"))
        #expect(!report.contains(secret))
        #expect(!report.contains("secret.example"))
        #expect(AudioEngineDiagnosticSnapshot.WaitingReason(.init(rawValue: secret)) == .other)
        #expect(AudioEngineDiagnosticSnapshot.WaitingReason(.toMinimizeStalls) == .minimizeStalls)
    }

    @Test func engineFailureKeepsCodesWithoutErrorPayloads() {
        let secret = "PRIVATE_TOKEN_AND_SONG"
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11800, userInfo: [
            NSLocalizedDescriptionKey: secret,
            NSUnderlyingErrorKey: NSError(domain: NSURLErrorDomain, code: -1008, userInfo: [
                NSURLErrorFailingURLErrorKey: URL(string: "https://example.com/\(secret)")!
            ])
        ])
        let failure = AudioEngineFailure(error: error, logCode: .init(domain: secret, value: 404))
        let diagnostics = PlaybackDiagnostics()
        diagnostics.record(.engineFailure(failure, playbackToken: .init(rawValue: 3)))
        let report = diagnostics.makeReport(context: .init(
            appVersion: "test", appBuild: "0", operatingSystem: "test", playbackStatus: .error,
            isPlaybackAvailable: true, networkPath: nil, connectionVersion: nil
        ))
        #expect(report.contains("avFoundation:-11800,url:-1008,other:404"))
        #expect(report.contains("item=3"))
        #expect(!report.contains(secret))
        #expect(!report.contains("example.com"))
    }

    @Test func reportRedactsNetworkAndServerDetails() throws {
        let diagnostics = PlaybackDiagnostics(capacity: 10)
        let endpointURL = try #require(
            URL(string: "https://secret.music.example:8443/private/path?token=do-not-share")
        )
        let version = ServerConnection.Version(serverID: UUID(), revision: 4)
        diagnostics.record(
            .connectionChanged(
                version: version,
                endpoint: PlaybackDiagnostics.ServerEndpoint(
                    url: endpointURL,
                    customHeaderCount: 2
                )
            )
        )
        let path = NetworkPathEvent(
            generation: 7,
            descriptor: NetworkPathDescriptor(
                isOnline: true,
                isExpensive: false,
                isConstrained: false,
                supportsDNS: true,
                supportsIPv4: true,
                supportsIPv6: true,
                interfaces: [.wifi],
                gateways: ["192.168.1.1"]
            )
        )
        diagnostics.record(.networkPathChanged(PlaybackDiagnostics.NetworkPath(path)))
        diagnostics.recordHomeContentReady(after: 0.25, fromCache: true)
        diagnostics.recordDownloadOutcome(succeeded: false)

        let report = diagnostics.makeReport(
            context: PlaybackDiagnostics.ReportContext(
                appVersion: "26.8.2",
                appBuild: "1",
                operatingSystem: "iOS",
                playbackStatus: .playing,
                isPlaybackAvailable: true,
                networkPath: PlaybackDiagnostics.NetworkPath(path),
                connectionVersion: version
            )
        )

        #expect(!report.contains("secret.music.example"))
        #expect(!report.contains("private/path"))
        #expect(!report.contains("do-not-share"))
        #expect(!report.contains("192.168.1.1"))
        #expect(!report.contains(version.serverID.uuidString))
        #expect(report.contains("custom-header-count=2"))
        #expect(report.contains("interfaces=wifi"))
        #expect(report.contains("home-data-ready samples=1 p50=0.250s cache-loads=1"))
        #expect(report.contains("download-attempts completed=0 failed=1"))
    }

    @Test func bufferKeepsOnlyNewestEvents() {
        let diagnostics = PlaybackDiagnostics(capacity: 2)
        diagnostics.record(.application(.launchStarted(attempt: 1)))
        diagnostics.record(.application(.launchStarted(attempt: 2)))
        diagnostics.record(.application(.launchStarted(attempt: 3)))

        let path = PlaybackDiagnostics.NetworkPath(.initial)
        let report = diagnostics.makeReport(
            context: PlaybackDiagnostics.ReportContext(
                appVersion: "1",
                appBuild: "1",
                operatingSystem: "iOS",
                playbackStatus: .idle,
                isPlaybackAvailable: false,
                networkPath: path,
                connectionVersion: nil
            )
        )

        #expect(!report.contains("attempt=1"))
        #expect(report.contains("attempt=2"))
        #expect(report.contains("attempt=3"))
    }

    @Test func launchFailureReportWorksBeforeNetworkAndServicesExist() {
        let diagnostics = PlaybackDiagnostics(capacity: 4)
        diagnostics.record(
            .application(.launchFailed(errorDomain: "SwiftData", errorCode: 134060))
        )

        let report = diagnostics.makeReport(
            context: PlaybackDiagnostics.ReportContext(
                appVersion: "26.8.3",
                appBuild: "25",
                operatingSystem: "iOS",
                playbackStatus: .idle,
                isPlaybackAvailable: false,
                networkPath: nil,
                connectionVersion: nil
            )
        )

        #expect(report.contains("Network: unavailable"))
        #expect(report.contains("error-domain=SwiftData error-code=134060"))
    }
}
