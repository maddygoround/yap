import CTinyASR
import Darwin
import Dispatch
import Foundation

public final class YapModels: @unchecked Sendable {
    let rawPointer: OpaquePointer

    public let supportedLanguages: [String]
    public let chunkMilliseconds: UInt32
    public let hasParagraphModel: Bool
    public let tinyasrVersion: UInt32

    public init(paths: ModelPaths) throws {
        var errorBuffer = [CChar](repeating: 0, count: 512)
        guard let pointer = tinyasr_load_file(
            paths.asrURL.path,
            paths.vadURL.path,
            &errorBuffer,
            errorBuffer.count
        ) else {
            throw YapEngineError.modelLoadFailed(
                Self.errorString(from: errorBuffer, fallback: "tinyasr_load_file returned NULL")
            )
        }

        var loadedParagraphModel = false
        if let paraURL = paths.paraURL {
            errorBuffer = [CChar](repeating: 0, count: 512)
            let status = tinyasr_set_para_file(pointer, paraURL.path, &errorBuffer, errorBuffer.count)
            guard status == 1 else {
                tinyasr_free(pointer)
                throw YapEngineError.modelLoadFailed(
                    Self.errorString(from: errorBuffer, fallback: "tinyasr_set_para_file failed")
                )
            }
            loadedParagraphModel = true
        }

        let performanceCores = Self.performanceCoreCount()
        let parallelCallback: tinyasr_parallel_for = { _, count, task, context in
            guard count > 0, let task else { return }
            let contextAddress = UInt(bitPattern: context)
            DispatchQueue.concurrentPerform(iterations: count) { index in
                task(UnsafeMutableRawPointer(bitPattern: contextAddress), index)
            }
        }
        tinyasr_set_parallel_for(pointer, parallelCallback, nil, performanceCores)

        let languageCount = tinyasr_lang_count(pointer)
        var languages = [String]()
        languages.reserveCapacity(Int(languageCount))
        for index in 0..<languageCount {
            if let cString = tinyasr_lang(pointer, index) {
                languages.append(String(cString: cString))
            }
        }

        self.rawPointer = pointer
        self.supportedLanguages = languages
        self.chunkMilliseconds = tinyasr_chunk_ms(pointer)
        self.hasParagraphModel = loadedParagraphModel
        self.tinyasrVersion = tinyasr_version()
    }

    deinit {
        tinyasr_free(rawPointer)
    }

    public func validateLanguage(_ code: String) throws -> String {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { Self.languageListDelimiters.contains($0) })
        else {
            throw YapEngineError.unsupportedLanguage(code)
        }

        if let exact = supportedLanguages.first(where: { Self.codesMatch($0, trimmed) }) {
            return exact
        }
        if let prefix = supportedLanguages.first(where: {
            let base = $0.split(maxSplits: 1, omittingEmptySubsequences: false, whereSeparator: { $0 == "-" || $0 == "_" }).first
            return base.map { Self.codesMatch(String($0), trimmed) } ?? false
        }) {
            return prefix
        }
        throw YapEngineError.unsupportedLanguage(code)
    }

    static func errorString(from buffer: [CChar], fallback: String) -> String {
        let bytes = buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }
        let message = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? fallback : message
    }

    private static let languageListDelimiters: Set<Character> = [",", ";", " ", "|", "+"]

    private static func codesMatch(_ lhs: String, _ rhs: String) -> Bool {
        let lhsBytes = Array(lhs.utf8)
        let rhsBytes = Array(rhs.utf8)
        guard lhsBytes.count == rhsBytes.count else { return false }
        for (a, b) in zip(lhsBytes, rhsBytes) {
            if a.lowercasedASCII == b.lowercasedASCII {
                continue
            }
            if (a == 0x2D || a == 0x5F) && (b == 0x2D || b == 0x5F) {
                continue
            }
            return false
        }
        return true
    }

    private static func performanceCoreCount() -> UInt32 {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let status = sysctlbyname("hw.perflevel0.physicalcpu", &count, &size, nil, 0)
        guard status == 0, count > 0 else { return 1 }
        return UInt32(count)
    }
}

private extension UInt8 {
    var lowercasedASCII: UInt8 {
        (0x41...0x5A).contains(self) ? self + 32 : self
    }
}
