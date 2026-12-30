import Testing
import YapEngine

@Suite
struct TranscriptBuilderTests {
    @Test
    func joinWordsRespectsJoinFlag() {
        let words = [
            Word(text: "Hello,", start: 0.0, end: 0.3),
            Word(text: "world.", start: 0.3, end: 0.6),
            Word(text: "\n\n", start: 0.6, end: 0.6, join: true),
            Word(text: "Next.", start: 0.7, end: 1.0),
        ]

        #expect(TranscriptBuilder.joinWords(words) == "Hello, world.\n\nNext.")
    }

    @Test
    func applyPartialCommitAndReplaceEvents() {
        var builder = TranscriptBuilder()

        builder.apply(.partial(
            open: [Word(text: "Hel", start: 0.0, end: 0.2)],
            tail: [Word(text: "lo", start: 0.2, end: 0.3, join: true)]
        ))
        #expect(builder.committedWords.isEmpty)
        #expect(builder.openWords.count == 1)
        #expect(builder.tailWords.count == 1)
        #expect(builder.committedText == "")
        #expect(builder.liveText == "Hello")

        let committed = [Word(text: "Hello,", start: 0.0, end: 0.4)]
        builder.apply(.commit(words: committed))
        #expect(builder.committedWords == committed)
        #expect(builder.committedText == "Hello,")

        builder.apply(.partial(
            open: [Word(text: "world", start: 0.4, end: 0.7)],
            tail: []
        ))
        #expect(builder.liveText == "Hello, world")

        let replaced = [
            Word(text: "Hello,", start: 0.0, end: 0.4),
            Word(text: "world.", start: 0.4, end: 0.8),
        ]
        builder.apply(.replace(words: replaced))
        #expect(builder.committedWords == replaced)
        #expect(builder.openWords.isEmpty)
        #expect(builder.tailWords.isEmpty)
        #expect(builder.committedText == "Hello, world.")
        #expect(builder.liveText == "Hello, world.")
    }
}
