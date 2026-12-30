import Foundation
import NIOCore
import NIOPosix
import Testing
import YapEngine
@testable import YapServer

private struct StreamEventEnvelope: Decodable {
    let type: String
    let text: String?
    let words: [Word]?
    let open: [Word]?
    let tail: [Word]?
    let at: Float?
    let p: Float?
    let message: String?
}

private struct RawUpgradeResponse: Sendable {
    let statusCode: Int
    let headers: [(String, String)]
    let body: Data
}

private actor WebSocketTestFixtures {
    static let shared = WebSocketTestFixtures()

    private var cachedModels: YapModels?
    private var cachedPCM: [Float]?
    private let fixtureDirectory: URL

    init() {
        self.fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-ws-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    }

    func models() async throws -> YapModels {
        if let cachedModels {
            return cachedModels
        }
        let manager = ModelManager()
        let paths = try manager.resolveModels()
        let loaded = try YapModels(paths: paths)
        cachedModels = loaded
        return loaded
    }

    func speechPCM() throws -> [Float] {
        if let cachedPCM {
            return cachedPCM
        }
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        let aiffURL = fixtureDirectory.appendingPathComponent("sample.aiff")
        if !FileManager.default.fileExists(atPath: aiffURL.path) {
            try Self.runProcess(
                executable: "/usr/bin/say",
                arguments: ["-o", aiffURL.path, "Hello world, testing live WebSocket dictation."]
            )
        }
        let wavURL = fixtureDirectory.appendingPathComponent("sample-16k.wav")
        try Self.runProcess(
            executable: "/usr/bin/afconvert",
            arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiffURL.path, wavURL.path]
        )
        let wavData = try Data(contentsOf: wavURL)
        let pcm = try AudioConverter.decodeWAVTo16kMonoFloat(wavData)
        cachedPCM = pcm
        return pcm
    }

    private static func runProcess(executable: String, arguments: [String]) throws {
        let stderrPipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardError = stderrPipe
        try process.run()
        let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let errText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw YapEngineError.invalidAudioFormat("\(executable) exited with \(process.terminationStatus): \(errText)")
        }
    }
}

private func encodePCMFloat32LE(_ samples: [Float]) -> Data {
    var data = Data(capacity: samples.count * 4)
    for sample in samples {
        var bits = sample.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }
    return data
}

private func encodePCMS16LE(_ samples: [Float]) -> Data {
    var data = Data(capacity: samples.count * 2)
    for sample in samples {
        let clamped = max(-1.0, min(1.0, sample))
        let intSample = Int16((clamped * 32_767.0).rounded())
        var le = intSample.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
    return data
}

private final class RawByteCollector: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private let lock = NSLock()
    private var bytes = Data()
    private let inactivePromise: EventLoopPromise<Data>
    private var headerWaiter: (delimiter: Data, promise: EventLoopPromise<Data>)?

    init(inactivePromise: EventLoopPromise<Data>) {
        self.inactivePromise = inactivePromise
    }

    func waitForHeaderEnd(on eventLoop: EventLoop, timeoutSeconds: Int64 = 5) -> EventLoopFuture<Data> {
        let delimiter = Data("\r\n\r\n".utf8)
        return lock.withLock {
            if let range = bytes.range(of: delimiter) {
                return eventLoop.makeSucceededFuture(Data(bytes[..<range.upperBound]))
            }
            let promise = eventLoop.makePromise(of: Data.self)
            headerWaiter = (delimiter, promise)
            let timeoutTask = eventLoop.scheduleTask(in: .seconds(timeoutSeconds)) { [weak self] in
                let pending = self?.lock.withLock {
                    let waiter = self?.headerWaiter
                    self?.headerWaiter = nil
                    return waiter?.promise
                }
                pending?.fail(YapEngineError.transcriptionFailed("Timed out waiting for HTTP headers"))
            }
            promise.futureResult.whenComplete { _ in timeoutTask.cancel() }
            return promise.futureResult
        }
    }

    func waitForInactive(on eventLoop: EventLoop, timeoutSeconds: Int64 = 5) -> EventLoopFuture<Data> {
        let timeoutTask = eventLoop.scheduleTask(in: .seconds(timeoutSeconds)) { [inactivePromise] in
            inactivePromise.fail(YapEngineError.transcriptionFailed("Timed out waiting for connection close"))
        }
        inactivePromise.futureResult.whenComplete { _ in timeoutTask.cancel() }
        return inactivePromise.futureResult
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        guard let chunk = buffer.readBytes(length: buffer.readableBytes) else { return }
        let fulfilled: (EventLoopPromise<Data>, Data)? = lock.withLock {
            bytes.append(contentsOf: chunk)
            if let waiter = headerWaiter, let range = bytes.range(of: waiter.delimiter) {
                headerWaiter = nil
                return (waiter.promise, Data(bytes[..<range.upperBound]))
            }
            return nil
        }
        fulfilled?.0.succeed(fulfilled!.1)
    }

    func channelInactive(context: ChannelHandlerContext) {
        let (pending, snapshot) = lock.withLock {
            let waiter = headerWaiter
            headerWaiter = nil
            return (waiter?.promise, bytes)
        }
        pending?.fail(YapEngineError.transcriptionFailed("Connection closed before HTTP headers finished"))
        inactivePromise.succeed(snapshot)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        let pending = lock.withLock {
            let waiter = headerWaiter
            headerWaiter = nil
            return waiter?.promise
        }
        pending?.fail(error)
        inactivePromise.fail(error)
        context.close(promise: nil)
    }
}

private func sendRawWebSocketUpgrade(
    port: Int,
    pathAndQuery: String,
    origin: String? = nil,
    host: String? = nil
) async throws -> RawUpgradeResponse {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    do {
        let promise = group.next().makePromise(of: Data.self)
        let collector = RawByteCollector(inactivePromise: promise)
        let bootstrap = ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.pipeline.addHandler(collector)
            }

        let channel = try await bootstrap.connect(host: "127.0.0.1", port: port).get()
        var lines = [
            "GET \(pathAndQuery) HTTP/1.1",
            "Host: \(host ?? "127.0.0.1:\(port)")",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
            "Sec-WebSocket-Version: 13",
        ]
        if let origin {
            lines.append("Origin: \(origin)")
        }
        let rawRequest = Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
        var buffer = channel.allocator.buffer(capacity: rawRequest.count)
        buffer.writeBytes(rawRequest)
        try await channel.writeAndFlush(buffer).get()

        let headerData = try await collector.waitForHeaderEnd(on: channel.eventLoop).get()
        let parsedHeader = try parseRawUpgradeResponse(headerData)
        if parsedHeader.statusCode == 101 {
            try? await channel.close().get()
            try? await group.shutdownGracefully()
            return parsedHeader
        }
        let responseData = try await collector.waitForInactive(on: channel.eventLoop).get()
        try? await channel.close().get()
        try? await group.shutdownGracefully()
        return try parseRawUpgradeResponse(responseData)
    } catch {
        try? await group.shutdownGracefully()
        throw error
    }
}

private func parseRawUpgradeResponse(_ data: Data) throws -> RawUpgradeResponse {
    let separator = Data("\r\n\r\n".utf8)
    guard let range = data.range(of: separator) else {
        throw YapEngineError.transcriptionFailed("Malformed HTTP response: \(String(decoding: data, as: UTF8.self))")
    }
    let headerText = String(decoding: data[..<range.lowerBound], as: UTF8.self)
    let body = Data(data[range.upperBound...])
    let lines = headerText.components(separatedBy: "\r\n")
    guard let statusLine = lines.first else {
        throw YapEngineError.transcriptionFailed("Missing HTTP status line")
    }
    let parts = statusLine.split(separator: " ", maxSplits: 2)
    guard parts.count >= 2, let code = Int(parts[1]) else {
        throw YapEngineError.transcriptionFailed("Invalid HTTP status line: \(statusLine)")
    }
    var headers = [(String, String)]()
    for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
        let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        headers.append((name, value))
    }
    return RawUpgradeResponse(statusCode: code, headers: headers, body: body)
}

private func encodeMaskedClientFrame(fin: Bool, opcode: UInt8, payload: Data, maskKey: [UInt8] = [0x12, 0x34, 0x56, 0x78]) -> Data {
    var frame = Data()
    frame.append((fin ? 0x80 : 0x00) | (opcode & 0x0F))

    let count = payload.count
    if count < 126 {
        frame.append(0x80 | UInt8(count))
    } else if count <= Int(UInt16.max) {
        frame.append(0x80 | 126)
        var length = UInt16(count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    } else {
        frame.append(0x80 | 127)
        var length = UInt64(count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
    }

    frame.append(contentsOf: maskKey)
    for (index, byte) in payload.enumerated() {
        frame.append(byte ^ maskKey[index % 4])
    }
    return frame
}

private func parseServerFrames(from raw: Data) -> [(opcode: UInt8, payload: Data)] {
    var frames: [(opcode: UInt8, payload: Data)] = []
    var offset = 0
    let bytes = Array(raw)
    while offset + 2 <= bytes.count {
        let opcode = bytes[offset] & 0x0F
        let masked = (bytes[offset + 1] & 0x80) != 0
        var length = Int(bytes[offset + 1] & 0x7F)
        offset += 2
        if length == 126 {
            guard offset + 2 <= bytes.count else { break }
            length = (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
            offset += 2
        } else if length == 127 {
            guard offset + 8 <= bytes.count else { break }
            var extended: UInt64 = 0
            for idx in 0..<8 {
                extended = (extended << 8) | UInt64(bytes[offset + idx])
            }
            guard extended <= UInt64(Int.max) else { break }
            length = Int(extended)
            offset += 8
        }
        var mask: [UInt8]? = nil
        if masked {
            guard offset + 4 <= bytes.count else { break }
            mask = Array(bytes[offset..<(offset + 4)])
            offset += 4
        }
        guard offset + length <= bytes.count else { break }
        var payload = Array(bytes[offset..<(offset + length)])
        if let mask {
            for idx in 0..<payload.count {
                payload[idx] ^= mask[idx % 4]
            }
        }
        frames.append((opcode, Data(payload)))
        offset += length
    }
    return frames
}

private func openRawWebSocketAndSend(
    port: Int,
    pathAndQuery: String,
    rawFrames: [Data]
) async throws -> (upgrade: RawUpgradeResponse, frames: [(opcode: UInt8, payload: Data)]) {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    do {
        let inactivePromise = group.next().makePromise(of: Data.self)
        let collector = RawByteCollector(inactivePromise: inactivePromise)
        let bootstrap = ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.pipeline.addHandler(collector)
            }

        let channel = try await bootstrap.connect(host: "127.0.0.1", port: port).get()
        let request = Data([
            "GET \(pathAndQuery) HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
            "Sec-WebSocket-Version: 13",
        ].joined(separator: "\r\n").utf8) + Data("\r\n\r\n".utf8)
        var reqBuffer = channel.allocator.buffer(capacity: request.count)
        reqBuffer.writeBytes(request)
        try await channel.writeAndFlush(reqBuffer).get()

        let headerBytes = try await collector.waitForHeaderEnd(on: channel.eventLoop).get()
        let upgrade = try parseRawUpgradeResponse(headerBytes)
        guard upgrade.statusCode == 101 else {
            try? await channel.close().get()
            try? await group.shutdownGracefully()
            return (upgrade, [])
        }

        for frame in rawFrames {
            var frameBuffer = channel.allocator.buffer(capacity: frame.count)
            frameBuffer.writeBytes(frame)
            try await channel.writeAndFlush(frameBuffer).get()
        }

        let allBytes = try await collector.waitForInactive(on: channel.eventLoop, timeoutSeconds: 15).get()
        try? await channel.close().get()
        try? await group.shutdownGracefully()

        let bodyStart = headerBytes.count
        let streamData = allBytes.count >= bodyStart ? allBytes.subdata(in: bodyStart..<allBytes.count) : Data()
        return (upgrade, parseServerFrames(from: streamData))
    } catch {
        try? await group.shutdownGracefully()
        throw error
    }
}

private func decodeEnvelope(_ message: URLSessionWebSocketTask.Message) throws -> StreamEventEnvelope {
    switch message {
    case .string(let text):
        return try JSONDecoder().decode(StreamEventEnvelope.self, from: Data(text.utf8))
    case .data(let data):
        return try JSONDecoder().decode(StreamEventEnvelope.self, from: data)
    @unknown default:
        throw YapEngineError.transcriptionFailed("Unexpected WebSocket message case")
    }
}

private func waitUntil(timeoutSeconds: Double = 2.0, condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if condition() {
            return true
        }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

private func receiveAllEnvelopes(from task: URLSessionWebSocketTask) async -> (events: [StreamEventEnvelope], closeError: Error?) {
    var events: [StreamEventEnvelope] = []
    while true {
        do {
            let message = try await task.receive()
            let envelope = try decodeEnvelope(message)
            events.append(envelope)
            if envelope.type == "done" || envelope.type == "error" {
                return (events, nil)
            }
        } catch {
            return (events, error)
        }
    }
}

private final class OpenTracker: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: DispatchWorkItem?

    func waitForOpen(timeoutSeconds: Double = 5.0) async throws {
        try await withCheckedThrowingContinuation { cont in
            let workItem = DispatchWorkItem { [weak self] in
                self?.finish(with: .failure(YapEngineError.transcriptionFailed("Timed out waiting for WebSocket open")))
            }
            lock.withLock {
                continuation = cont
                timeoutTask = workItem
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds, execute: workItem)
        }
    }

    private func finish(with result: Result<Void, Error>) {
        let (cont, workItem) = lock.withLock {
            let current = continuation
            let task = timeoutTask
            continuation = nil
            timeoutTask = nil
            return (current, task)
        }
        workItem?.cancel()
        switch result {
        case .success:
            cont?.resume()
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        finish(with: .success(()))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        finish(with: .failure(error))
    }
}

private func openConnectedWebSocket(url: URL) async throws -> (session: URLSession, task: URLSessionWebSocketTask) {
    let tracker = OpenTracker()
    let session = URLSession(configuration: .ephemeral, delegate: tracker, delegateQueue: nil)
    let task = session.webSocketTask(with: url)
    task.resume()
    try await tracker.waitForOpen()
    return (session, task)
}

@Suite(.serialized)
struct WebSocketStreamTests {
    @Test
    func testStreamRealSpeechAudioReceivesEventsAndDoneFrame() async throws {
        let models = try await WebSocketTestFixtures.shared.models()
        let pcm = try await WebSocketTestFixtures.shared.speechPCM()
        let rawAudio = encodePCMFloat32LE(pcm)

        let server = YapServer(models: models, port: 0)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let url = URL(string: "ws://127.0.0.1:\(port)/v1/stream?lang=en&format=pcm_f32le")!
        let (session, task) = try await openConnectedWebSocket(url: url)
        defer { session.invalidateAndCancel() }

        try await task.send(.string(#"{"type":"context","title":"Dictation","description":"WebSocket live stream","score":1.0}"#))

        let receiverTask = Task {
            await receiveAllEnvelopes(from: task)
        }

        let chunkSize = 3200
        var offset = 0
        while offset < rawAudio.count {
            let end = min(offset + chunkSize, rawAudio.count)
            try await task.send(.data(rawAudio.subdata(in: offset..<end)))
            offset = end
        }
        try await task.send(.string(#"{"type":"finish"}"#))

        let outcome = await receiverTask.value
        #expect(outcome.closeError == nil)

        let events = outcome.events
        let hasPartialOrCommit = events.contains { $0.type == "partial" || $0.type == "commit" }
        #expect(hasPartialOrCommit)

        let done = try #require(events.last)
        #expect(done.type == "done")
        let lowerText = (done.text ?? "").lowercased()
        #expect(lowerText.contains("hello"))
        #expect(lowerText.contains("world"))
        #expect(!(done.words ?? []).isEmpty)

        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })
        await server.stop()
    }

    @Test
    func testStreamRejectsOriginHeader() async throws {
        let models = try await WebSocketTestFixtures.shared.models()
        let server = YapServer(models: models, port: 0)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let response = try await sendRawWebSocketUpgrade(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&format=pcm_f32le",
            origin: "https://evil.example"
        )
        #expect(response.statusCode == 403)
        #expect(server.sessionLimiter.activeCount == 0)

        let badLangResponse = try await sendRawWebSocketUpgrade(
            port: port,
            pathAndQuery: "/v1/stream?lang=xx&format=pcm_f32le"
        )
        #expect(badLangResponse.statusCode == 400)
        #expect(server.sessionLimiter.activeCount == 0)

        let badFormatResponse = try await sendRawWebSocketUpgrade(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&format=mp3"
        )
        #expect(badFormatResponse.statusCode == 400)
        #expect(server.sessionLimiter.activeCount == 0)

        let badBeamResponse = try await sendRawWebSocketUpgrade(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&beam=0"
        )
        #expect(badBeamResponse.statusCode == 400)
        #expect(server.sessionLimiter.activeCount == 0)

        await server.stop()
    }

    @Test
    func testStreamOddBytePCMFrameReturnsErrorAndClosesCleanly() async throws {
        let models = try await WebSocketTestFixtures.shared.models()
        let server = YapServer(models: models, port: 0)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        // 3-byte frame on pcm_f32le
        let urlF32 = URL(string: "ws://127.0.0.1:\(port)/v1/stream?lang=en&format=pcm_f32le")!
        let (sessionF32, taskF32) = try await openConnectedWebSocket(url: urlF32)
        defer { sessionF32.invalidateAndCancel() }

        try await taskF32.send(.data(Data([0x01, 0x02, 0x03])))
        let firstF32 = try decodeEnvelope(try await taskF32.receive())
        #expect(firstF32.type == "error")
        #expect(!(firstF32.message ?? "").isEmpty)
        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })

        // 1-byte frame on pcm_s16le
        let urlS16 = URL(string: "ws://127.0.0.1:\(port)/v1/stream?lang=en&format=pcm_s16le")!
        let (sessionS16, taskS16) = try await openConnectedWebSocket(url: urlS16)
        defer { sessionS16.invalidateAndCancel() }

        try await taskS16.send(.data(Data([0x01])))
        let firstS16 = try decodeEnvelope(try await taskS16.receive())
        #expect(firstS16.type == "error")
        #expect(!(firstS16.message ?? "").isEmpty)
        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })

        // Invalid JSON control frame
        let (sessionBadJSON, taskBadJSON) = try await openConnectedWebSocket(url: urlF32)
        defer { sessionBadJSON.invalidateAndCancel() }

        try await taskBadJSON.send(.string("{not valid json"))
        let firstBadJSON = try decodeEnvelope(try await taskBadJSON.receive())
        #expect(firstBadJSON.type == "error")
        #expect(!(firstBadJSON.message ?? "").isEmpty)
        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })

        // Fragmented pcm_s16le binary frame + finish reassembly
        let pcm = try await WebSocketTestFixtures.shared.speechPCM()
        let rawS16 = encodePCMS16LE(pcm)
        let midpoint = (rawS16.count / 2)
        let frag1 = encodeMaskedClientFrame(fin: false, opcode: 0x02, payload: rawS16.subdata(in: 0..<midpoint))
        let frag2 = encodeMaskedClientFrame(fin: true, opcode: 0x00, payload: rawS16.subdata(in: midpoint..<rawS16.count))
        let finishFrame = encodeMaskedClientFrame(fin: true, opcode: 0x01, payload: Data(#"{"type":"finish"}"#.utf8))
        let fragResult = try await openRawWebSocketAndSend(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&format=pcm_s16le",
            rawFrames: [frag1, frag2, finishFrame]
        )
        #expect(fragResult.upgrade.statusCode == 101)
        let fragEvents = try fragResult.frames
            .filter { $0.opcode == 0x01 }
            .map { try JSONDecoder().decode(StreamEventEnvelope.self, from: $0.payload) }
        let fragDone = try #require(fragEvents.last)
        #expect(fragDone.type == "done")
        #expect((fragDone.text ?? "").lowercased().contains("hello"))
        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })

        // Oversized fragmented frame (> 4 MiB) -> error JSON + clean close
        let oversizedChunk = Data(repeating: 0, count: 2 * 1024 * 1024 + 512)
        let big1 = encodeMaskedClientFrame(fin: false, opcode: 0x02, payload: oversizedChunk)
        let big2 = encodeMaskedClientFrame(fin: true, opcode: 0x00, payload: oversizedChunk)
        let bigResult = try await openRawWebSocketAndSend(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&format=pcm_f32le",
            rawFrames: [big1, big2]
        )
        #expect(bigResult.upgrade.statusCode == 101)
        let bigEvents = try bigResult.frames
            .filter { $0.opcode == 0x01 }
            .map { try JSONDecoder().decode(StreamEventEnvelope.self, from: $0.payload) }
        let bigError = try #require(bigEvents.first)
        #expect(bigError.type == "error")
        #expect(!(bigError.message ?? "").isEmpty)
        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })

        await server.stop()
    }

    @Test
    func testConcurrencyCapAndAbruptDisconnectReleasesSlot() async throws {
        let models = try await WebSocketTestFixtures.shared.models()
        let server = YapServer(models: models, port: 0, maxConcurrentSessions: 2)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let url = URL(string: "ws://127.0.0.1:\(port)/v1/stream?lang=en&format=pcm_f32le")!
        let (session1, task1) = try await openConnectedWebSocket(url: url)
        let (session2, task2) = try await openConnectedWebSocket(url: url)
        defer {
            session1.invalidateAndCancel()
            session2.invalidateAndCancel()
        }

        #expect(server.sessionLimiter.activeCount == 2)

        let rejected = try await sendRawWebSocketUpgrade(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&format=pcm_f32le"
        )
        #expect(rejected.statusCode == 429)
        #expect(server.sessionLimiter.activeCount == 2)

        // Abruptly disconnect client 1 without sending finish
        task1.cancel(with: .abnormalClosure, reason: nil)
        session1.invalidateAndCancel()

        #expect(await waitUntil { server.sessionLimiter.activeCount == 1 })

        let (session3, task3) = try await openConnectedWebSocket(url: url)
        defer { session3.invalidateAndCancel() }
        #expect(server.sessionLimiter.activeCount == 2)

        task2.cancel(with: .normalClosure, reason: nil)
        task3.cancel(with: .normalClosure, reason: nil)
        session2.invalidateAndCancel()
        session3.invalidateAndCancel()

        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })
        await server.stop()
    }

    @Test
    func testDisconnectMidPushHoldsSlotUntilInferenceCompletes() async throws {
        let models = try await WebSocketTestFixtures.shared.models()
        let pcm = try await WebSocketTestFixtures.shared.speechPCM()
        let singleChunk = encodePCMFloat32LE(pcm)
        let repeatCount = 4
        var largeSpeech = Data(capacity: singleChunk.count * repeatCount)
        for _ in 0..<repeatCount {
            largeSpeech.append(singleChunk)
        }

        let server = YapServer(models: models, port: 0, maxConcurrentSessions: 1)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let url = URL(string: "ws://127.0.0.1:\(port)/v1/stream?lang=en&format=pcm_f32le")!
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let inactivePromise = group.next().makePromise(of: Data.self)
        let collector = RawByteCollector(inactivePromise: inactivePromise)
        let channel = try await ClientBootstrap(group: group)
            .channelInitializer { ch in ch.pipeline.addHandler(collector) }
            .connect(host: "127.0.0.1", port: port)
            .get()
        defer { Task { try? await group.shutdownGracefully() } }

        let upgradeReq = Data([
            "GET /v1/stream?lang=en&format=pcm_f32le HTTP/1.1",
            "Host: 127.0.0.1:\(port)",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==",
            "Sec-WebSocket-Version: 13",
        ].joined(separator: "\r\n").utf8) + Data("\r\n\r\n".utf8)
        var reqBuf = channel.allocator.buffer(capacity: upgradeReq.count)
        reqBuf.writeBytes(upgradeReq)
        try await channel.writeAndFlush(reqBuf).get()

        let headerBytes = try await collector.waitForHeaderEnd(on: channel.eventLoop).get()
        let upgrade = try parseRawUpgradeResponse(headerBytes)
        #expect(upgrade.statusCode == 101)
        #expect(server.sessionLimiter.activeCount == 1)

        let audioFrame = encodeMaskedClientFrame(fin: true, opcode: 0x02, payload: largeSpeech)
        var frameBuf = channel.allocator.buffer(capacity: audioFrame.count)
        frameBuf.writeBytes(audioFrame)
        try await channel.writeAndFlush(frameBuf).get()

        try await Task.sleep(for: .milliseconds(150))
        try await channel.close().get()

        try await Task.sleep(for: .milliseconds(50))
        let probe = try await sendRawWebSocketUpgrade(
            port: port,
            pathAndQuery: "/v1/stream?lang=en&format=pcm_f32le"
        )
        #expect(probe.statusCode == 429)
        #expect(server.sessionLimiter.activeCount == 1)

        #expect(await waitUntil(timeoutSeconds: 10.0) { server.sessionLimiter.activeCount == 0 })

        let (session2, task2) = try await openConnectedWebSocket(url: url)
        defer { session2.invalidateAndCancel() }
        #expect(server.sessionLimiter.activeCount == 1)
        task2.cancel(with: .normalClosure, reason: nil)
        session2.invalidateAndCancel()
        #expect(await waitUntil { server.sessionLimiter.activeCount == 0 })

        await server.stop()
    }
}
