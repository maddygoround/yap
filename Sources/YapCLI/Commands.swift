import Darwin
import Dispatch
import Foundation
import YapEngine
import YapServer

enum CLICommand: Equatable {
    case help
    case modelDownload(directory: URL?)
    case transcribe(fileURL: URL, language: String, beam: UInt32, json: Bool)
    case serve(port: Int, paraURL: URL?)
    case stream(fileURL: URL, url: URL, realtime: Bool)
}

enum CLIError: Error, LocalizedError, Equatable {
    case usage(String)
    case runtime(String)

    var exitCode: Int32 {
        switch self {
        case .usage:
            return 2
        case .runtime:
            return 1
        }
    }

    var errorDescription: String? {
        switch self {
        case .usage(let message), .runtime(let message):
            return message
        }
    }
}

enum CLIParser {
    static func parse(_ arguments: [String]) throws -> CLICommand {
        guard let command = arguments.first else {
            return .help
        }

        switch command {
        case "-h", "--help", "help":
            return .help
        case "model":
            return try parseModel(Array(arguments.dropFirst()))
        case "transcribe":
            return try parseTranscribe(Array(arguments.dropFirst()))
        case "serve":
            return try parseServe(Array(arguments.dropFirst()))
        case "stream":
            return try parseStream(Array(arguments.dropFirst()))
        default:
            throw CLIError.usage("Unknown command '\(command)'.")
        }
    }

    private static func parseModel(_ arguments: [String]) throws -> CLICommand {
        guard let subcommand = arguments.first else {
            throw CLIError.usage("Missing model subcommand. Expected 'download'.")
        }

        switch subcommand {
        case "-h", "--help", "help":
            return .help
        case "download":
            return try parseModelDownload(Array(arguments.dropFirst()))
        default:
            throw CLIError.usage("Unknown model subcommand '\(subcommand)'. Expected 'download'.")
        }
    }

    private static func parseModelDownload(_ arguments: [String]) throws -> CLICommand {
        var directory: URL?
        var index = 0

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "-h", "--help":
                return .help
            case "--dir":
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for '--dir'.")
                }
                let path = arguments[index + 1]
                guard !path.isEmpty else {
                    throw CLIError.usage("Value for '--dir' cannot be empty.")
                }
                directory = URL(fileURLWithPath: path, isDirectory: true)
                index += 2
            default:
                throw CLIError.usage("Unexpected argument '\(arg)' for 'yap model download'.")
            }
        }

        return .modelDownload(directory: directory)
    }

    private static func parseTranscribe(_ arguments: [String]) throws -> CLICommand {
        var filePath: String?
        var language = "en"
        var beam: UInt32 = 4
        var json = false
        var index = 0

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "-h", "--help":
                return .help
            case "--lang":
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for '--lang'.")
                }
                language = arguments[index + 1]
                index += 2
            case "--beam":
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for '--beam'.")
                }
                let rawBeam = arguments[index + 1]
                guard let parsedBeam = UInt32(rawBeam) else {
                    throw CLIError.usage("Invalid value '\(rawBeam)' for '--beam'. Expected a non-negative integer.")
                }
                beam = parsedBeam
                index += 2
            case "--json":
                json = true
                index += 1
            default:
                if arg.hasPrefix("-") {
                    throw CLIError.usage("Unknown option '\(arg)' for 'yap transcribe'.")
                }
                guard filePath == nil else {
                    throw CLIError.usage("Unexpected extra argument '\(arg)' for 'yap transcribe'.")
                }
                filePath = arg
                index += 1
            }
        }

        guard let filePath else {
            throw CLIError.usage("Missing input WAV file path for 'yap transcribe'.")
        }

        return .transcribe(
            fileURL: URL(fileURLWithPath: filePath),
            language: language,
            beam: beam,
            json: json
        )
    }

    private static func parseServe(_ arguments: [String]) throws -> CLICommand {
        var port = 18456
        var paraURL: URL?
        var index = 0

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "-h", "--help":
                return .help
            case "--port":
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for '--port'.")
                }
                let rawPort = arguments[index + 1]
                guard let parsedPort = Int(rawPort), (0...65535).contains(parsedPort) else {
                    throw CLIError.usage("Invalid value '\(rawPort)' for '--port'. Expected an integer between 0 and 65535.")
                }
                port = parsedPort
                index += 2
            case "--para":
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for '--para'.")
                }
                let path = arguments[index + 1]
                guard !path.isEmpty else {
                    throw CLIError.usage("Value for '--para' cannot be empty.")
                }
                paraURL = URL(fileURLWithPath: path)
                index += 2
            default:
                throw CLIError.usage("Unexpected argument '\(arg)' for 'yap serve'.")
            }
        }

        return .serve(port: port, paraURL: paraURL)
    }

    private static func parseStream(_ arguments: [String]) throws -> CLICommand {
        var filePath: String?
        var url = StreamClient.defaultURL
        var realtime = false
        var index = 0

        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "-h", "--help":
                return .help
            case "--url":
                guard index + 1 < arguments.count else {
                    throw CLIError.usage("Missing value for '--url'.")
                }
                let rawURL = arguments[index + 1]
                guard let parsedURL = URL(string: rawURL) else {
                    throw CLIError.usage("Invalid URL '\(rawURL)' for '--url'.")
                }
                try StreamClient.validateWebSocketURL(parsedURL)
                url = parsedURL
                index += 2
            case "--realtime":
                realtime = true
                index += 1
            default:
                if arg.hasPrefix("-") {
                    throw CLIError.usage("Unknown option '\(arg)' for 'yap stream'.")
                }
                guard filePath == nil else {
                    throw CLIError.usage("Unexpected extra argument '\(arg)' for 'yap stream'.")
                }
                filePath = arg
                index += 1
            }
        }

        guard let filePath else {
            throw CLIError.usage("Missing input WAV file path for 'yap stream'.")
        }

        return .stream(
            fileURL: URL(fileURLWithPath: filePath),
            url: url,
            realtime: realtime
        )
    }
}

private final class SignalWaiter: @unchecked Sendable {
    private let lock = NSLock()
    private var sources: [any DispatchSourceSignal] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var finished = false

    init() {
        let queue = DispatchQueue(label: "yap.cli.signals")
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        let createdSources = [SIGINT, SIGTERM].map { sig in
            DispatchSource.makeSignalSource(signal: sig, queue: queue)
        }
        self.sources = createdSources
        for source in createdSources {
            source.setEventHandler { [weak self] in
                self?.finish()
            }
            source.resume()
        }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeImmediately = lock.withLock { () -> Bool in
                if finished {
                    return true
                }
                self.continuation = continuation
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    func cancel() {
        finish()
    }

    private func finish() {
        let (activeSources, pendingContinuation) = lock.withLock {
            guard !finished else {
                return ([any DispatchSourceSignal](), CheckedContinuation<Void, Never>?.none)
            }
            finished = true
            let currentSources = sources
            sources = []
            let currentContinuation = continuation
            continuation = nil
            return (currentSources, currentContinuation)
        }
        for source in activeSources {
            source.cancel()
        }
        if !activeSources.isEmpty {
            signal(SIGINT, SIG_DFL)
            signal(SIGTERM, SIG_DFL)
        }
        pendingContinuation?.resume()
    }
}

enum YapCLIRunner {
    static let usageText = """
    Usage:
      yap model download [--dir <path>]
      yap transcribe <file.wav> [--lang <code>] [--beam <n>] [--json]
      yap serve [--port <n>] [--para <path>]
      yap stream <file.wav> [--url <ws-url>] [--realtime]
    """

    static func run(arguments: [String]) async throws {
        let command = try CLIParser.parse(arguments)
        switch command {
        case .help:
            writeStdout(usageText + "\n")
        case .modelDownload(let directory):
            try await runModelDownload(directory: directory)
        case .transcribe(let fileURL, let language, let beam, let json):
            try runTranscribe(fileURL: fileURL, language: language, beam: beam, json: json)
        case .serve(let port, let paraURL):
            try await runServe(port: port, paraURL: paraURL)
        case .stream(let fileURL, let url, let realtime):
            try await runStream(fileURL: fileURL, url: url, realtime: realtime)
        }
    }

    static func writeStdout(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }

    private static func runModelDownload(directory: URL?) async throws {
        let targetDirectory = directory ?? ModelManager.defaultCacheDirectory
        let manager = ModelManager()

        if let existing = try? manager.resolveModels(
            environment: [:],
            bundleResourceURL: nil,
            cacheDirectory: targetDirectory
        ), (try? YapModels(paths: existing)) != nil {
            writeStdout("Models are already present and valid at \(targetDirectory.path)\n")
            return
        }

        let paths = try await manager.downloadDefaultModels(to: targetDirectory) { candidatePaths in
            _ = try YapModels(paths: candidatePaths)
        }
        writeStdout("Downloaded and verified models at \(paths.asrURL.deletingLastPathComponent().path)\n")
    }

    private static func runTranscribe(
        fileURL: URL,
        language: String,
        beam: UInt32,
        json: Bool
    ) throws {
        let wavData: Data
        do {
            wavData = try Data(contentsOf: fileURL)
        } catch {
            throw CLIError.runtime("Failed reading '\(fileURL.path)': \(error.localizedDescription)")
        }

        let pcm = try AudioConverter.decodeWAVTo16kMonoFloat(wavData)
        let paths = try ModelManager().resolveModels()
        let models = try YapModels(paths: paths)
        let transcriber = try YapFileTranscriber(models: models, language: language, beam: beam)
        let result = try transcriber.transcribe(pcm16kMono: pcm)

        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let encoded = try encoder.encode(result)
            writeStdout(String(decoding: encoded, as: UTF8.self) + "\n")
        } else {
            writeStdout(result.text + "\n")
        }
    }

    private static func runServe(port: Int, paraURL: URL?) async throws {
        let resolvedPaths = try ModelManager().resolveModels()
        let paths = ModelPaths(
            asrURL: resolvedPaths.asrURL,
            vadURL: resolvedPaths.vadURL,
            paraURL: paraURL ?? resolvedPaths.paraURL
        )
        let models = try YapModels(paths: paths)
        let waiter = SignalWaiter()
        defer { waiter.cancel() }

        let server = YapServer(models: models, port: port)
        let boundPort = try await server.start()
        writeStdout("Listening on http://127.0.0.1:\(boundPort)\n")

        await waiter.wait()
        await server.stop()
    }

    private static func runStream(fileURL: URL, url: URL, realtime: Bool) async throws {
        _ = try await StreamClient.streamWAV(wavURL: fileURL, to: url, realtime: realtime)
    }
}
