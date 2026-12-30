import ApplicationServices
import Carbon.HIToolbox
import Foundation
import IOKit.hidsystem
import Testing
import YapEngine
@testable import YapMac

private struct FakePermissions: PermissionChecking {
    let currentStatus: PermissionStatus

    func status() -> PermissionStatus {
        currentStatus
    }

    func requestMicrophone() async -> Bool {
        currentStatus.microphoneGranted
    }

    func openMicrophoneSettings() {}

    func openAccessibilitySettings() {}
}

private final class FakeAudioCapture: AudioCapturing {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var callback: (@Sendable ([Float], Float) -> Void)?

    func start(onSamples: @escaping @Sendable ([Float], Float) -> Void) throws {
        startCount += 1
        callback = onSamples
    }

    func stop() {
        stopCount += 1
    }

    func emit(samples: [Float], level: Float) {
        callback?(samples, level)
    }
}

private final class FakeTextInserter: TextInserting, @unchecked Sendable {
    private let lock = NSLock()
    private var _insertedTexts: [String] = []

    var insertedTexts: [String] {
        lock.withLock { _insertedTexts }
    }

    func insert(_ text: String) async throws {
        lock.withLock { _insertedTexts.append(text) }
    }
}

private final class FakeDictationSession: DictationSessioning, @unchecked Sendable {
    private let lock = NSLock()
    private var _pushedChunks: [[Float]] = []
    private var _finishCount = 0
    private let onPush: @Sendable (Int, [Float]) -> [StreamEvent]
    private let onFinish: @Sendable () -> [StreamEvent]

    init(
        onPush: @escaping @Sendable (Int, [Float]) -> [StreamEvent] = { _, _ in [] },
        onFinish: @escaping @Sendable () -> [StreamEvent] = { [] }
    ) {
        self.onPush = onPush
        self.onFinish = onFinish
    }

    var pushedChunks: [[Float]] {
        lock.withLock { _pushedChunks }
    }

    var finishCount: Int {
        lock.withLock { _finishCount }
    }

    func push(pcm16kMono: [Float]) -> [StreamEvent] {
        let index = lock.withLock { () -> Int in
            let current = _pushedChunks.count
            _pushedChunks.append(pcm16kMono)
            return current
        }
        return onPush(index, pcm16kMono)
    }

    func finish() -> [StreamEvent] {
        lock.withLock { _finishCount += 1 }
        return onFinish()
    }
}

private final class SessionCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    var count: Int {
        lock.withLock { _count }
    }

    func increment() {
        lock.withLock { _count += 1 }
    }
}

@MainActor
private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = DispatchTime.now().uptimeNanoseconds + timeoutNanoseconds
    while !condition() {
        if DispatchTime.now().uptimeNanoseconds >= deadline {
            return false
        }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return true
}

@Suite
struct DictationControllerTests {
    @Test @MainActor
    func happyPathStreamsPartialsFinalizesAndInsertsText() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let session = FakeDictationSession(
            onPush: { index, _ in
                if index == 0 {
                    return [.partial(open: [Word(text: "hel", start: 0, end: 0.2)], tail: [])]
                }
                return [
                    .commit(words: [Word(text: "hello", start: 0, end: 0.4)]),
                    .partial(open: [Word(text: "wor", start: 0.4, end: 0.6)], tail: []),
                ]
            },
            onFinish: {
                [.replace(words: [
                    Word(text: "hello", start: 0, end: 0.4),
                    Word(text: "world", start: 0.4, end: 0.8),
                ])]
            }
        )
        var transitions: [DictationState] = []
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { session },
            transientResetDelayNanoseconds: 10_000_000
        )
        transitions.append(controller.state)
        controller.onStateChange = { transitions.append($0) }

        controller.handle(.start)
        #expect(audio.startCount == 1)
        #expect(controller.state == .listening(committedText: "", partialText: "", audioLevel: 0))

        audio.emit(samples: [0.1, 0.2], level: 0.35)
        let sawFirstPartial = await waitUntil {
            controller.state == .listening(committedText: "", partialText: "hel", audioLevel: 0.35)
        }
        #expect(sawFirstPartial)

        audio.emit(samples: [0.3, 0.4], level: 0.5)
        let sawSecondPartial = await waitUntil {
            controller.state == .listening(committedText: "hello", partialText: "wor", audioLevel: 0.5)
        }
        #expect(sawSecondPartial)

        controller.handle(.stop)
        #expect(audio.stopCount == 1)
        #expect(controller.state == .finalizing)

        let returnedIdle = await waitUntil {
            controller.state == .idle && !inserter.insertedTexts.isEmpty
        }
        #expect(returnedIdle)
        #expect(session.finishCount == 1)
        #expect(inserter.insertedTexts == ["hello world"])
        #expect(transitions.first == .idle)
        #expect(transitions.contains(.listening(committedText: "", partialText: "hel", audioLevel: 0.35)))
        #expect(transitions.contains(.listening(committedText: "hello", partialText: "wor", audioLevel: 0.5)))
        #expect(transitions.contains(.finalizing))
        #expect(transitions.last == .idle)
    }

    @Test @MainActor
    func silenceOnlyProducesNoInsert() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let session = FakeDictationSession()
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { session },
            transientResetDelayNanoseconds: 10_000_000
        )

        controller.handle(.start)
        audio.emit(samples: [0, 0, 0], level: 0)
        controller.handle(.stop)

        let finished = await waitUntil {
            controller.state == .idle && session.finishCount == 1
        }
        #expect(finished)
        #expect(inserter.insertedTexts.isEmpty)
    }

    @Test @MainActor
    func cancelAbortsSessionAndDoesNotInsert() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let session = FakeDictationSession(
            onPush: { _, _ in
                [.partial(open: [Word(text: "draft", start: 0, end: 0.3)], tail: [])]
            },
            onFinish: {
                [.commit(words: [Word(text: "should not insert", start: 0, end: 0.5)])]
            }
        )
        var transitions: [DictationState] = []
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { session },
            transientResetDelayNanoseconds: 10_000_000
        )
        controller.onStateChange = { transitions.append($0) }

        controller.handle(.start)
        audio.emit(samples: [0.2], level: 0.4)
        let sawPartial = await waitUntil {
            if case .listening(_, let partial, _) = controller.state {
                return partial == "draft"
            }
            return false
        }
        #expect(sawPartial)

        controller.handle(.cancel(swallowKey: true))
        #expect(audio.stopCount == 1)
        guard case .cancelled = controller.state else {
            Issue.record("Expected .cancelled immediately after cancel, got \(controller.state)")
            return
        }

        audio.emit(samples: [0.9, 0.9], level: 0.9)

        let resetToIdle = await waitUntil {
            controller.state == .idle
        }
        #expect(resetToIdle)
        #expect(session.pushedChunks.count == 1)
        #expect(session.finishCount == 0)
        #expect(inserter.insertedTexts.isEmpty)
        #expect(transitions.contains {
            if case .cancelled = $0 { return true }
            return false
        })
        #expect(transitions.last == .idle)
    }

    @Test @MainActor
    func lateAudioAfterStopIsIgnoredAndDoesNotRaceFinish() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let session = FakeDictationSession(
            onPush: { _, _ in
                [.commit(words: [Word(text: "one", start: 0, end: 0.2)])]
            },
            onFinish: {
                [.commit(words: [Word(text: "two", start: 0.2, end: 0.4)])]
            }
        )
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { session },
            transientResetDelayNanoseconds: 10_000_000
        )

        controller.handle(.start)
        audio.emit(samples: [0.1], level: 0.2)
        controller.handle(.stop)
        audio.emit(samples: [0.9], level: 0.9)

        let done = await waitUntil {
            controller.state == .idle && session.finishCount == 1
        }
        #expect(done)
        #expect(session.pushedChunks.count == 1)
        #expect(inserter.insertedTexts == ["one two"])
    }

    @Test @MainActor
    func missingPermissionsSurfacesActionableError() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let factoryCount = SessionCounter()
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: false)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: {
                factoryCount.increment()
                return FakeDictationSession()
            },
            transientResetDelayNanoseconds: 10_000_000
        )

        controller.handle(.start)

        guard case .error(let message) = controller.state else {
            Issue.record("Expected .error state, got \(controller.state)")
            return
        }
        #expect(message.localizedCaseInsensitiveContains("Accessibility"))
        #expect(audio.startCount == 0)
        #expect(factoryCount.count == 0)
        #expect(inserter.insertedTexts.isEmpty)

        let resetToIdle = await waitUntil {
            controller.state == .idle
        }
        #expect(resetToIdle)
    }

    @Test @MainActor
    func startingNewSessionDuringCancelledBannerCancelsAutoReset() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { FakeDictationSession() },
            transientResetDelayNanoseconds: 20_000_000
        )

        controller.handle(.start)
        controller.handle(.cancel(swallowKey: true))
        guard case .cancelled = controller.state else {
            Issue.record("Expected .cancelled state, got \(controller.state)")
            return
        }

        controller.handle(.start)
        try? await Task.sleep(nanoseconds: 50_000_000)

        #expect(controller.state == .listening(committedText: "", partialText: "", audioLevel: 0))
        #expect(audio.startCount == 2)
    }

    @Test @MainActor
    func toggleStartFailureResetsHotkeyMonitorAndDoesNotSwallowEscape() {
        @MainActor
        final class MonitorBox {
            var monitor: HotkeyMonitor?
        }

        let failingController = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: false, accessibilityGranted: true)),
            audioCapture: FakeAudioCapture(),
            textInserter: FakeTextInserter(),
            sessionFactory: { FakeDictationSession() },
            transientResetDelayNanoseconds: 10_000_000
        )
        let failingBox = MonitorBox()
        var failingActions: [HotkeyAction] = []
        let failingMonitor = HotkeyMonitor(
            preset: .rightOption,
            triggerMode: .toggle,
            onAction: { action in
                failingActions.append(action)
                failingBox.monitor?.dispatch(action, to: failingController)
            }
        )
        failingBox.monitor = failingMonitor

        let rightAlt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
        #expect(failingMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: rightAlt) == false)
        #expect(failingMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: []) == false)
        #expect(failingActions == [.start])
        guard case .error = failingController.state else {
            Issue.record("Expected .error after failed start, got \(failingController.state)")
            return
        }
        #expect(failingMonitor.handleEvent(type: .keyDown, keyCode: kVK_Escape, flags: []) == false)
        #expect(failingActions == [.start])

        let activeController = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: FakeAudioCapture(),
            textInserter: FakeTextInserter(),
            sessionFactory: { FakeDictationSession() },
            transientResetDelayNanoseconds: 10_000_000
        )
        let activeBox = MonitorBox()
        var activeActions: [HotkeyAction] = []
        let activeMonitor = HotkeyMonitor(
            preset: .rightOption,
            triggerMode: .toggle,
            onAction: { action in
                activeActions.append(action)
                activeBox.monitor?.dispatch(action, to: activeController)
            }
        )
        activeBox.monitor = activeMonitor

        #expect(activeMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: rightAlt) == false)
        #expect(activeMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: []) == false)
        #expect(activeController.state.isActiveSession)
        #expect(activeMonitor.handleEvent(type: .keyDown, keyCode: kVK_Escape, flags: []) == true)
        #expect(activeActions == [.start, .cancel(swallowKey: true)])
    }

    @Test @MainActor
    func audioTelemetryDeliversImmediatelyEvenWhileEnginePushBlocks() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let pushStarted = DispatchSemaphore(value: 0)
        let allowPushFinish = DispatchSemaphore(value: 0)

        let session = FakeDictationSession(
            onPush: { _, _ in
                pushStarted.signal()
                allowPushFinish.wait()
                return [.partial(open: [Word(text: "delayed", start: 0, end: 0.3)], tail: [])]
            }
        )

        var receivedTelemetry: [VoiceTelemetry] = []
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { session },
            transientResetDelayNanoseconds: 10_000_000
        )
        controller.onAudioTelemetry = { telemetry in
            receivedTelemetry.append(telemetry)
        }

        controller.handle(.start)

        // 60 ms 200 Hz voiced wave (3 x 20ms frames)
        let tone: [Float] = (0..<960).map { index in
            let t = Double(index) / 16_000.0
            return 0.09 * Float(sin(2.0 * .pi * 200.0 * t))
        }
        audio.emit(samples: tone, level: 0.064)

        let gotTelemetryWhileBlocked = await waitUntil(timeoutNanoseconds: 500_000_000) {
            !receivedTelemetry.isEmpty
        }
        #expect(gotTelemetryWhileBlocked)
        #expect(receivedTelemetry[0].frames.count == 3)
        #expect(receivedTelemetry[0].latestFrame.level > 0.45)
        #expect(abs(receivedTelemetry[0].latestFrame.pitchHz - 200) < 12)
        // Partial transcript should NOT have arrived yet because engine.push is still blocked
        #expect(controller.state == .listening(committedText: "", partialText: "", audioLevel: 0))

        allowPushFinish.signal()
        let sawDelayedPartial = await waitUntil {
            if case .listening(_, let partial, _) = controller.state {
                return partial == "delayed"
            }
            return false
        }
        #expect(sawDelayedPartial)

        controller.handle(.cancel(swallowKey: true))
        let countAfterCancel = receivedTelemetry.count
        audio.emit(samples: tone, level: 0.09)
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(receivedTelemetry.count == countAfterCancel)
        _ = pushStarted
    }

    @Test @MainActor
    func emptyEnginePushEventsDoNotChurnDictationStateWhileStreamingAudioTelemetry() async {
        let audio = FakeAudioCapture()
        let inserter = FakeTextInserter()
        let session = FakeDictationSession(onPush: { _, _ in [] })

        var stateChanges = 0
        var telemetryCount = 0
        let controller = DictationController(
            permissions: FakePermissions(currentStatus: PermissionStatus(microphoneGranted: true, accessibilityGranted: true)),
            audioCapture: audio,
            textInserter: inserter,
            sessionFactory: { session },
            transientResetDelayNanoseconds: 10_000_000
        )
        controller.onStateChange = { _ in stateChanges += 1 }
        controller.onAudioTelemetry = { _ in telemetryCount += 1 }

        controller.handle(.start)
        #expect(stateChanges == 1)

        // Stream 20 rapid 10ms audio packets with varying RMS but zero transcript events
        for i in 1...20 {
            let amp = Float(i) * 0.004
            audio.emit(samples: [Float](repeating: amp, count: 170), level: amp)
        }

        let gotAllTelemetry = await waitUntil {
            telemetryCount == 20 && session.pushedChunks.count == 20
        }
        #expect(gotAllTelemetry)
        // Give any spurious main-queue snapshot dispatches time to land
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(stateChanges == 1)

        controller.handle(.cancel(swallowKey: true))
    }
}
