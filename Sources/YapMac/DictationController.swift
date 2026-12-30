import Combine
import Dispatch
import Foundation
import YapEngine

public enum DictationState: Equatable, Sendable {
    case idle
    case listening(committedText: String, partialText: String, audioLevel: Float)
    case finalizing
    case cancelled(reason: String)
    case error(message: String)

    public var isActiveSession: Bool {
        switch self {
        case .listening, .finalizing:
            return true
        case .idle, .cancelled, .error:
            return false
        }
    }
}

public protocol DictationSessioning: Sendable {
    func push(pcm16kMono: [Float]) -> [StreamEvent]
    func finish() -> [StreamEvent]
}

extension YapSession: DictationSessioning {}

private final class ActiveDictationSession: @unchecked Sendable {
    private enum Phase {
        case listening
        case finalizing
        case cancelled
    }

    let id: UInt64
    private let engine: any DictationSessioning
    private let voiceAnalyzer = VoiceAnalyzer()
    private let lock = NSLock()
    private var phase: Phase = .listening
    private var builder = TranscriptBuilder()

    init(id: UInt64, engine: any DictationSessioning) {
        self.id = id
        self.engine = engine
    }

    func enqueueAudio(
        samples: [Float],
        level: Float,
        on queue: DispatchQueue,
        onTelemetry: @escaping @Sendable (VoiceTelemetry) -> Void,
        onSnapshot: @escaping @Sendable (String, String, Float) -> Void
    ) {
        lock.lock()
        guard phase == .listening else {
            lock.unlock()
            return
        }
        queue.async { [self] in
            guard !isCancelled() else { return }
            let events = engine.push(pcm16kMono: samples)
            guard !events.isEmpty else { return }
            let snapshot = applyOnQueue(events)
            guard !isCancelled() else { return }
            onSnapshot(snapshot.committedText, snapshot.partialText, level)
        }
        lock.unlock()

        let telemetry = voiceAnalyzer.analyze(samples: samples, fallbackRMS: level)
        guard isListening() else { return }
        onTelemetry(telemetry)
    }

    func beginFinalizing(
        on queue: DispatchQueue,
        onComplete: @escaping @Sendable (String) -> Void
    ) -> Bool {
        lock.lock()
        guard phase == .listening else {
            lock.unlock()
            return false
        }
        phase = .finalizing
        queue.async { [self] in
            guard !isCancelled() else { return }
            let events = engine.finish()
            let snapshot = applyOnQueue(events)
            guard !isCancelled() else { return }
            onComplete(snapshot.committedText)
        }
        lock.unlock()
        return true
    }

    func markCancelled() {
        lock.withLock {
            phase = .cancelled
        }
    }

    func isCancelled() -> Bool {
        lock.withLock { phase == .cancelled }
    }

    func isListening() -> Bool {
        lock.withLock { phase == .listening }
    }

    private func applyOnQueue(_ events: [StreamEvent]) -> (committedText: String, partialText: String) {
        for event in events {
            builder.apply(event)
        }
        return (
            committedText: builder.committedText,
            partialText: TranscriptBuilder.joinWords(builder.openWords + builder.tailWords)
        )
    }
}

@MainActor
public final class DictationController: ObservableObject {
    public static let defaultTransientResetDelayNanoseconds: UInt64 = 900_000_000

    @Published public private(set) var state: DictationState = .idle
    public var onStateChange: ((DictationState) -> Void)?
    public var onAudioTelemetry: ((VoiceTelemetry) -> Void)?

    private let permissions: any PermissionChecking
    private let audioCapture: any AudioCapturing
    private let textInserter: any TextInserting
    private let sessionFactory: @Sendable () throws -> any DictationSessioning
    private let transientResetDelayNanoseconds: UInt64
    private let sessionQueue = DispatchQueue(label: "yap.mac.dictation.session", qos: .userInitiated)

    private var nextSessionID: UInt64 = 0
    private var activeSession: ActiveDictationSession?
    private var stateEpoch: UInt64 = 0
    private var resetTask: Task<Void, Never>?

    public init(
        permissions: any PermissionChecking,
        audioCapture: any AudioCapturing,
        textInserter: any TextInserting,
        sessionFactory: @escaping @Sendable () throws -> any DictationSessioning,
        transientResetDelayNanoseconds: UInt64 = defaultTransientResetDelayNanoseconds
    ) {
        self.permissions = permissions
        self.audioCapture = audioCapture
        self.textInserter = textInserter
        self.sessionFactory = sessionFactory
        self.transientResetDelayNanoseconds = transientResetDelayNanoseconds
    }

    public convenience init(
        models: YapModels,
        language: String,
        permissions: any PermissionChecking = PermissionService(),
        audioCapture: any AudioCapturing = MicCapture(),
        textInserter: any TextInserting = TextInserter(),
        transientResetDelayNanoseconds: UInt64 = defaultTransientResetDelayNanoseconds
    ) {
        self.init(
            permissions: permissions,
            audioCapture: audioCapture,
            textInserter: textInserter,
            sessionFactory: {
                try YapSession(models: models, language: language)
            },
            transientResetDelayNanoseconds: transientResetDelayNanoseconds
        )
    }

    public func handle(_ action: HotkeyAction) {
        switch action {
        case .none:
            break
        case .start:
            start()
        case .stop:
            stop()
        case .cancel:
            cancel()
        }
    }

    public func start() {
        switch state {
        case .listening, .finalizing:
            return
        case .idle, .cancelled, .error:
            break
        }

        cancelPendingReset()

        if let errorMessage = permissionErrorMessage() {
            setTransientError(errorMessage)
            return
        }

        let engine: any DictationSessioning
        do {
            engine = try sessionFactory()
        } catch {
            setTransientError("Failed to start transcription session: \(error.localizedDescription)")
            return
        }

        nextSessionID += 1
        let session = ActiveDictationSession(id: nextSessionID, engine: engine)
        activeSession = session

        let queue = sessionQueue
        let onTelemetry: @Sendable (VoiceTelemetry) -> Void = { [weak self] telemetry in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.activeSession?.id == session.id,
                          session.isListening(),
                          case .listening = self.state
                    else {
                        return
                    }
                    self.onAudioTelemetry?(telemetry)
                }
            }
        }
        let onSnapshot: @Sendable (String, String, Float) -> Void = { [weak self] committed, partial, audioLevel in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self,
                          self.activeSession?.id == session.id,
                          !session.isCancelled(),
                          case .listening = self.state
                    else {
                        return
                    }
                    self.setState(.listening(committedText: committed, partialText: partial, audioLevel: audioLevel))
                }
            }
        }
        do {
            try audioCapture.start { samples, level in
                session.enqueueAudio(
                    samples: samples,
                    level: level,
                    on: queue,
                    onTelemetry: onTelemetry,
                    onSnapshot: onSnapshot
                )
            }
        } catch {
            session.markCancelled()
            activeSession = nil
            setTransientError("Failed to start microphone capture: \(error.localizedDescription)")
            return
        }

        setState(.listening(committedText: "", partialText: "", audioLevel: 0))
    }

    public func stop() {
        guard case .listening = state, let session = activeSession else {
            return
        }

        audioCapture.stop()
        let startedFinalizing = session.beginFinalizing(on: sessionQueue) { [weak self] committedText in
            Task { @MainActor [weak self] in
                await self?.completeFinalization(session: session, rawText: committedText)
            }
        }
        guard startedFinalizing else {
            return
        }
        setState(.finalizing)
    }

    public func cancel(reason: String = "Cancelled") {
        switch state {
        case .listening, .finalizing:
            break
        case .idle, .cancelled, .error:
            return
        }

        audioCapture.stop()
        activeSession?.markCancelled()
        activeSession = nil
        cancelPendingReset()
        setState(.cancelled(reason: reason))
        scheduleReset()
    }

    private func completeFinalization(session: ActiveDictationSession, rawText: String) async {
        guard activeSession?.id == session.id, !session.isCancelled() else {
            return
        }

        let finalText = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalText.isEmpty else {
            activeSession = nil
            setState(.idle)
            return
        }

        do {
            try await textInserter.insert(finalText)
            guard activeSession?.id == session.id, !session.isCancelled() else {
                return
            }
            activeSession = nil
            setState(.idle)
        } catch {
            guard activeSession?.id == session.id, !session.isCancelled() else {
                return
            }
            activeSession = nil
            setTransientError("Failed to insert transcript: \(error.localizedDescription)")
        }
    }

    private func permissionErrorMessage() -> String? {
        let status = permissions.status()
        if !status.microphoneGranted && !status.accessibilityGranted {
            return "Microphone and Accessibility permissions are required. Enable Yap in System Settings → Privacy & Security."
        }
        if !status.accessibilityGranted {
            return "Accessibility permission is required to paste text. Enable Yap in System Settings → Privacy & Security → Accessibility."
        }
        if !status.microphoneGranted {
            return "Microphone permission is required to record audio. Enable Yap in System Settings → Privacy & Security → Microphone."
        }
        return nil
    }

    private func setTransientError(_ message: String) {
        cancelPendingReset()
        setState(.error(message: message))
        scheduleReset()
    }

    private func setState(_ newState: DictationState) {
        guard state != newState else { return }
        state = newState
        onStateChange?(newState)
    }

    private func cancelPendingReset() {
        stateEpoch += 1
        resetTask?.cancel()
        resetTask = nil
    }

    private func scheduleReset() {
        guard transientResetDelayNanoseconds > 0 else {
            setState(.idle)
            return
        }

        let epoch = stateEpoch
        let delay = transientResetDelayNanoseconds
        resetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.stateEpoch == epoch else {
                return
            }
            self.resetTask = nil
            self.setState(.idle)
        }
    }
}
