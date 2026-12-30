public struct TranscriptBuilder: Sendable {
    public private(set) var committedWords: [Word] = []
    public private(set) var openWords: [Word] = []
    public private(set) var tailWords: [Word] = []

    public init() {}

    public mutating func apply(_ event: StreamEvent) {
        switch event {
        case .partial(let open, let tail):
            openWords = open
            tailWords = tail
        case .commit(let words):
            committedWords.append(contentsOf: words)
        case .replace(let words):
            committedWords = words
            openWords = []
            tailWords = []
        case .eou:
            break
        }
    }

    public var committedText: String {
        Self.joinWords(committedWords)
    }

    public var liveText: String {
        Self.joinWords(committedWords + openWords + tailWords)
    }

    public static func joinWords(_ words: [Word]) -> String {
        var output = ""
        for word in words {
            guard !word.text.isEmpty else { continue }
            if !output.isEmpty && word.join != true && output.last != "\n" {
                output.append(" ")
            }
            output.append(word.text)
        }
        return output
    }
}
