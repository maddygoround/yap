import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Testing
import YapMac

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }
}

private final class FakePasteboard: PasteboardAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private var _changeCount: Int = 10
    private var _items: [[NSPasteboard.PasteboardType: Data]]
    private var _restoreCallCount = 0
    private var _writtenStrings: [String] = []
    private var _lastRestoredSnapshot: [[NSPasteboard.PasteboardType: Data]]?
    private var _timeline: [String] = []

    init(initialItems: [[NSPasteboard.PasteboardType: Data]]) {
        self._items = initialItems
    }

    var changeCount: Int {
        lock.withLock { _changeCount }
    }

    var items: [[NSPasteboard.PasteboardType: Data]] {
        lock.withLock { _items }
    }

    var restoreCallCount: Int {
        lock.withLock { _restoreCallCount }
    }

    var writtenStrings: [String] {
        lock.withLock { _writtenStrings }
    }

    var lastRestoredSnapshot: [[NSPasteboard.PasteboardType: Data]]? {
        lock.withLock { _lastRestoredSnapshot }
    }

    var timeline: [String] {
        lock.withLock { _timeline }
    }

    func recordEvent(_ event: String) {
        lock.withLock { _timeline.append(event) }
    }

    func snapshot() -> [[NSPasteboard.PasteboardType: Data]] {
        lock.withLock { _items }
    }

    func writeString(_ text: String) {
        lock.withLock {
            _changeCount += 1
            _writtenStrings.append(text)
            _timeline.append("write:\(text)")
            _items = [[.string: Data(text.utf8)]]
        }
    }

    func restore(_ snapshot: [[NSPasteboard.PasteboardType: Data]]) {
        lock.withLock {
            _changeCount += 1
            _restoreCallCount += 1
            _lastRestoredSnapshot = snapshot
            let restoredText = snapshot.first?[.string].flatMap { String(data: $0, encoding: .utf8) } ?? "<empty>"
            _timeline.append("restore:\(restoredText)")
            _items = snapshot
        }
    }

    func simulateUserCopy(_ text: String) {
        lock.withLock {
            _changeCount += 1
            _items = [[.string: Data(text.utf8)]]
        }
    }
}

private final class FakePasteKeyPoster: PasteKeyPosting, @unchecked Sendable {
    private let lock = NSLock()
    private var _postCount = 0
    private let action: @Sendable () throws -> Void

    init(action: @escaping @Sendable () throws -> Void = {}) {
        self.action = action
    }

    var postCount: Int {
        lock.withLock { _postCount }
    }

    func postCommandV() throws {
        lock.withLock { _postCount += 1 }
        try action()
    }
}

private struct StubPasteError: Error, Equatable {}

@Suite
struct TextInserterTests {
    @Test @MainActor
    func insertSnapshotsWritesPostsCmdVAndRestoresPreviousClipboard() async throws {
        let originalItems: [[NSPasteboard.PasteboardType: Data]] = [
            [
                .string: Data("original plain text".utf8),
                .html: Data("<b>original html</b>".utf8),
            ],
            [
                .rtf: Data("{\\rtf1 original}".utf8),
            ],
        ]
        let pasteboard = FakePasteboard(initialItems: originalItems)
        let textDuringPost = LockedBox<String?>(nil)
        let poster = FakePasteKeyPoster {
            textDuringPost.set(pasteboard.items.first?[.string].flatMap { String(data: $0, encoding: .utf8) })
        }
        let inserter = TextInserter(
            pasteboard: pasteboard,
            keyPoster: poster,
            restoreDelayNanoseconds: 10_000_000
        )

        try await inserter.insert("hello from yap")

        #expect(poster.postCount == 1)
        #expect(textDuringPost.get() == "hello from yap")
        #expect(pasteboard.writtenStrings == ["hello from yap"])
        #expect(pasteboard.restoreCallCount == 1)
        #expect(pasteboard.items == originalItems)
        #expect(pasteboard.lastRestoredSnapshot == originalItems)
    }

    @Test @MainActor
    func insertDoesNotRestoreIfUserCopiedNewContentDuringDelay() async throws {
        let originalItems: [[NSPasteboard.PasteboardType: Data]] = [
            [.string: Data("before dictation".utf8)],
        ]
        let pasteboard = FakePasteboard(initialItems: originalItems)
        let poster = FakePasteKeyPoster {
            pasteboard.simulateUserCopy("new user text")
        }
        let inserter = TextInserter(
            pasteboard: pasteboard,
            keyPoster: poster,
            restoreDelayNanoseconds: 10_000_000
        )

        try await inserter.insert("dictated text")

        #expect(poster.postCount == 1)
        #expect(pasteboard.restoreCallCount == 0)
        #expect(pasteboard.items == [[.string: Data("new user text".utf8)]])
    }

    @Test @MainActor
    func insertRestoresClipboardWhenPostCommandVThrows() async {
        let originalItems: [[NSPasteboard.PasteboardType: Data]] = [
            [.string: Data("keep me".utf8)],
        ]
        let pasteboard = FakePasteboard(initialItems: originalItems)
        let poster = FakePasteKeyPoster {
            throw StubPasteError()
        }
        let inserter = TextInserter(
            pasteboard: pasteboard,
            keyPoster: poster,
            restoreDelayNanoseconds: 10_000_000
        )

        await #expect(throws: StubPasteError.self) {
            try await inserter.insert("transient transcript")
        }

        #expect(pasteboard.restoreCallCount == 1)
        #expect(pasteboard.items == originalItems)
    }

    @Test @MainActor
    func insertRestoresEmptyClipboardWhenPreviouslyEmpty() async throws {
        let pasteboard = FakePasteboard(initialItems: [])
        let poster = FakePasteKeyPoster()
        let inserter = TextInserter(
            pasteboard: pasteboard,
            keyPoster: poster,
            restoreDelayNanoseconds: 10_000_000
        )

        try await inserter.insert("dictated into empty clipboard")

        #expect(pasteboard.restoreCallCount == 1)
        #expect(pasteboard.items.isEmpty)
    }

    @Test @MainActor
    func overlappingInsertsSerializeInOrderAndRestoreOriginalClipboard() async throws {
        let originalItems: [[NSPasteboard.PasteboardType: Data]] = [
            [.string: Data("user original clipboard".utf8)],
        ]
        let pasteboard = FakePasteboard(initialItems: originalItems)
        let firstPosted = AsyncStream<Void>.makeStream()
        let poster = FakePasteKeyPoster {
            let current = pasteboard.items.first?[.string].flatMap { String(data: $0, encoding: .utf8) } ?? "<empty>"
            pasteboard.recordEvent("post:\(current)")
            if current == "first transcript" {
                firstPosted.continuation.yield()
                firstPosted.continuation.finish()
            }
        }
        let inserter = TextInserter(
            pasteboard: pasteboard,
            keyPoster: poster,
            restoreDelayNanoseconds: 60_000_000
        )

        let firstInsert = Task { @MainActor in
            try await inserter.insert("first transcript")
        }

        var iterator = firstPosted.stream.makeAsyncIterator()
        await iterator.next()

        #expect(pasteboard.restoreCallCount == 0)
        #expect(pasteboard.items == [[.string: Data("first transcript".utf8)]])

        let secondInsert = Task { @MainActor in
            try await inserter.insert("second transcript")
        }

        try await firstInsert.value
        try await secondInsert.value

        #expect(poster.postCount == 2)
        #expect(pasteboard.writtenStrings == ["first transcript", "second transcript"])
        #expect(pasteboard.timeline == [
            "write:first transcript",
            "post:first transcript",
            "restore:user original clipboard",
            "write:second transcript",
            "post:second transcript",
            "restore:user original clipboard",
        ])
        #expect(pasteboard.restoreCallCount == 2)
        #expect(pasteboard.items == originalItems)
        #expect(pasteboard.lastRestoredSnapshot == originalItems)
    }

    @Test
    func cgEventFlagsStripAlternateModifier() throws {
        let poster = CGEventPasteKeyPoster()
        let events = try poster.makeCommandVEvents()

        #expect(events.keyDown.type == .keyDown)
        #expect(events.keyUp.type == .keyUp)
        #expect(events.keyDown.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V))
        #expect(events.keyUp.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V))

        for event in [events.keyDown, events.keyUp] {
            #expect(event.flags == .maskCommand)
            #expect(!event.flags.contains(.maskAlternate))
            #expect(!event.flags.contains(.maskControl))
            #expect(!event.flags.contains(.maskShift))
        }
    }
}
