import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

public protocol PasteboardAccessing: AnyObject {
    var changeCount: Int { get }
    func snapshot() -> [[NSPasteboard.PasteboardType: Data]]
    func writeString(_ text: String)
    func restore(_ snapshot: [[NSPasteboard.PasteboardType: Data]])
}

public protocol PasteKeyPosting: Sendable {
    func postCommandV() throws
}

public protocol TextInserting: Sendable {
    func insert(_ text: String) async throws
}

public enum TextInserterError: Error, LocalizedError, Equatable, Sendable {
    case eventCreationFailed

    public var errorDescription: String? {
        switch self {
        case .eventCreationFailed:
            return "Failed to create synthetic Cmd+V keyboard events."
        }
    }
}

public final class SystemPasteboard: PasteboardAccessing {
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int {
        pasteboard.changeCount
    }

    public func snapshot() -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pasteboard.pasteboardItems else {
            return []
        }
        return items.compactMap { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    entry[type] = data
                }
            }
            return entry.isEmpty ? nil : entry
        }
    }

    public func writeString(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    public func restore(_ snapshot: [[NSPasteboard.PasteboardType: Data]]) {
        pasteboard.clearContents()
        guard !snapshot.isEmpty else {
            return
        }
        let items = snapshot.map { entry -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in entry {
                item.setData(data, forType: type)
            }
            return item
        }
        _ = pasteboard.writeObjects(items)
    }
}

public struct CGEventPasteKeyPoster: PasteKeyPosting {
    public init() {}

    public func makeCommandVEvents() throws -> (keyDown: CGEvent, keyUp: CGEvent) {
        guard
            let keyDown = CGEvent(
                keyboardEventSource: nil,
                virtualKey: CGKeyCode(kVK_ANSI_V),
                keyDown: true
            ),
            let keyUp = CGEvent(
                keyboardEventSource: nil,
                virtualKey: CGKeyCode(kVK_ANSI_V),
                keyDown: false
            )
        else {
            throw TextInserterError.eventCreationFailed
        }

        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        return (keyDown, keyUp)
    }

    public func postCommandV() throws {
        let events = try makeCommandVEvents()
        events.keyDown.post(tap: .cgAnnotatedSessionEventTap)
        events.keyUp.post(tap: .cgAnnotatedSessionEventTap)
    }
}

@MainActor
public final class TextInserter: TextInserting {
    public static let defaultRestoreDelayNanoseconds: UInt64 = 250_000_000

    private let pasteboard: any PasteboardAccessing
    private let keyPoster: any PasteKeyPosting
    private let restoreDelayNanoseconds: UInt64
    private var inFlightInsert: Task<Void, Never>?

    public init(
        pasteboard: any PasteboardAccessing = SystemPasteboard(),
        keyPoster: any PasteKeyPosting = CGEventPasteKeyPoster(),
        restoreDelayNanoseconds: UInt64 = defaultRestoreDelayNanoseconds
    ) {
        self.pasteboard = pasteboard
        self.keyPoster = keyPoster
        self.restoreDelayNanoseconds = restoreDelayNanoseconds
    }

    public func insert(_ text: String) async throws {
        let previousInsert = inFlightInsert
        let task = Task<Void, Error> { @MainActor [self] in
            if let previousInsert {
                await previousInsert.value
            }
            try await self.performInsert(text)
        }
        let tail = Task<Void, Never> { @MainActor in
            _ = try? await task.value
        }
        inFlightInsert = tail
        defer {
            if inFlightInsert == tail {
                inFlightInsert = nil
            }
        }
        try await task.value
    }

    private func performInsert(_ text: String) async throws {
        let previousSnapshot = pasteboard.snapshot()
        pasteboard.writeString(text)
        let writtenChangeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == writtenChangeCount {
                pasteboard.restore(previousSnapshot)
            }
        }

        try keyPoster.postCommandV()
        if restoreDelayNanoseconds > 0 {
            try await Task.sleep(nanoseconds: restoreDelayNanoseconds)
        }
    }
}
