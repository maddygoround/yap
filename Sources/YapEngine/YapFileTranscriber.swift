import CTinyASR
import Dispatch
import Foundation

public final class YapFileTranscriber: @unchecked Sendable {
    private static let pushChunkSamples = 16_000 * 30

    private let models: YapModels
    private let language: String
    private let beam: UInt32
    private let context: ContextBias?
    private let queue = DispatchQueue(label: "yap.file-transcriber", qos: .userInitiated)

    public init(
        models: YapModels,
        language: String,
        beam: UInt32 = 4,
        context: ContextBias? = nil
    ) throws {
        self.models = models
        self.language = try models.validateLanguage(language)
        self.beam = beam
        self.context = context
    }

    public func transcribe(pcm16kMono: [Float]) throws -> TranscriptionResult {
        try queue.sync {
            var errorBuffer = [CChar](repeating: 0, count: 512)
            guard let file = tinyasr_file_new(
                models.rawPointer,
                language,
                beam,
                &errorBuffer,
                errorBuffer.count
            ) else {
                throw YapEngineError.transcriptionFailed(
                    YapModels.errorString(from: errorBuffer, fallback: "tinyasr_file_new returned NULL")
                )
            }
            defer {
                tinyasr_file_free(file)
            }

            if let context {
                tinyasr_file_set_context(file, context.title, context.description, context.caption, context.score)
            }

            let decoder = JSONDecoder()
            var words = [Word]()

            var offset = 0
            while offset < pcm16kMono.count {
                let end = min(offset + Self.pushChunkSamples, pcm16kMono.count)
                pcm16kMono[offset..<end].withUnsafeBufferPointer { buffer in
                    tinyasr_file_push(file, buffer.baseAddress, buffer.count)
                }
                try Self.drainWords(from: file, decoder: decoder, into: &words)
                offset = end
            }

            tinyasr_file_finish(file)
            try Self.drainWords(from: file, decoder: decoder, into: &words)

            let resolvedLanguage = tinyasr_file_lang(file).map { String(cString: $0) } ?? language
            return TranscriptionResult(
                text: TranscriptBuilder.joinWords(words),
                language: resolvedLanguage,
                durationSec: Double(pcm16kMono.count) / AudioConverter.targetSampleRate,
                words: words
            )
        }
    }

    private static func drainWords(
        from file: OpaquePointer,
        decoder: JSONDecoder,
        into words: inout [Word]
    ) throws {
        while let pointer = tinyasr_file_next(file) {
            let json = String(cString: pointer)
            do {
                let piece = try decoder.decode([Word].self, from: Data(json.utf8))
                words.append(contentsOf: piece)
            } catch {
                throw YapEngineError.transcriptionFailed("Failed decoding tinyasr word JSON: \(error.localizedDescription)")
            }
        }
    }
}
