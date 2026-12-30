import Foundation
import Testing
import YapEngine

private actor IntegrationFixtureCache {
    static let shared = IntegrationFixtureCache()

    private var cachedModels: YapModels?
    private var cachedPCM: [Float]?
    private let fixtureDirectory: URL

    init() {
        self.fixtureDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-tinyasr-integration-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    }

    func models() async throws -> YapModels {
        if let cachedModels {
            return cachedModels
        }
        let manager = ModelManager()
        let paths: ModelPaths
        do {
            paths = try manager.resolveModels()
        } catch YapEngineError.modelsNotFound {
            paths = try await manager.downloadDefaultModels { candidatePaths in
                _ = try YapModels(paths: candidatePaths)
            }
        }
        let loaded = try YapModels(paths: paths)
        cachedModels = loaded
        return loaded
    }

    func speechPCM() throws -> [Float] {
        if let cachedPCM {
            return cachedPCM
        }
        let fm = FileManager.default
        try fm.createDirectory(at: fixtureDirectory, withIntermediateDirectories: true)

        let aiffURL = fixtureDirectory.appendingPathComponent("sample.aiff")
        let wavURL = fixtureDirectory.appendingPathComponent("sample.wav")

        try Self.runProcess(
            executable: "/usr/bin/say",
            arguments: ["-o", aiffURL.path, "Hello world, testing tiny dictation engine on macOS."]
        )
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

@Suite(.serialized)
struct TinyASRIntegrationTests {
    @Test
    func testModelsLoadExposesLanguagesAndRejectsInvalidLanguage() async throws {
        let models = try await IntegrationFixtureCache.shared.models()

        #expect(models.supportedLanguages.contains("en"))
        #expect(models.chunkMilliseconds > 0)
        #expect(models.tinyasrVersion == 10)
        #expect(try models.validateLanguage("EN") == "en")

        #expect(throws: YapEngineError.unsupportedLanguage("en,es")) {
            _ = try YapSession(models: models, language: "en,es")
        }
        #expect(throws: YapEngineError.unsupportedLanguage("")) {
            _ = try YapSession(models: models, language: "")
        }
        #expect(throws: YapEngineError.unsupportedLanguage("zz")) {
            _ = try YapFileTranscriber(models: models, language: "zz")
        }
    }

    @Test
    func testFileTranscriberRecognizesSpokenEnglish() async throws {
        let models = try await IntegrationFixtureCache.shared.models()
        let pcm = try await IntegrationFixtureCache.shared.speechPCM()

        let transcriber = try YapFileTranscriber(models: models, language: "en")
        let result = try transcriber.transcribe(pcm16kMono: pcm)

        print("FILE_TRANSCRIPT:", result.text)
        let lower = result.text.lowercased()
        #expect(lower.contains("hello"))
        #expect(lower.contains("world"))
        #expect(!result.words.isEmpty)
        #expect(result.language == "en")
        #expect(result.durationSec > 0)

        var previousStart: Float = 0
        for word in result.words {
            #expect(word.start <= word.end)
            #expect(word.start >= previousStart)
            previousStart = word.start
        }
    }

    @Test
    func testLiveSessionStreamsPartialsAndCommitsToFinalText() async throws {
        let models = try await IntegrationFixtureCache.shared.models()
        let pcm = try await IntegrationFixtureCache.shared.speechPCM()

        let session = try YapSession(models: models, language: "en")
        var builder = TranscriptBuilder()
        var allEvents: [StreamEvent] = []

        let chunkSize = 1600
        var offset = 0
        while offset < pcm.count {
            let end = min(offset + chunkSize, pcm.count)
            let chunk = Array(pcm[offset..<end])
            let events = session.push(pcm16kMono: chunk)
            allEvents.append(contentsOf: events)
            for event in events {
                builder.apply(event)
            }
            offset = end
        }

        let finishEvents = session.finish()
        allEvents.append(contentsOf: finishEvents)
        for event in finishEvents {
            builder.apply(event)
        }

        print("SESSION_COMMITTED:", builder.committedText)
        print("SESSION_EVENT_COUNT:", allEvents.count)
        #expect(!allEvents.isEmpty)

        let lower = builder.committedText.lowercased()
        #expect(lower.contains("hello"))
        #expect(lower.contains("world"))
    }
}
