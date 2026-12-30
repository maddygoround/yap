import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import Testing
import YapEngine
import YapServer

private struct HealthPayload: Decodable {
    let status: String
    let modelLoaded: Bool
    let languages: [String]
    let tinyasrVersion: UInt32

    private enum CodingKeys: String, CodingKey {
        case status
        case modelLoaded = "model_loaded"
        case languages
        case tinyasrVersion = "tinyasr_version"
    }
}

private struct ModelsPayload: Decodable {
    let languages: [String]
    let chunkMs: UInt32
    let hasParagraphModel: Bool
    let tinyasrVersion: UInt32

    private enum CodingKeys: String, CodingKey {
        case languages
        case chunkMs = "chunk_ms"
        case hasParagraphModel = "has_paragraph_model"
        case tinyasrVersion = "tinyasr_version"
    }
}

private struct ErrorPayload: Decodable {
    let error: String
}

private struct RawHTTPResponse: Sendable {
    let statusCode: Int
    let headers: [(String, String)]
    let body: Data

    func header(_ name: String) -> String? {
        headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
    }
}

private actor ServerTestFixtures {
    static let shared = ServerTestFixtures()

    private var cachedModels: YapModels?
    private var cachedWAV16k: Data?
    private var cachedWAV44kStereo: Data?
    private let fixtureDirectory: URL

    init() {
        self.fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-server-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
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

    func wav16kMono() throws -> Data {
        if let cachedWAV16k {
            return cachedWAV16k
        }
        let aiffURL = try ensureAIFF()
        let wavURL = fixtureDirectory.appendingPathComponent("sample-16k.wav")
        try Self.runProcess(
            executable: "/usr/bin/afconvert",
            arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiffURL.path, wavURL.path]
        )
        let data = try Data(contentsOf: wavURL)
        cachedWAV16k = data
        return data
    }

    func wav44kStereo() throws -> Data {
        if let cachedWAV44kStereo {
            return cachedWAV44kStereo
        }
        let aiffURL = try ensureAIFF()
        let wavURL = fixtureDirectory.appendingPathComponent("sample-44k-stereo.wav")
        try Self.runProcess(
            executable: "/usr/bin/afconvert",
            arguments: ["-f", "WAVE", "-d", "LEI16@44100", "-c", "2", aiffURL.path, wavURL.path]
        )
        let data = try Data(contentsOf: wavURL)
        cachedWAV44kStereo = data
        return data
    }

    private func ensureAIFF() throws -> URL {
        try FileManager.default.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)
        let aiffURL = fixtureDirectory.appendingPathComponent("sample.aiff")
        if !FileManager.default.fileExists(atPath: aiffURL.path) {
            try Self.runProcess(
                executable: "/usr/bin/say",
                arguments: ["-o", aiffURL.path, "Hello world, testing the yap HTTP server."]
            )
        }
        return aiffURL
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

private final class RawResponseCollector: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private let promise: EventLoopPromise<Data>
    private var bytes = Data()

    init(promise: EventLoopPromise<Data>) {
        self.promise = promise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        var buffer = unwrapInboundIn(data)
        if let chunk = buffer.readBytes(length: buffer.readableBytes) {
            bytes.append(contentsOf: chunk)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        promise.succeed(bytes)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        promise.fail(error)
        context.close(promise: nil)
    }
}

private func sendRawHTTPRequest(port: Int, rawRequest: Data) async throws -> RawHTTPResponse {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    do {
        let promise = group.next().makePromise(of: Data.self)
        let bootstrap = ClientBootstrap(group: group)
            .channelInitializer { channel in
                channel.pipeline.addHandler(RawResponseCollector(promise: promise))
            }

        let channel = try await bootstrap.connect(host: "127.0.0.1", port: port).get()
        var buffer = channel.allocator.buffer(capacity: rawRequest.count)
        buffer.writeBytes(rawRequest)
        try await channel.writeAndFlush(buffer).get()

        let responseData = try await promise.futureResult.get()
        try? await group.shutdownGracefully()
        return try parseRawHTTPResponse(responseData)
    } catch {
        try? await group.shutdownGracefully()
        throw error
    }
}

private func parseRawHTTPResponse(_ data: Data) throws -> RawHTTPResponse {
    let separator = Data("\r\n\r\n".utf8)
    guard let range = data.range(of: separator) else {
        throw YapEngineError.transcriptionFailed("Malformed raw HTTP response: \(String(decoding: data, as: UTF8.self))")
    }
    let headerText = String(decoding: data[..<range.lowerBound], as: UTF8.self)
    let body = data[range.upperBound...]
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
    return RawHTTPResponse(statusCode: code, headers: headers, body: Data(body))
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

private func canConnect(port: Int) async -> Bool {
    let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)

    do {
        let channel = try await ClientBootstrap(group: group)
            .connect(host: "127.0.0.1", port: port)
            .get()
        try? await channel.close().get()
        try? await group.shutdownGracefully()
        return true
    } catch {
        try? await group.shutdownGracefully()
        return false
    }
}

@Suite(.serialized)
struct HTTPServerTests {
    @Test
    func testSessionLimiterEnforcesLimitAndReleases() {
        let limiter = SessionLimiter(maxConcurrent: 2)
        #expect(limiter.activeCount == 0)
        #expect(limiter.tryAcquire())
        #expect(limiter.activeCount == 1)
        #expect(limiter.tryAcquire())
        #expect(limiter.activeCount == 2)
        #expect(!limiter.tryAcquire())
        #expect(limiter.activeCount == 2)
        limiter.release()
        #expect(limiter.activeCount == 1)
        #expect(limiter.tryAcquire())
        #expect(limiter.activeCount == 2)
        limiter.release()
        limiter.release()
        #expect(limiter.activeCount == 0)
    }

    @Test
    func testHealthAndModelsEndpoints() async throws {
        let models = try await ServerTestFixtures.shared.models()
        let server = YapServer(models: models, port: 0)
        let port = try await server.start()
        defer { Task { await server.stop() } }

        #expect(server.isRunning)
        #expect(server.boundPort == port)
        #expect(port > 0)

        let (healthData, healthResponse) = try await URLSession.shared.data(
            from: URL(string: "http://127.0.0.1:\(port)/v1/health")!
        )
        let healthHTTP = try #require(healthResponse as? HTTPURLResponse)
        #expect(healthHTTP.statusCode == 200)
        #expect(healthHTTP.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let health = try JSONDecoder().decode(HealthPayload.self, from: healthData)
        #expect(health.status == "ok")
        #expect(health.modelLoaded)
        #expect(health.tinyasrVersion == 10)
        #expect(health.languages.contains("en"))

        let (modelsData, modelsResponse) = try await URLSession.shared.data(
            from: URL(string: "http://127.0.0.1:\(port)/v1/models")!
        )
        let modelsHTTP = try #require(modelsResponse as? HTTPURLResponse)
        #expect(modelsHTTP.statusCode == 200)
        #expect(modelsHTTP.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let modelsPayload = try JSONDecoder().decode(ModelsPayload.self, from: modelsData)
        #expect(modelsPayload.languages.contains("en"))
        #expect(modelsPayload.chunkMs == models.chunkMilliseconds)
        #expect(modelsPayload.hasParagraphModel == models.hasParagraphModel)
        #expect(modelsPayload.tinyasrVersion == 10)

        let (notFoundData, notFoundResponse) = try await URLSession.shared.data(
            from: URL(string: "http://127.0.0.1:\(port)/v1/unknown")!
        )
        let notFoundHTTP = try #require(notFoundResponse as? HTTPURLResponse)
        #expect(notFoundHTTP.statusCode == 404)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: notFoundData)).error.isEmpty)

        var badMethodRequest = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/health")!)
        badMethodRequest.httpMethod = "POST"
        let (methodData, methodResponse) = try await URLSession.shared.data(for: badMethodRequest)
        let methodHTTP = try #require(methodResponse as? HTTPURLResponse)
        #expect(methodHTTP.statusCode == 405)
        #expect(methodHTTP.value(forHTTPHeaderField: "Allow") == "GET")
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: methodData)).error.isEmpty)

        await server.stop()
    }

    @Test
    func testRejectsBrowserOriginAndNonLoopbackHost() async throws {
        let models = try await ServerTestFixtures.shared.models()
        let server = YapServer(models: models, port: 0)
        let port = try await server.start()

        let originResp = try await sendRawHTTPRequest(
            port: port,
            rawRequest: Data("GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://evil.example\r\nConnection: close\r\n\r\n".utf8)
        )
        #expect(originResp.statusCode == 403)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: originResp.body)).error.isEmpty)

        let badHostResp = try await sendRawHTTPRequest(
            port: port,
            rawRequest: Data("GET /v1/health HTTP/1.1\r\nHost: attacker.com\r\nConnection: close\r\n\r\n".utf8)
        )
        #expect(badHostResp.statusCode == 403)

        let wrongPortResp = try await sendRawHTTPRequest(
            port: port,
            rawRequest: Data("GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1:\(port + 1)\r\nConnection: close\r\n\r\n".utf8)
        )
        #expect(wrongPortResp.statusCode == 403)

        let missingHostResp = try await sendRawHTTPRequest(
            port: port,
            rawRequest: Data("GET /v1/health HTTP/1.1\r\nConnection: close\r\n\r\n".utf8)
        )
        #expect(missingHostResp.statusCode == 403)

        let duplicateHostResp = try await sendRawHTTPRequest(
            port: port,
            rawRequest: Data("GET /v1/health HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nHost: localhost:\(port)\r\nConnection: close\r\n\r\n".utf8)
        )
        #expect(duplicateHostResp.statusCode == 403)

        let validHosts = [
            "127.0.0.1",
            "127.0.0.1:\(port)",
            "localhost",
            "LOCALHOST:\(port)",
        ]
        for host in validHosts {
            let okResp = try await sendRawHTTPRequest(
                port: port,
                rawRequest: Data("GET /v1/health HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n\r\n".utf8)
            )
            #expect(okResp.statusCode == 200, "Expected 200 for Host: \(host), got \(okResp.statusCode)")
        }

        let originTranscribeResp = try await sendRawHTTPRequest(
            port: port,
            rawRequest: Data("POST /v1/transcribe?lang=en HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nOrigin: https://evil.example\r\nContent-Type: audio/wav\r\nContent-Length: 10\r\nConnection: close\r\n\r\n0123456789".utf8)
        )
        #expect(originTranscribeResp.statusCode == 403)

        await server.stop()
    }

    @Test
    func testTranscribeWAVAnd44100StereoWAVAndInvalidWAV() async throws {
        let models = try await ServerTestFixtures.shared.models()
        let wav16k = try await ServerTestFixtures.shared.wav16kMono()
        let wav44kStereo = try await ServerTestFixtures.shared.wav44kStereo()
        let pcmSamples = try AudioConverter.decodeWAVTo16kMonoFloat(wav16k)

        let server = YapServer(models: models, port: 0)
        let port = try await server.start()

        // 16 kHz mono WAV
        var req16k = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?lang=en")!)
        req16k.httpMethod = "POST"
        req16k.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (data16k, resp16k) = try await URLSession.shared.upload(for: req16k, from: wav16k)
        #expect((resp16k as? HTTPURLResponse)?.statusCode == 200)
        let result16k = try JSONDecoder().decode(TranscriptionResult.self, from: data16k)
        #expect(result16k.text.lowercased().contains("hello"))
        #expect(result16k.language == "en")
        #expect(result16k.durationSec > 0)
        #expect(!result16k.words.isEmpty)

        // 44.1 kHz stereo WAV with context biasing params
        var req44k = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?lang=en&beam=4&context_title=Dictation&context_description=HTTP%20server%20test")!)
        req44k.httpMethod = "POST"
        req44k.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (data44k, resp44k) = try await URLSession.shared.upload(for: req44k, from: wav44kStereo)
        #expect((resp44k as? HTTPURLResponse)?.statusCode == 200)
        let result44k = try JSONDecoder().decode(TranscriptionResult.self, from: data44k)
        #expect(result44k.text.lowercased().contains("hello"))

        // Raw pcm_f32le (default format)
        var reqF32 = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe")!)
        reqF32.httpMethod = "POST"
        reqF32.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (dataF32, respF32) = try await URLSession.shared.upload(for: reqF32, from: encodePCMFloat32LE(pcmSamples))
        #expect((respF32 as? HTTPURLResponse)?.statusCode == 200)
        let resultF32 = try JSONDecoder().decode(TranscriptionResult.self, from: dataF32)
        #expect(resultF32.text.lowercased().contains("hello"))

        // Raw pcm_s16le
        var reqS16 = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?lang=en&format=pcm_s16le")!)
        reqS16.httpMethod = "POST"
        reqS16.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (dataS16, respS16) = try await URLSession.shared.upload(for: reqS16, from: encodePCMS16LE(pcmSamples))
        #expect((respS16 as? HTTPURLResponse)?.statusCode == 200)
        let resultS16 = try JSONDecoder().decode(TranscriptionResult.self, from: dataS16)
        #expect(resultS16.text.lowercased().contains("hello"))

        // Corrupt audio bytes -> 400
        var badAudioReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?lang=en")!)
        badAudioReq.httpMethod = "POST"
        badAudioReq.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (badAudioData, badAudioResp) = try await URLSession.shared.upload(for: badAudioReq, from: Data("not-a-wav-file".utf8))
        #expect((badAudioResp as? HTTPURLResponse)?.statusCode == 400)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: badAudioData)).error.isEmpty)

        // Unsupported language -> 400
        var badLangReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?lang=xx")!)
        badLangReq.httpMethod = "POST"
        badLangReq.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (badLangData, badLangResp) = try await URLSession.shared.upload(for: badLangReq, from: wav16k)
        #expect((badLangResp as? HTTPURLResponse)?.statusCode == 400)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: badLangData)).error.isEmpty)

        // Invalid beam -> 400
        for badBeam in ["abc", "0", "-1"] {
            var badBeamReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?lang=en&beam=\(badBeam)")!)
            badBeamReq.httpMethod = "POST"
            badBeamReq.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
            let (_, badBeamResp) = try await URLSession.shared.upload(for: badBeamReq, from: wav16k)
            #expect((badBeamResp as? HTTPURLResponse)?.statusCode == 400, "Expected 400 for beam=\(badBeam)")
        }

        // Invalid format -> 400
        var badFormatReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/transcribe?format=mp3")!)
        badFormatReq.httpMethod = "POST"
        badFormatReq.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let (_, badFormatResp) = try await URLSession.shared.upload(for: badFormatReq, from: Data([0, 1, 2, 3]))
        #expect((badFormatResp as? HTTPURLResponse)?.statusCode == 400)

        await server.stop()

        // Payload exceeding maxUploadBytes -> 413 (both Content-Length and chunked)
        let smallServer = YapServer(models: models, port: 0, maxUploadBytes: 1024)
        let smallPort = try await smallServer.start()

        let oversizedBody = Data(repeating: 0x41, count: 2048)
        let raw413 = try await sendRawHTTPRequest(
            port: smallPort,
            rawRequest: Data("POST /v1/transcribe?lang=en HTTP/1.1\r\nHost: 127.0.0.1:\(smallPort)\r\nContent-Type: audio/wav\r\nContent-Length: \(oversizedBody.count)\r\nConnection: close\r\n\r\n".utf8) + oversizedBody
        )
        #expect(raw413.statusCode == 413)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: raw413.body)).error.isEmpty)

        let chunk = Data(repeating: 0x42, count: 600)
        var chunkedRequest = Data("POST /v1/transcribe?lang=en HTTP/1.1\r\nHost: 127.0.0.1:\(smallPort)\r\nContent-Type: application/octet-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n".utf8)
        let chunkHeader = Data("\(String(chunk.count, radix: 16))\r\n".utf8)
        chunkedRequest.append(chunkHeader)
        chunkedRequest.append(chunk)
        chunkedRequest.append(Data("\r\n".utf8))
        chunkedRequest.append(chunkHeader)
        chunkedRequest.append(chunk)
        chunkedRequest.append(Data("\r\n0\r\n\r\n".utf8))

        let chunked413 = try await sendRawHTTPRequest(port: smallPort, rawRequest: chunkedRequest)
        #expect(chunked413.statusCode == 413)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: chunked413.body)).error.isEmpty)

        await smallServer.stop()

        // SessionLimiter full -> 429
        let fullServer = YapServer(models: models, port: 0, maxConcurrentSessions: 0)
        let fullPort = try await fullServer.start()

        var req429 = URLRequest(url: URL(string: "http://127.0.0.1:\(fullPort)/v1/transcribe?lang=en")!)
        req429.httpMethod = "POST"
        req429.setValue("audio/wav", forHTTPHeaderField: "Content-Type")
        let (data429, resp429) = try await URLSession.shared.upload(for: req429, from: wav16k)
        #expect((resp429 as? HTTPURLResponse)?.statusCode == 429)
        #expect(!(try JSONDecoder().decode(ErrorPayload.self, from: data429)).error.isEmpty)

        await fullServer.stop()
    }

    @Test
    func testCleanStartStopUnbindsPort() async throws {
        let models = try await ServerTestFixtures.shared.models()
        let server = YapServer(models: models, port: 0)

        let port1 = try await server.start()
        #expect(server.isRunning)
        #expect(await canConnect(port: port1))

        await server.stop()
        #expect(!server.isRunning)
        #expect(server.boundPort == nil)
        #expect(!(await canConnect(port: port1)))

        let port2 = try await server.start()
        #expect(server.isRunning)
        #expect(server.boundPort == port2)
        let (_, response) = try await URLSession.shared.data(
            from: URL(string: "http://127.0.0.1:\(port2)/v1/health")!
        )
        #expect((response as? HTTPURLResponse)?.statusCode == 200)

        await server.stop()
        #expect(!server.isRunning)
        #expect(!(await canConnect(port: port2)))
    }
}
