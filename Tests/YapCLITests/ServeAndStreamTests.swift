import Darwin
import Foundation
import Testing
import YapEngine
import YapServer
@testable import YapCLI

private enum ServeStreamTestError: Error, CustomStringConvertible {
    case message(String)

    var description: String {
        switch self {
        case .message(let text):
            return text
        }
    }
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items = [String]()

    func append(_ event: String) {
        lock.withLock {
            items.append(event)
        }
    }

    var values: [String] {
        lock.withLock { items }
    }
}

private struct EventEnvelope: Decodable {
    let type: String
    let text: String?
    let message: String?
}

private final class CLITestBundleAnchor {}

private func yapExecutableURL() throws -> URL {
    let productsDirectory = Bundle(for: CLITestBundleAnchor.self).bundleURL.deletingLastPathComponent()
    let candidate = productsDirectory.appendingPathComponent("yap")
    guard FileManager.default.isExecutableFile(atPath: candidate.path) else {
        throw ServeStreamTestError.message("Could not locate built yap executable at \(candidate.path)")
    }
    return candidate
}

private func runHelperProcess(executable: String, arguments: [String]) throws {
    let stderrPipe = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardError = stderrPipe
    try process.run()
    let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        let err = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw ServeStreamTestError.message("\(executable) failed (\(process.terminationStatus)): \(err)")
    }
}

private func withSpeechWAV(_ text: String = "Hello world, testing live dictation streaming.", _ body: (URL) async throws -> Void) async throws {
    let fm = FileManager.default
    let tempDir = fm.temporaryDirectory
        .appendingPathComponent("yap-serve-stream-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tempDir) }

    let aiffURL = tempDir.appendingPathComponent("sample.aiff")
    let wavURL = tempDir.appendingPathComponent("sample.wav")
    try runHelperProcess(executable: "/usr/bin/say", arguments: ["-o", aiffURL.path, text])
    try runHelperProcess(
        executable: "/usr/bin/afconvert",
        arguments: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", aiffURL.path, wavURL.path]
    )
    try await body(wavURL)
}

private func readFirstLine(from handle: FileHandle) throws -> String {
    var bytes = Data()
    while true {
        let chunk = try handle.read(upToCount: 1) ?? Data()
        if chunk.isEmpty {
            break
        }
        if chunk[0] == 0x0A {
            break
        }
        bytes.append(chunk)
    }
    return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

@Suite(.serialized)
struct ServeAndStreamTests {
    @Test
    func testStreamClientEndToEndAgainstLiveServer() async throws {
        let paths = try ModelManager().resolveModels()
        let models = try YapModels(paths: paths)
        let server = YapServer(models: models, port: 0)
        let port = try await server.start()

        let wsURL = try #require(URL(string: "ws://127.0.0.1:\(port)/v1/stream?lang=en"))
        let collector = EventCollector()

        let transcript: String
        do {
            transcript = try await withSpeechWAVReturnText(wsURL: wsURL, collector: collector)
        } catch {
            await server.stop()
            throw error
        }
        await server.stop()

        let lower = transcript.lowercased()
        #expect(lower.contains("hello"), "Expected transcript to contain 'hello', got: \(transcript)")
        #expect(lower.contains("world"), "Expected transcript to contain 'world', got: \(transcript)")

        let rawEvents = collector.values
        #expect(!rawEvents.isEmpty)
        let decodedEvents = try rawEvents.map {
            try JSONDecoder().decode(EventEnvelope.self, from: Data($0.utf8))
        }
        #expect(decodedEvents.contains(where: { $0.type == "partial" || $0.type == "commit" }))
        let doneEvent = try #require(decodedEvents.last(where: { $0.type == "done" }))
        #expect(doneEvent.text == transcript)
    }

    private func withSpeechWAVReturnText(wsURL: URL, collector: EventCollector) async throws -> String {
        var result = ""
        try await withSpeechWAV { wavURL in
            result = try await StreamClient.streamWAV(wavURL: wavURL, to: wsURL) { event in
                collector.append(event)
            }
        }
        return result
    }

    @Test
    func testStreamClientThrowsOnErrorEventFrame() throws {
        do {
            _ = try StreamClient.parseEventFrame(#"{"type":"error","message":"boom"}"#)
            Issue.record("Expected StreamClient.parseEventFrame to throw on error frame")
        } catch let error as CLIError {
            #expect(error == .runtime("boom"))
        }
    }

    @Test
    func testParseServeAndStreamCommands() throws {
        #expect(try CLIParser.parse(["serve"]) == .serve(port: 18456, paraURL: nil))
        #expect(
            try CLIParser.parse(["serve", "--port", "19000", "--para", "/tmp/tinypar.tpar"])
                == .serve(port: 19000, paraURL: URL(fileURLWithPath: "/tmp/tinypar.tpar"))
        )
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["serve", "--port", "99999"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["serve", "--para"])
        }

        let defaultURL = try #require(URL(string: "ws://127.0.0.1:18456/v1/stream?lang=en"))
        #expect(
            try CLIParser.parse(["stream", "/tmp/a.wav"])
                == .stream(fileURL: URL(fileURLWithPath: "/tmp/a.wav"), url: defaultURL, realtime: false)
        )
        let customURL = try #require(URL(string: "ws://127.0.0.1:19000/v1/stream?lang=es"))
        #expect(
            try CLIParser.parse(["stream", "/tmp/a.wav", "--url", customURL.absoluteString, "--realtime"])
                == .stream(fileURL: URL(fileURLWithPath: "/tmp/a.wav"), url: customURL, realtime: true)
        )
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["stream", "/tmp/a.wav", "--url", "http://127.0.0.1:18456/v1/stream"])
        }
        #expect(throws: CLIError.self) {
            _ = try CLIParser.parse(["stream"])
        }
    }

    @Test
    func testServePrintsBoundURLAnswersHealthAndStopsOnSIGINT() async throws {
        let executable = try yapExecutableURL()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()

        let process = Process()
        process.executableURL = executable
        process.arguments = ["serve", "--port", "0"]
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        try process.run()
        defer {
            if process.isRunning {
                kill(process.processIdentifier, SIGINT)
                process.waitUntilExit()
            }
        }

        let firstLine = try readFirstLine(from: stdoutPipe.fileHandleForReading)
        let prefix = "Listening on "
        #expect(firstLine.hasPrefix(prefix), "Unexpected first line from yap serve: '\(firstLine)'")
        let baseURL = String(firstLine.dropFirst(prefix.count))
        let healthURL = try #require(URL(string: "\(baseURL)/v1/health"))
        let (_, response) = try await URLSession.shared.data(from: healthURL)
        let http = try #require(response as? HTTPURLResponse)
        #expect(http.statusCode == 200)

        kill(process.processIdentifier, SIGINT)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
