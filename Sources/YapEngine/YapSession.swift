import CTinyASR
import Dispatch
import Foundation

public final class YapSession: @unchecked Sendable {
    private let models: YapModels
    private let handle: OpaquePointer
    private let queue = DispatchQueue(label: "yap.session", qos: .userInitiated)

    public init(
        models: YapModels,
        language: String,
        beam: UInt32 = 4,
        lowCPU: Bool = false
    ) throws {
        let canonicalLanguage = try models.validateLanguage(language)
        var errorBuffer = [CChar](repeating: 0, count: 512)
        guard let session = tinyasr_session_new(
            models.rawPointer,
            canonicalLanguage,
            nil,
            beam,
            lowCPU ? 1 : 0,
            &errorBuffer,
            errorBuffer.count
        ) else {
            throw YapEngineError.transcriptionFailed(
                YapModels.errorString(from: errorBuffer, fallback: "tinyasr_session_new returned NULL")
            )
        }

        self.models = models
        self.handle = session
    }

    deinit {
        tinyasr_session_free(handle)
    }

    public func setContext(_ context: ContextBias?) {
        queue.sync {
            tinyasr_session_set_context(
                handle,
                context?.title,
                context?.description,
                context?.caption,
                context?.score ?? 0
            )
        }
    }

    public func push(pcm16kMono: [Float]) -> [StreamEvent] {
        queue.sync {
            pcm16kMono.withUnsafeBufferPointer { buffer in
                guard let pointer = tinyasr_session_push(handle, buffer.baseAddress, buffer.count) else {
                    return []
                }
                return Self.decodeEvents(from: String(cString: pointer))
            }
        }
    }

    public func finish() -> [StreamEvent] {
        queue.sync {
            guard let pointer = tinyasr_session_finish(handle) else {
                return []
            }
            return Self.decodeEvents(from: String(cString: pointer))
        }
    }

    private struct RawStreamEvent: Decodable {
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
        let at: Float?
        let p: Float?
    }

    private static func decodeEvents(from json: String) -> [StreamEvent] {
        guard let rawEvents = try? JSONDecoder().decode([RawStreamEvent].self, from: Data(json.utf8)) else {
            return []
        }

        return rawEvents.compactMap { raw in
            switch raw.type {
            case "partial":
                return .partial(open: raw.open ?? [], tail: raw.tail ?? [])
            case "commit":
                return .commit(words: raw.words ?? [])
            case "replace":
                return .replace(words: raw.words ?? [])
            case "eou":
                guard let at = raw.at, let p = raw.p else { return nil }
                return .eou(at: at, probability: p)
            default:
                return nil
            }
        }
    }
}
