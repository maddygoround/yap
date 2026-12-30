import Foundation
import YapEngine

enum CLICommand: Equatable {
    case help
    case modelDownload(directory: URL?)
    case transcribe(fileURL: URL, language: String, beam: UInt32, json: Bool)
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
}

enum YapCLIRunner {
    static let usageText = """
    Usage:
      yap model download [--dir <path>]
      yap transcribe <file.wav> [--lang <code>] [--beam <n>] [--json]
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
}
