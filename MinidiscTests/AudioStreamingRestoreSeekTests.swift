import AudioStreaming
import AVFoundation
import Foundation
import Network
import Testing
@testable import Minidisc

@Suite("AudioStreaming restore and manual seeks", .serialized)
@MainActor
struct AudioStreamingRestoreSeekTests {
    @Test(arguments: [true, false], [AudioPlaybackRoute.standard, .bluetoothA2DP])
    func cachedFileSeeksOnFirstPlayingEvent(overshoot: Bool, route: AudioPlaybackRoute) async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).flac")
        defer { try? FileManager.default.removeItem(at: url) }
        try writeVariableBitRateFLAC(to: url, overshoot: overshoot)
        try await verifySeek(url: url, target: 124.92, route: route)
    }

    @Test(arguments: [AudioPlaybackRoute.standard, .bluetoothA2DP])
    func streamedFLACCorrectsManualSeek(route: AudioPlaybackRoute) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).flac")
        defer { try? FileManager.default.removeItem(at: file) }
        try writeVariableBitRateFLAC(to: file, overshoot: true)
        let server = try LoopbackFLACServer(data: Data(contentsOf: file))
        defer { server.stop() }
        let url = try await server.start()
        try await verifySeek(url: url, target: 103.61, route: route)
        // Exclude the zero-offset probe and require a different byte range for the correction.
        #expect(Set(server.seekOffsets).count >= 2)
    }

    private func verifySeek(url: URL, target: Double, route: AudioPlaybackRoute) async throws {
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)
        try AVAudioSession.sharedInstance().setActive(true)
        let driver = AudioStreamingDriver(outputMode: .remoteIO)
        let diagnostics = PlaybackDiagnostics()
        let engine = AudioStreamingEngine(diagnostics: diagnostics, driverFactory: { mode in
            #expect(mode == .remoteIO)
            return driver
        })
        let observer = StreamingEngineObserver()
        engine.delegate = observer
        engine.volume = 0
        engine.setPlaybackRoute(route)
        defer { engine.stop() }

        let token = engine.play(trackID: url.isFileURL ? "cached" : "stream", url: url, headers: [:])
        engine.setTrackDuration(229)
        let deadline = ContinuousClock.now + .seconds(8)
        if url.isFileURL {
            // Restore on the first playing callback, without waiting for progress or seekability.
            while !observer.states.contains(where: { $0.0 == .playing && $0.1 == token }) {
                guard ContinuousClock.now < deadline, observer.errors.isEmpty else {
                    Issue.record("Playback did not start: \(observer.states), errors: \(observer.errors)")
                    return
                }
                await Task.yield()
            }
        } else {
            // A manual seek starts while the original HTTP response is already playing.
            while engine.progress < 0.2, ContinuousClock.now < deadline, observer.errors.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(engine.progress >= 0.2 && engine.isSeekable)
        }
        let succeeded = await engine.seek(to: target)
        try #require(succeeded, "\(driver.outputMode) position \(driver.position), frames \(driver.renderedFrames)")
        let position = engine.progress
        let frames = driver.renderedFrames
        #expect(driver.outputMode == .remoteIO)
        if route == .bluetoothA2DP {
            #expect(diagnostics.preview().output == "RemoteIO · Bluetooth")
        }
        #expect(!driver.muted)
        #expect(abs(position - target) < 1)
        let resumeDeadline = ContinuousClock.now + .seconds(3)
        while engine.progress < position + 0.1, ContinuousClock.now < resumeDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(engine.progress >= position + 0.1)
        #expect(driver.renderedFrames > frames)
        #expect(observer.errors.isEmpty)
        #expect(diagnostics.preview().issues.isEmpty)
        let report = diagnostics.makeReport(context: .init(
            appVersion: "test", appBuild: "0", operatingSystem: "test", playbackStatus: .playing,
            isPlaybackAvailable: true, networkPath: nil, connectionVersion: nil
        ))
        if route == .bluetoothA2DP {
            #expect(report.contains("route=bluetoothA2DP output=remoteIO"))
            #expect(!report.contains("[RENDERER]"))
            #expect(!report.contains(url.absoluteString))
        }
        let observation = report.split(separator: "\n").first(where: { $0.contains("seek-observation") })
        if !url.isFileURL { try #require(observation != nil) }
        if let observation {
            #expect(observation.contains("confirmed=true"))
            #expect(!observation.contains("first-rendered=unknown"))
            #expect(!observation.contains("corrections=0"))
        }
    }

    // Reversing which half compresses better makes a proportional byte seek
    // land on opposite sides of the requested time.
    private func writeVariableBitRateFLAC(to url: URL, overshoot: Bool) throws {
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatFLAC,
            AVSampleRateKey: 44_100.0,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitDepthHintKey: 16
        ])
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100))
        buffer.frameLength = buffer.frameCapacity
        let channels = try #require(buffer.floatChannelData)
        var seed: UInt32 = 1
        let levels: [Float] = overshoot ? [0.025, 0.1] : [0.1, 0.025]
        for (seconds, noise) in zip([100, 129], levels) {
            for frame in 0..<Int(buffer.frameLength) {
                let tone = 0.25 * sin(2 * Float.pi * 440 * Float(frame) / 44_100)
                for channel in 0..<2 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    channels[channel][frame] = tone + noise * (2 * Float(seed) / Float(UInt32.max) - 1)
                }
            }
            for _ in 0..<seconds { try file.write(from: buffer) }
        }
    }
}

/// Serves only this test's FLAC on loopback. All connection and offset mutations use the listener queue.
private nonisolated final class LoopbackFLACServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "MinidiscTests.FLAC")
    private let data: Data
    private var connections: [NWConnection] = []
    private var offsets: [Int] = []
    var seekOffsets: [Int] { queue.sync { offsets } }

    init(data: Data) throws {
        self.data = data
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> URL {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            self.connections.append(connection)
            connection.start(queue: self.queue)
            self.receive(connection, request: Data())
        }
        listener.start(queue: queue)
        let deadline = ContinuousClock.now + .seconds(3)
        while (listener.port?.rawValue ?? 0) == 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let port = try #require(listener.port)
        try #require(port.rawValue != 0)
        return try #require(URL(string: "http://127.0.0.1:\(port.rawValue)/rest/stream.view?format=raw"))
    }

    func stop() {
        queue.sync {
            listener.cancel()
            connections.forEach { $0.cancel() }
        }
    }

    private func receive(_ connection: NWConnection, request: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, let data, error == nil else { connection.cancel(); return }
            let bytes = request + data
            let header = String(decoding: bytes, as: UTF8.self).lowercased()
            guard header.contains("\r\n\r\n") else {
                if done || bytes.count >= 16_384 { connection.cancel() }
                else { self.receive(connection, request: bytes) }
                return
            }
            self.respond(to: connection, header: header)
        }
    }

    private func respond(to connection: NWConnection, header: String) {
        let prefix = "range: bytes="
        let range = header.components(separatedBy: "\r\n").first { $0.hasPrefix(prefix) }
        let bounds = range?.dropFirst(prefix.count).split(separator: "-", omittingEmptySubsequences: false)
        let start = bounds.flatMap { Int($0[0]) } ?? 0
        let end = bounds.flatMap { $0.count == 2 ? Int($0[1]) : nil } ?? data.count - 1
        guard start >= 0, start <= end, end < data.count else { connection.cancel(); return }
        if start > 0 { offsets.append(start) }
        let status = range == nil ? "200 OK" : "206 Partial Content"
        var response = "HTTP/1.1 \(status)\r\nContent-Type: audio/flac\r\nAccept-Ranges: bytes\r\n"
        if range != nil { response += "Content-Range: bytes \(start)-\(end)/\(data.count)\r\n" }
        response += "Content-Length: \(end - start + 1)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8) + data[start...end],
                        completion: .contentProcessed { _ in connection.cancel() })
    }
}
