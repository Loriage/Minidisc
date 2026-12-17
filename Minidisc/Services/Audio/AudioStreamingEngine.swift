import AudioStreaming
import Foundation

/// Owns AudioStreaming's native sequential queue and an independent incoming crossfade deck.
/// PlayerService remains authoritative for transport intent, the logical queue and system recovery.
nonisolated final class AudioStreamingEngine: AudioEngine, @unchecked Sendable {
    private final class Item {
        let token: AudioEnginePlaybackToken
        let trackID: String
        let url: URL
        let headers: [String: String]
        var gain: Float
        var entryID: UUID?
        var startedAt: Date?
        var audibleDuration: Double = 0
        var measuredDuration: Double = 0

        init(token: AudioEnginePlaybackToken, trackID: String, url: URL,
             headers: [String: String], gain: Float) {
            self.token = token; self.trackID = trackID; self.url = url
            self.headers = headers; self.gain = gain
        }
    }

    private final class Deck {
        let id = UUID()
        let driver: any StreamingAudioDriver
        // AudioStreaming may fall back to RemoteIO. Don't repeatedly reopen a working fallback.
        let requestedOutput: AudioPlayerOutputMode
        var item: Item
        var lastPosition: Double = 0
        var ended = false
        var pendingEnd: Double?

        init(driver: any StreamingAudioDriver, requestedOutput: AudioPlayerOutputMode, item: Item) {
            self.requestedOutput = requestedOutput
            self.driver = driver; self.item = item
        }
    }

    private final class Preparation {
        let item: Item
        var overlap: Double
        var queued = false
        var deck: Deck?
        var rampDuration: Double?
        var lastIncomingPosition: Double = 0

        init(item: Item, overlap: Double) { self.item = item; self.overlap = overlap }
    }

    private let lock = NSRecursiveLock()
    private let factory: @Sendable (AudioPlayerOutputMode) -> any StreamingAudioDriver
    private let diagnostics: PlaybackDiagnostics?
    private weak var storedDelegate: (any AudioEngineDelegate)?
    private var active: Deck?
    private var preparation: Preparation?
    private var handoffToken: AudioEnginePlaybackToken?
    private var nextToken: UInt64 = 0
    private var shouldPlay = false
    private var route: AudioPlaybackRoute = .standard
    private var preferredOutput: AudioPlayerOutputMode {
        switch route {
        case .airPlay, .carPlay: .renderer
        case .standard, .bluetoothA2DP: .remoteIO
        }
    }
    private var userVolume: Float = 1
    private var gainDB: Float = 0
    private var metadataDuration: Double = 0
    private var seekGeneration: UInt64 = 0
    private var seeking = false
    private var restoring = false
    private var restorationTask: Task<Void, Never>?
    private var timer: DispatchSourceTimer?
    private var lastDiagnosticTime: TimeInterval = 0
    private var health = PlaybackDiagnosticHealth()
    private let seekTimeout: Duration

    init(diagnostics: PlaybackDiagnostics? = nil, seekTimeout: Duration = .seconds(8),
         driverFactory: @escaping @Sendable (AudioPlayerOutputMode) -> any StreamingAudioDriver = {
             AudioStreamingDriver(outputMode: $0)
         }) {
        self.diagnostics = diagnostics
        self.factory = driverFactory
        self.seekTimeout = seekTimeout
    }

    deinit {
        restorationTask?.cancel()
        timer?.cancel()
        active?.driver.onEvent = nil
        active?.driver.stop()
        preparation?.deck?.driver.onEvent = nil
        preparation?.deck?.driver.stop()
    }

    var delegate: (any AudioEngineDelegate)? {
        get { lock.withLock { storedDelegate } }
        set { lock.withLock { storedDelegate = newValue } }
    }

    @discardableResult
    func play(trackID: String, url: URL, headers: [String: String]) -> AudioEnginePlaybackToken {
        lock.withLock {
            if let active, handoffToken == active.item.token, active.item.trackID == trackID {
                handoffToken = nil
                shouldPlay = true
                if !restoring && !seeking { active.driver.resume() }
                // Native queue/crossfade playback may already be running. The service has
                // just adopted this token and cannot rely on another native state change.
                reportCurrentPlaybackState(active)
                startTimer()
                return active.item.token
            }
            invalidateSeek()
            shouldPlay = true
            handoffToken = nil
            metadataDuration = 0
            if let prepared = preparation, prepared.item.trackID == trackID, let active {
                preparation = nil
                if let incoming = prepared.deck {
                    dispose(active)
                    self.active = incoming
                    incoming.driver.volume = userVolume
                    incoming.driver.resume()
                } else if prepared.queued, active.pendingEnd != nil, prepared.item.entryID != nil,
                          active.requestedOutput == preferredOutput {
                    // EOF already moved the native queue while we were paused. Adopt that
                    // confirmed entry without restarting it or skipping another song.
                    active.item = prepared.item
                    active.ended = false
                    active.pendingEnd = nil
                    active.lastPosition = finite(active.driver.position)
                    active.driver.applyGain(dB: prepared.item.gain)
                    active.driver.resume()
                } else {
                    // playNextInQueue only advances entries still in `upcoming`.
                    // A decoded entry makes it a no-op. Manual Next must reopen its source
                    // on a fresh reader so the old clock, duration and callbacks cannot leak.
                    dispose(active)
                    self.active = makeDeck(prepared.item, volume: userVolume)
                    self.active?.driver.play(url: prepared.item.url, headers: prepared.item.headers)
                }
                if let active = self.active {
                    if active.item.entryID != nil { reportCurrentPlaybackState(active) }
                    else { report(.buffering, deck: active) }
                }
                startTimer()
                return prepared.item.token
            }
            discardPreparation(reloadNativeQueue: false)
            if let active { dispose(active) }
            let item = makeItem(trackID: trackID, url: url, headers: headers, gain: gainDB)
            let deck = makeDeck(item, volume: userVolume)
            active = deck
            report(.buffering, deck: deck)
            deck.driver.play(url: url, headers: headers)
            startTimer()
            return item.token
        }
    }

    func pause() {
        lock.withLock {
            shouldPlay = false
            if seeking {
                stopSilentSeekOnAirPlay()
            } else {
                active?.driver.pause()
            }
            if let preparation, preparation.deck != nil {
                discardPreparation(reloadNativeQueue: false)
                preparation.item.entryID = nil
                preparation.item.startedAt = nil
                preparation.item.audibleDuration = 0
                self.preparation = Preparation(item: preparation.item, overlap: preparation.overlap)
            }
            timer?.cancel()
            timer = nil
            health.reset()
            if let active { report(.paused, deck: active) }
        }
    }

    func resume() {
        lock.withLock {
            guard let active, !active.ended else { return }
            shouldPlay = true
            if let position = active.pendingEnd {
                active.pendingEnd = nil
                finish(active, position: position)
                if let incoming = self.active, !incoming.ended, !restoring {
                    incoming.driver.resume()
                    reportCurrentPlaybackState(incoming)
                }
                startTimer()
                return
            }
            updateActiveOutput()
            if !seeking, !restoring, self.active === active {
                active.driver.resume()
                if active.driver.state == .playing { report(.playing, deck: active) }
            }
            startTimer()
        }
    }

    func stop() {
        lock.withLock {
            shouldPlay = false
            invalidateSeek()
            discardPreparation(reloadNativeQueue: false)
            if let active { dispose(active) }
            active = nil
            handoffToken = nil
            metadataDuration = 0
            health.reset()
            timer?.cancel()
            timer = nil
        }
    }

    func resetAfterMediaServicesReset() {
        // Every physical AudioPlayer and EQ node is discarded. User volume and tokens survive.
        stop()
    }

    var volume: Float {
        get { lock.withLock { userVolume } }
        set {
            lock.withLock {
                userVolume = newValue.isFinite ? min(1, max(0, newValue)) : 0
                applyVolumes()
            }
        }
    }
    var progress: Double {
        lock.withLock {
            guard let active else { return 0 }
            if let end = active.pendingEnd { return end }
            if restoring || seeking || active.ended { return active.lastPosition }
            return finite(active.driver.position)
        }
    }
    var duration: Double {
        lock.withLock {
            guard let active else { return 0 }
            // Catalogue durations are rounded to seconds and can differ from the selected
            // encoded file. Once parsed, use its duration for the scrubber and the crossfade.
            // AudioStreaming returns max(estimatedDuration, progress), including a synthetic
            // seek target: never turn that moving playhead into a new total duration.
            // Parsing can finish before the asynchronous didStartPlaying callback.
            if !seeking && !restoring, !active.ended, active.pendingEnd == nil {
                let parsed = finite(active.driver.duration)
                let position = finite(active.driver.position)
                if parsed > 0, parsed > position + 0.05 {
                    active.item.measuredDuration = parsed
                }
            }
            return active.item.measuredDuration > 0 ? active.item.measuredDuration : metadataDuration
        }
    }
    var isSeekable: Bool { lock.withLock { active?.driver.isSeekable == true } }
    var isReady: Bool { lock.withLock { active == nil } }
    // RemoteAudioSource already reconnects after a path failure. Cancelling a decoded queue
    // would instead rebuild the active reader and discard otherwise playable PCM buffers.
    var preservesPreloadOnNetworkChange: Bool { true }
    var preservesPreloadOnAirPlayChange: Bool { true }

    func applyReplayGain(dB: Float) {
        lock.withLock {
            gainDB = dB.isFinite ? dB : 0
            active?.item.gain = gainDB
            active?.driver.applyGain(dB: gainDB)
        }
    }

    func setTrackDuration(_ seconds: Double) {
        lock.withLock { metadataDuration = finite(seconds) }
    }

    func preloadNext(trackID: String, url: URL, headers: [String: String],
                     crossfadeDuration: Double, replayGainDB: Float) {
        lock.withLock {
            guard active != nil else { return }
            let overlap = route == .airPlay ? 0 : finite(crossfadeDuration)
            if let preparation, preparation.item.trackID == trackID,
               preparation.item.url == url, preparation.item.headers == headers,
               preparation.queued || (preparation.overlap == 0) == (overlap == 0) {
                // Once sequential audio is queued, switching it to a crossfade would require
                // restarting the current reader. Apply that mode to the next unprepared pair.
                if !preparation.queued { preparation.overlap = overlap }
                preparation.item.gain = replayGainDB
                preparation.deck?.driver.applyGain(dB: replayGainDB)
                submitNativeQueueIfReady()
                return
            }
            discardPreparation(reloadNativeQueue: true)
            preparation = Preparation(item: makeItem(trackID: trackID, url: url, headers: headers,
                                                    gain: replayGainDB), overlap: overlap)
            submitNativeQueueIfReady()
        }
    }

    func cancelPreload() { lock.withLock { discardPreparation(reloadNativeQueue: true) } }

    func setPlaybackRoute(_ route: AudioPlaybackRoute) {
        lock.withLock {
            guard self.route != route else { return }
            self.route = route
            stopSilentSeekOnAirPlay()
            if route == .airPlay, let preparation, preparation.overlap > 0 {
                resetPreparation(preparation, overlap: 0)
            }
            updateActiveOutput()
            submitNativeQueueIfReady()
        }
    }

    private func resetPreparation(_ pending: Preparation, overlap: Double) {
        discardPreparation(reloadNativeQueue: false)
        pending.item.entryID = nil
        pending.item.startedAt = nil
        pending.item.audibleDuration = 0
        preparation = Preparation(item: pending.item, overlap: overlap)
    }

    // AudioStreaming fixes the output at creation. Never restart a song on an AirPlay
    // speaker to change modes: it can ignore mute while seeking back to the playhead.
    private func updateActiveOutput() {
        guard let active, !active.ended, active.pendingEnd == nil, !seeking, !restoring,
              active.requestedOutput != preferredOutput else { return }
        let position = finite(active.driver.position)
        let live = active.item.trackID.hasPrefix("radio:") || (!active.driver.isSeekable && duration == 0)
        if route == .airPlay && !live { return }
        // Don't reconnect a paused live stream or start a fresh song just to change its output.
        if !shouldPlay && (live || position == 0) { return }
        if let preparation { resetPreparation(preparation, overlap: preparation.overlap) }
        if live || position == 0 {
            dispose(active)
            active.item.entryID = nil
            let replacement = makeDeck(active.item, volume: userVolume)
            self.active = replacement
            report(.buffering, deck: replacement)
            replacement.driver.play(url: active.item.url, headers: active.item.headers)
        } else {
            restore(active, at: position)
        }
    }

    /// AudioStreaming reports the requested target before rendering it. Require two advancing
    /// observations of decoded frames at the target while muted, never just `progress == target`.
    func seek(to seconds: Double) async -> Bool {
        await seek(to: seconds, restoringDeck: nil)
    }

    private func seek(to seconds: Double, restoringDeck: UUID?) async -> Bool {
        guard seconds.isFinite, seconds >= 0 else { return false }
        let request: (deck: Deck, generation: UInt64, canCorrectOffset: Bool)? = lock.withLock {
            guard var active, !Task.isCancelled else { return nil }
            if active.item.entryID != nil, active.driver.duration > 0, !active.driver.isSeekable {
                return nil
            }
            if let restoringDeck {
                guard active.id == restoringDeck, restoring else { return nil }
            } else if restoring {
                invalidateSeek()
            }
            let needsSilentReader = route == .airPlay && active.driver.outputMode == .renderer
                && (!shouldPlay || active.pendingEnd != nil)
            // With flushQueueOnSeek disabled the reader requeues decoded entries itself.
            if let pending = preparation, needsSilentReader || active.pendingEnd != nil || pending.deck != nil {
                resetPreparation(pending, overlap: pending.overlap)
            }
            let position = needsSilentReader ? progress : 0
            seekGeneration &+= 1
            seeking = true
            if needsSilentReader {
                active = reopenSilently(active, at: position)
            }
            active.driver.muted = true
            active.ended = false
            if active.pendingEnd != nil {
                active.pendingEnd = nil
                active.item.entryID = nil
                active.driver.play(url: active.item.url, headers: active.item.headers)
            }
            let url = active.item.url
            // Subsonic stream endpoints have no file extension. Only retry after
            // observing an actual miss on a seekable item with a known duration.
            let remote = url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http"
            return (active, seekGeneration, remote || (url.isFileURL && url.pathExtension.lowercased() == "flac"))
        }
        guard let request else { return false }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: seekTimeout)
        var issued = false
        var target = seconds
        var corrections = 0
        var evaluatedOffset = false
        var firstObservedPosition: Double?
        var issuedDuration = 0.0
        var previous: (position: Double, frames: Int)?
        var succeeded = false
        while !Task.isCancelled, clock.now < deadline {
            let observation: (Double, Int, Double?)? = lock.withLock {
                guard active === request.deck, seekGeneration == request.generation,
                      request.deck.driver.state != .error else { return nil }
                let driver = request.deck.driver
                // A just-created AudioPlayer reports seekable before it has an entry. Wait for
                // didStart and a parsed duration, including seeks during cold restoration.
                if !issued, request.deck.item.entryID != nil, driver.isSeekable {
                    if corrections == 0 {
                        issuedDuration = driver.duration
                        driver.resume()
                    }
                    driver.seek(to: target)
                    evaluatedOffset = false
                    issued = true
                }
                guard issued else { return (seconds, 0, nil) }
                return (driver.position, driver.renderedFrames, request.deck.pendingEnd)
            }
            guard let (position, frames, end) = observation else { break }
            // At EOF there cannot be two more render observations. The entry-specific natural
            // end event is authoritative, but only for a request at that entry's known end.
            if let end, issuedDuration > 0, seconds >= issuedDuration - 0.05, abs(end - seconds) < 1 {
                succeeded = true
                break
            }
            // A pending request returns exactly its target; an old frame counter paired with
            // that synthetic position must never unmute a failed or unprocessed seek.
            if position.isFinite, abs(position - target) > 0.000_001, frames > 0 {
                if let previous, frames > previous.frames, position > previous.position {
                    if firstObservedPosition == nil { firstObservedPosition = previous.position }
                    let error = seconds - previous.position
                    if abs(position - seconds) < 1, abs(error) < 1 {
                        succeeded = true
                        break
                    }
                    // A proportional byte seek in a VBR FLAC can miss by several seconds.
                    // Evaluate only the first advancing pair per attempt. Subsequent
                    // progress is playback time, not an offset to compensate over HTTP.
                    let adjusted = target + error
                    if !evaluatedOffset, request.canCorrectOffset, end == nil, corrections < 3,
                       issuedDuration.isFinite, seconds > 0, seconds < issuedDuration,
                       abs(error) >= 1, abs(position - seconds) >= 1,
                       adjusted > 0, adjusted < issuedDuration {
                        target = adjusted
                        corrections += 1
                        issued = false
                    }
                    evaluatedOffset = true
                }
                previous = issued ? (position, frames) : nil
            } else { previous = nil }
            do { try await Task.sleep(for: .milliseconds(15)) } catch { break }
        }
        return lock.withLock {
            guard active === request.deck, seekGeneration == request.generation else { return false }
            seeking = false
            let driver = request.deck.driver
            if (corrections > 0 || !succeeded), !Task.isCancelled {
                diagnostics?.record(.seekObservation(item: request.deck.item.token, target: seconds,
                    firstPosition: firstObservedPosition, position: driver.position,
                    corrections: corrections, confirmed: succeeded))
            }
            if succeeded && !Task.isCancelled {
                request.deck.lastPosition = request.deck.pendingEnd ?? finite(driver.position)
                if !shouldPlay { driver.pause() }
                driver.muted = false
                applyVolumes()
                health.reset()
                if let end = request.deck.pendingEnd {
                    if shouldPlay && !restoring {
                        request.deck.pendingEnd = nil
                        finish(request.deck, position: end)
                    }
                } else {
                    updateActiveOutput()
                    submitNativeQueueIfReady()
                }
                return true
            }
            // Preserve the prior position and silence on failure; PlayerService owns retry.
            driver.pause()
            if !Task.isCancelled && !restoring {
                storedDelegate?.audioEngineDidError(AudioEngineFailure(error: URLError(.timedOut)),
                                                   playbackToken: request.deck.item.token)
            }
            return false
        }
    }

    // AirPlay can ignore renderer mute even if a seek started on another route.
    private func stopSilentSeekOnAirPlay() {
        guard !shouldPlay, seeking, route == .airPlay,
              let active, active.driver.outputMode == .renderer else { return }
        invalidateSeek()
        active.driver.pause()
        active.driver.muted = false
    }

    private func invalidateSeek() {
        restorationTask?.cancel()
        restorationTask = nil
        seekGeneration &+= 1
        seeking = false
        restoring = false
    }

    private func makeItem(trackID: String, url: URL, headers: [String: String], gain: Float) -> Item {
        nextToken &+= 1
        return Item(token: .init(rawValue: nextToken), trackID: trackID, url: url, headers: headers, gain: gain)
    }

    private func makeDeck(_ item: Item, volume: Float, silent: Bool = false) -> Deck {
        let needsLocalMute = route == .airPlay && (silent || volume == 0)
        let mode: AudioPlayerOutputMode = needsLocalMute ? .remoteIO : preferredOutput
        let deck = Deck(driver: factory(mode), requestedOutput: mode, item: item)
        let id = deck.id
        deck.driver.volume = volume
        deck.driver.applyGain(dB: item.gain)
        deck.driver.onEvent = { [weak self] event in self?.receive(event, from: id) }
        return deck
    }

    private func dispose(_ deck: Deck) {
        deck.driver.onEvent = nil
        deck.driver.stop()
    }

    private func submitNativeQueueIfReady() {
        guard let active, active.item.entryID != nil, !seeking, !restoring,
              !active.ended, active.pendingEnd == nil,
              let preparation, preparation.overlap == 0, !preparation.queued else { return }
        // A silent restore or a mid-song route change may leave this item on RemoteIO.
        // Start the next one with the route's normal output.
        if active.requestedOutput != preferredOutput { return }
        // Renderer buffers through the EQ before the audible handoff.
        if active.driver.outputMode == .renderer && active.item.gain != preparation.item.gain { return }
        preparation.queued = true
        active.driver.queue(url: preparation.item.url, headers: preparation.item.headers)
    }

    private func reopenSilently(_ old: Deck, at position: Double) -> Deck {
        dispose(old)
        old.item.entryID = nil
        let replacement = makeDeck(old.item, volume: userVolume, silent: true)
        replacement.lastPosition = position
        replacement.driver.muted = true
        active = replacement
        replacement.driver.play(url: replacement.item.url, headers: replacement.item.headers)
        return replacement
    }

    private func discardPreparation(reloadNativeQueue: Bool) {
        guard let preparation else { return }
        self.preparation = nil
        if let deck = preparation.deck { dispose(deck) }
        active?.driver.volume = userVolume
        guard reloadNativeQueue, preparation.queued, let old = active, !old.ended else { return }

        // removeFromQueue only removes entries still in `upcoming`.
        // Recreate at the confirmed position to avoid playing a cancelled, already decoded song.
        // This can briefly buffer when editing an already-preloaded queue.
        restore(old, at: finite(old.driver.position))
    }

    private func restore(_ old: Deck, at position: Double) {
        invalidateSeek()
        restoring = true
        let replacement = reopenSilently(old, at: position)
        report(.buffering, deck: replacement)
        restorationTask = Task { [weak self, id = replacement.id] in
            guard let self else { return }
            let success = await self.seek(to: position, restoringDeck: id)
            self.lock.withLock {
                guard let replacement = self.active, replacement.id == id,
                      self.restoring, !Task.isCancelled else { return }
                self.restoring = false
                self.restorationTask = nil
                if success {
                    if let end = replacement.pendingEnd {
                        if self.shouldPlay {
                            replacement.pendingEnd = nil
                            self.finish(replacement, position: end)
                        }
                        return
                    }
                    self.updateActiveOutput()
                    guard self.active === replacement else { return }
                    self.submitNativeQueueIfReady()
                    if self.shouldPlay { self.startTimer() }
                    self.report(self.shouldPlay ? .playing : .paused, deck: replacement)
                } else {
                    self.storedDelegate?.audioEngineDidError(
                        AudioEngineFailure(error: URLError(.cannotDecodeContentData)),
                        playbackToken: replacement.item.token
                    )
                }
            }
        }
    }

    private func receive(_ event: StreamingDriverEvent, from deckID: UUID) {
        lock.withLock {
            guard let deck = active?.id == deckID ? active : preparation?.deck,
                  deck.id == deckID else { return }
            let isActive = deck === active
            switch event {
            case .started(let id):
                // A late-decoded next entry can start before the outgoing finish callback.
                // Keep the outgoing identity until its EOF is handled, including during Pause.
                if isActive, let preparation, preparation.queued,
                   deck.pendingEnd != nil || (deck.item.entryID != nil && deck.item.entryID != id) {
                    preparation.item.entryID = id
                    if !shouldPlay { deck.driver.pause() }
                    return
                }
                deck.item.entryID = id
                if isActive {
                    if !shouldPlay && !seeking && !restoring { deck.driver.pause() }
                    if shouldPlay && !seeking && !restoring { reportCurrentPlaybackState(deck) }
                    submitNativeQueueIfReady()
                }
            case .state(let state):
                guard isActive, !seeking, !restoring else { return }
                if !shouldPlay, state == .playing || state == .buffering {
                    deck.driver.pause()
                    return
                }
                // EOF is handled with its item-specific finish event, not a state callback.
                if state != .stopped && state != .error { report(state, deck: deck) }
            case .failed(let error):
                if isActive {
                    storedDelegate?.audioEngineDidError(error, playbackToken: deck.item.token)
                } else {
                    discardPreparation(reloadNativeQueue: false)
                }
            case .finished(let id, let natural, let position):
                guard natural, isActive, !deck.ended,
                      id == deck.item.entryID else { return }
                if seeking || restoring || !shouldPlay {
                    deck.pendingEnd = finite(position)
                    return
                }
                finish(deck, position: position)
            }
        }
    }

    private func finish(_ outgoing: Deck, position: Double) {
        let ended = outgoing.item.token
        outgoing.pendingEnd = nil
        outgoing.ended = true
        outgoing.lastPosition = finite(position)
        let promoted: AudioEnginePromotedPlayback?
        if shouldPlay, let preparation, preparation.queued || preparation.deck != nil {
            self.preparation = nil
            let incoming: Deck
            if let deck = preparation.deck {
                incoming = deck
                dispose(outgoing)
            } else {
                incoming = outgoing
                incoming.item = preparation.item
            }
            incoming.ended = false
            active = incoming
            incoming.driver.volume = userVolume
            incoming.driver.applyGain(dB: incoming.item.gain)
            let currentPosition = finite(incoming.driver.position)
            incoming.lastPosition = currentPosition
            metadataDuration = 0
            handoffToken = incoming.item.token
            promoted = AudioEnginePromotedPlayback(
                playbackToken: incoming.item.token, trackID: incoming.item.trackID,
                sourceURL: incoming.item.url, sourceHeaders: incoming.item.headers,
                startedAt: incoming.item.startedAt ?? Date(), position: currentPosition,
                audibleDuration: incoming.item.audibleDuration
            )
            // While paused at EOF the native reader already belongs to this successor.
            updateActiveOutput()
        } else {
            promoted = nil
        }
        storedDelegate?.audioEngineDidReachEndOfTrack(.init(
            endedPlaybackToken: ended, endedPosition: finite(position), promotedPlayback: promoted
        ))
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "minidisc.audiostreaming.monitor"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(30), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        lock.withLock {
            guard let active else { return }
            if !seeking && !restoring && !active.ended {
                active.lastPosition = finite(active.driver.position)
            }
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastDiagnosticTime >= 1 {
                lastDiagnosticTime = now
                diagnostics?.record(.streamingEngineSnapshot(.init(
                    token: active.item.token, state: active.driver.state,
                    position: active.lastPosition, duration: duration,
                    renderedFrames: active.driver.renderedFrames, intended: shouldPlay,
                    seeking: seeking || restoring, queued: preparation?.queued == true,
                    overlapping: preparation?.deck != nil, route: route, outputMode: active.driver.outputMode
                )))
                if let (finding, elapsed) = health.observe(token: active.item.token,
                    position: active.lastPosition, intended: shouldPlay && !seeking && !restoring,
                    waitingAtBoundary: active.ended, at: now) {
                    diagnostics?.record(.health(active.item.token, finding, seconds: elapsed))
                }
            }
            guard shouldPlay, !seeking, !restoring, !active.ended,
                  let preparation, preparation.overlap > 0, route != .airPlay else { return }
            let remaining = duration - active.lastPosition
            guard duration > 2 * preparation.overlap, remaining > 0 else { return }
            if preparation.deck == nil, remaining <= preparation.overlap {
                let incoming = makeDeck(preparation.item, volume: 0)
                preparation.deck = incoming
                incoming.driver.play(url: incoming.item.url, headers: incoming.item.headers)
            }
            guard let incoming = preparation.deck else { return }
            let position = finite(incoming.driver.position)
            guard incoming.driver.state == .playing, position > preparation.lastIncomingPosition else {
                active.driver.volume = userVolume
                incoming.driver.volume = 0
                return
            }
            if preparation.rampDuration == nil {
                preparation.rampDuration = min(preparation.overlap, remaining)
                incoming.item.startedAt = Date()
            }
            let delta = position - preparation.lastIncomingPosition
            if delta < 1 { incoming.item.audibleDuration += delta }
            preparation.lastIncomingPosition = position
            applyVolumes()
        }
    }

    private func applyVolumes() {
        guard let active else { return }
        guard let preparation, let incoming = preparation.deck,
              let rampDuration = preparation.rampDuration, rampDuration > 0 else {
            active.driver.volume = userVolume
            return
        }
        let fraction = min(1, max(0, incoming.item.audibleDuration / rampDuration))
        active.driver.volume = userVolume * Float(cos(fraction * .pi / 2))
        incoming.driver.volume = userVolume * Float(sin(fraction * .pi / 2))
    }

    private func reportCurrentPlaybackState(_ deck: Deck) {
        report(deck.driver.state == .playing ? .playing : .buffering, deck: deck)
    }

    private func report(_ state: AudioEngineState, deck: Deck) {
        storedDelegate?.audioEngineDidChangeState(state, playbackToken: deck.item.token)
    }

    private func finite(_ value: Double) -> Double { value.isFinite ? max(0, value) : 0 }
}
