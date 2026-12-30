import Foundation

public struct Word: Codable, Equatable, Sendable {
    public let text: String
    public let start: Float
    public let end: Float
    public let join: Bool?

    public init(text: String, start: Float, end: Float, join: Bool? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.join = join
    }
}

public enum StreamEvent: Equatable, Sendable {
    case partial(open: [Word], tail: [Word])
    case commit(words: [Word])
    case replace(words: [Word])
    case eou(at: Float, probability: Float)
}

public struct ContextBias: Equatable, Sendable {
    public let title: String?
    public let description: String?
    public let caption: String?
    public let score: Float

    public init(title: String? = nil, description: String? = nil, caption: String? = nil, score: Float = 1.0) {
        self.title = title
        self.description = description
        self.caption = caption
        self.score = score
    }
}

public struct TranscriptionResult: Codable, Equatable, Sendable {
    public let text: String
    public let language: String
    public let durationSec: Double
    public let words: [Word]

    public init(text: String, language: String, durationSec: Double, words: [Word]) {
        self.text = text
        self.language = language
        self.durationSec = durationSec
        self.words = words
    }

    private enum CodingKeys: String, CodingKey {
        case text
        case language
        case durationSec = "duration_sec"
        case words
    }
}

public enum AudioSampleFormat: String, Sendable {
    case pcmF32LE = "pcm_f32le"
    case pcmS16LE = "pcm_s16le"
}

public enum YapEngineError: Error, LocalizedError, Equatable {
    case invalidAudioFormat(String)
    case modelsNotFound(searchedPaths: [String])
    case downloadFailed(String)
    case decompressionFailed(String)
    case unsupportedLanguage(String)
    case modelLoadFailed(String)
    case transcriptionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidAudioFormat(let message):
            return "Invalid audio format: \(message)"
        case .modelsNotFound(let searchedPaths):
            return "Required model files (\(ModelManager.defaultPackFile), \(ModelManager.vadFile)) not found. Searched: \(searchedPaths.joined(separator: ", "))"
        case .downloadFailed(let message):
            return "Model download failed: \(message)"
        case .decompressionFailed(let message):
            return "Model decompression failed: \(message)"
        case .unsupportedLanguage(let language):
            return "Unsupported language: '\(language)'"
        case .modelLoadFailed(let message):
            return "Failed to load models: \(message)"
        case .transcriptionFailed(let message):
            return "Transcription failed: \(message)"
        }
    }
}
