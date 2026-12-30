import ApplicationServices
import Carbon.HIToolbox
import Dispatch
import Foundation
import IOKit.hidsystem

public enum HotkeyMonitorMode: Equatable, Sendable {
    case inactive
    case activeTap
    case listenOnlyTap

    public var isActive: Bool {
        self != .inactive
    }
}

struct TapEventResult: Equatable, Sendable {
    let action: HotkeyAction
    let shouldSwallow: Bool
    let shouldReenableTap: Bool
    let trippedTimeoutBreaker: Bool
}

struct ModifierKeyTracker: Sendable {
    private struct Descriptor: Sendable {
        let aggregateFlag: CGEventFlags
        let keyMask: UInt64?
        let familyMask: UInt64
    }

    private static let altFamilyMask = UInt64(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK)
    private static let commandFamilyMask = UInt64(NX_DEVICELCMDKEYMASK | NX_DEVICERCMDKEYMASK)
    private static let controlFamilyMask = UInt64(NX_DEVICELCTLKEYMASK | NX_DEVICERCTLKEYMASK)
    private static let shiftFamilyMask = UInt64(NX_DEVICELSHIFTKEYMASK | NX_DEVICERSHIFTKEYMASK)

    private static let descriptors: [Int: Descriptor] = [
        kVK_Option: Descriptor(
            aggregateFlag: .maskAlternate,
            keyMask: UInt64(NX_DEVICELALTKEYMASK),
            familyMask: altFamilyMask
        ),
        kVK_RightOption: Descriptor(
            aggregateFlag: .maskAlternate,
            keyMask: UInt64(NX_DEVICERALTKEYMASK),
            familyMask: altFamilyMask
        ),
        kVK_Command: Descriptor(
            aggregateFlag: .maskCommand,
            keyMask: UInt64(NX_DEVICELCMDKEYMASK),
            familyMask: commandFamilyMask
        ),
        kVK_RightCommand: Descriptor(
            aggregateFlag: .maskCommand,
            keyMask: UInt64(NX_DEVICERCMDKEYMASK),
            familyMask: commandFamilyMask
        ),
        kVK_Control: Descriptor(
            aggregateFlag: .maskControl,
            keyMask: UInt64(NX_DEVICELCTLKEYMASK),
            familyMask: controlFamilyMask
        ),
        kVK_RightControl: Descriptor(
            aggregateFlag: .maskControl,
            keyMask: UInt64(NX_DEVICERCTLKEYMASK),
            familyMask: controlFamilyMask
        ),
        kVK_Shift: Descriptor(
            aggregateFlag: .maskShift,
            keyMask: UInt64(NX_DEVICELSHIFTKEYMASK),
            familyMask: shiftFamilyMask
        ),
        kVK_RightShift: Descriptor(
            aggregateFlag: .maskShift,
            keyMask: UInt64(NX_DEVICERSHIFTKEYMASK),
            familyMask: shiftFamilyMask
        ),
        kVK_CapsLock: Descriptor(aggregateFlag: .maskAlphaShift, keyMask: nil, familyMask: 0),
        kVK_Function: Descriptor(aggregateFlag: .maskSecondaryFn, keyMask: nil, familyMask: 0),
    ]

    private(set) var pressedKeyCodes: Set<Int> = []

    mutating func handleFlagsChanged(keyCode: Int, flags: CGEventFlags) -> Bool? {
        guard let descriptor = Self.descriptors[keyCode] else {
            return nil
        }

        if !flags.contains(descriptor.aggregateFlag) {
            pressedKeyCodes = pressedKeyCodes.filter {
                Self.descriptors[$0]?.aggregateFlag != descriptor.aggregateFlag
            }
            return false
        }

        if let keyMask = descriptor.keyMask, (flags.rawValue & descriptor.familyMask) != 0 {
            for (candidateKeyCode, candidate) in Self.descriptors where candidate.familyMask == descriptor.familyMask {
                if let candidateMask = candidate.keyMask, (flags.rawValue & candidateMask) != 0 {
                    pressedKeyCodes.insert(candidateKeyCode)
                } else {
                    pressedKeyCodes.remove(candidateKeyCode)
                }
            }
            return (flags.rawValue & keyMask) != 0
        }

        if descriptor.keyMask == nil {
            pressedKeyCodes.insert(keyCode)
            return true
        }

        if pressedKeyCodes.contains(keyCode) {
            pressedKeyCodes.remove(keyCode)
            return false
        }

        pressedKeyCodes.insert(keyCode)
        return true
    }

    mutating func reconcile(with flags: CGEventFlags) {
        pressedKeyCodes.removeAll()
        for (keyCode, descriptor) in Self.descriptors where flags.contains(descriptor.aggregateFlag) {
            if let keyMask = descriptor.keyMask {
                if (flags.rawValue & descriptor.familyMask) != 0 && (flags.rawValue & keyMask) != 0 {
                    pressedKeyCodes.insert(keyCode)
                }
            } else {
                pressedKeyCodes.insert(keyCode)
            }
        }
    }

    mutating func reset() {
        pressedKeyCodes.removeAll()
    }

    static func isKeyPressed(keyCode: Int, in flags: CGEventFlags) -> Bool {
        guard let descriptor = descriptors[keyCode], flags.contains(descriptor.aggregateFlag) else {
            return false
        }
        if let keyMask = descriptor.keyMask, (flags.rawValue & descriptor.familyMask) != 0 {
            return (flags.rawValue & keyMask) != 0
        }
        return true
    }
}

private final class HotkeyTapCore: @unchecked Sendable {
    private static let timeoutWindowNanoseconds: UInt64 = 2_000_000_000
    private static let timeoutBreakerThreshold = 3

    private let lock = NSLock()
    private var modifierTracker = ModifierKeyTracker()
    private var stateMachine: HotkeyStateMachine
    private var timeoutTimestamps: [UInt64] = []
    private let flagsProvider: @Sendable () -> CGEventFlags
    private let clockNanoseconds: @Sendable () -> UInt64

    init(
        preset: HotkeyPreset,
        triggerMode: TriggerMode,
        flagsProvider: @escaping @Sendable () -> CGEventFlags,
        clockNanoseconds: @escaping @Sendable () -> UInt64
    ) {
        self.stateMachine = HotkeyStateMachine(preset: preset, triggerMode: triggerMode)
        self.flagsProvider = flagsProvider
        self.clockNanoseconds = clockNanoseconds
    }

    func updateConfiguration(preset: HotkeyPreset, triggerMode: TriggerMode) {
        lock.withLock {
            modifierTracker.reset()
            stateMachine.updateConfiguration(preset: preset, triggerMode: triggerMode)
            timeoutTimestamps.removeAll()
        }
    }

    func reset() {
        lock.withLock {
            modifierTracker.reset()
            stateMachine.reset()
            timeoutTimestamps.removeAll()
        }
    }

    func notifySessionStartedExternally() {
        lock.withLock {
            _ = stateMachine.handle(.sessionStartedExternally)
        }
    }

    func notifySessionEndedExternally() {
        lock.withLock {
            _ = stateMachine.handle(.sessionEndedExternally)
        }
    }

    func processTapEvent(type: CGEventType, keyCode: Int, flags: CGEventFlags) -> TapEventResult {
        switch type {
        case .tapDisabledByTimeout:
            let now = clockNanoseconds()
            let currentFlags = flagsProvider()
            return lock.withLock {
                let cutoff = now > Self.timeoutWindowNanoseconds ? now - Self.timeoutWindowNanoseconds : 0
                timeoutTimestamps.removeAll { $0 < cutoff }
                timeoutTimestamps.append(now)

                if timeoutTimestamps.count >= Self.timeoutBreakerThreshold {
                    modifierTracker.reset()
                    let action = stateMachine.reconcile(isHotkeyPressed: false)
                    return TapEventResult(
                        action: action,
                        shouldSwallow: false,
                        shouldReenableTap: false,
                        trippedTimeoutBreaker: true
                    )
                }

                modifierTracker.reconcile(with: currentFlags)
                let isHotkeyPressed = ModifierKeyTracker.isKeyPressed(
                    keyCode: stateMachine.preset.keyCode,
                    in: currentFlags
                )
                let action = stateMachine.reconcile(isHotkeyPressed: isHotkeyPressed)
                return TapEventResult(
                    action: action,
                    shouldSwallow: false,
                    shouldReenableTap: true,
                    trippedTimeoutBreaker: false
                )
            }

        case .tapDisabledByUserInput:
            let currentFlags = flagsProvider()
            return lock.withLock {
                modifierTracker.reconcile(with: currentFlags)
                let isHotkeyPressed = ModifierKeyTracker.isKeyPressed(
                    keyCode: stateMachine.preset.keyCode,
                    in: currentFlags
                )
                let action = stateMachine.reconcile(isHotkeyPressed: isHotkeyPressed)
                return TapEventResult(
                    action: action,
                    shouldSwallow: false,
                    shouldReenableTap: true,
                    trippedTimeoutBreaker: false
                )
            }

        case .flagsChanged:
            return lock.withLock {
                guard let isPressed = modifierTracker.handleFlagsChanged(keyCode: keyCode, flags: flags) else {
                    return TapEventResult(
                        action: .none,
                        shouldSwallow: false,
                        shouldReenableTap: false,
                        trippedTimeoutBreaker: false
                    )
                }
                let action = stateMachine.handle(.modifierChanged(keyCode: keyCode, isPressed: isPressed))
                return TapEventResult(
                    action: action,
                    shouldSwallow: false,
                    shouldReenableTap: false,
                    trippedTimeoutBreaker: false
                )
            }

        case .keyDown:
            return lock.withLock {
                let input: HotkeyInput = keyCode == kVK_Escape ? .escapePressed : .keyDown(keyCode: keyCode)
                let action = stateMachine.handle(input)
                let shouldSwallow: Bool
                if case .cancel(swallowKey: true) = action {
                    shouldSwallow = true
                } else {
                    shouldSwallow = false
                }
                return TapEventResult(
                    action: action,
                    shouldSwallow: shouldSwallow,
                    shouldReenableTap: false,
                    trippedTimeoutBreaker: false
                )
            }

        default:
            return TapEventResult(
                action: .none,
                shouldSwallow: false,
                shouldReenableTap: false,
                trippedTimeoutBreaker: false
            )
        }
    }
}

private final class TapCallbackContext: @unchecked Sendable {
    let core: HotkeyTapCore
    let runner: EventTapRunner
    let dispatchAction: @Sendable (HotkeyAction) -> Void
    let notifyTimeoutBreaker: @Sendable (String) -> Void
    private let lock = NSLock()
    private var tapPort: CFMachPort?
    private var tapRunLoop: CFRunLoop?

    init(
        core: HotkeyTapCore,
        runner: EventTapRunner,
        dispatchAction: @escaping @Sendable (HotkeyAction) -> Void,
        notifyTimeoutBreaker: @escaping @Sendable (String) -> Void
    ) {
        self.core = core
        self.runner = runner
        self.dispatchAction = dispatchAction
        self.notifyTimeoutBreaker = notifyTimeoutBreaker
    }

    func attach(tapPort: CFMachPort, runLoop: CFRunLoop) {
        lock.withLock {
            self.tapPort = tapPort
            self.tapRunLoop = runLoop
        }
    }

    func reenableTap() {
        let port = lock.withLock { tapPort }
        if let port {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    func tripBreakerAndStopTap() {
        let (port, runLoop) = lock.withLock { (tapPort, tapRunLoop) }
        if let port {
            CGEvent.tapEnable(tap: port, enable: false)
        }
        runner.markStoppedFromCallback()
        if let runLoop {
            CFRunLoopStop(runLoop)
        }
    }
}

private final class EventTapRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var activeMode: HotkeyMonitorMode = .inactive
    private var runLoop: CFRunLoop?
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var stopping = false

    var mode: HotkeyMonitorMode {
        lock.withLock { activeMode }
    }

    var isInstalled: Bool {
        lock.withLock { activeMode.isActive }
    }

    func start(
        core: HotkeyTapCore,
        dispatchAction: @escaping @Sendable (HotkeyAction) -> Void,
        notifyTimeoutBreaker: @escaping @Sendable (String) -> Void
    ) -> HotkeyMonitorMode {
        let currentMode = lock.withLock { activeMode }
        if currentMode.isActive {
            return currentMode
        }

        final class StartResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: HotkeyMonitorMode = .inactive
            func set(_ mode: HotkeyMonitorMode) { lock.withLock { value = mode } }
            func get() -> HotkeyMonitorMode { lock.withLock { value } }
        }

        let ready = DispatchSemaphore(value: 0)
        let startedMode = StartResultBox()

        let thread = Thread { [self] in
            let context = TapCallbackContext(
                core: core,
                runner: self,
                dispatchAction: dispatchAction,
                notifyTimeoutBreaker: notifyTimeoutBreaker
            )
            let userInfo = Unmanaged.passRetained(context).toOpaque()
            defer {
                Unmanaged<TapCallbackContext>.fromOpaque(userInfo).release()
            }

            let mask =
                (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
                | (CGEventMask(1) << CGEventType.keyDown.rawValue)

            let created: (CFMachPort, HotkeyMonitorMode)?
            if let defaultTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.eventTapCallback,
                userInfo: userInfo
            ) {
                created = (defaultTap, .activeTap)
            } else if CGPreflightListenEventAccess(),
                      let listenTap = CGEvent.tapCreate(
                          tap: .cgSessionEventTap,
                          place: .headInsertEventTap,
                          options: .listenOnly,
                          eventsOfInterest: mask,
                          callback: Self.eventTapCallback,
                          userInfo: userInfo
                      )
            {
                created = (listenTap, .listenOnlyTap)
            } else {
                created = nil
            }

            guard let (tap, mode) = created,
                  let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0),
                  let currentRunLoop = CFRunLoopGetCurrent()
            else {
                if let (tap, _) = created {
                    CFMachPortInvalidate(tap)
                }
                ready.signal()
                return
            }

            let shouldRun = self.lock.withLock { () -> Bool in
                guard !self.stopping else { return false }
                self.eventTap = tap
                self.runLoopSource = source
                self.runLoop = currentRunLoop
                self.activeMode = mode
                return true
            }

            guard shouldRun else {
                CFMachPortInvalidate(tap)
                ready.signal()
                return
            }

            context.attach(tapPort: tap, runLoop: currentRunLoop)
            CFRunLoopAddSource(currentRunLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)

            startedMode.set(mode)
            ready.signal()

            CFRunLoopRun()

            CGEvent.tapEnable(tap: tap, enable: false)
            CFRunLoopRemoveSource(currentRunLoop, source, .commonModes)
            CFMachPortInvalidate(tap)

            self.lock.withLock {
                if self.eventTap === tap {
                    self.eventTap = nil
                    self.runLoopSource = nil
                    self.runLoop = nil
                    self.activeMode = .inactive
                }
                self.stopping = false
            }
        }

        thread.name = "yap.hotkey.event-tap"
        thread.qualityOfService = .userInteractive
        thread.start()
        _ = ready.wait(timeout: .now() + .seconds(2))

        return startedMode.get()
    }

    func markStoppedFromCallback() {
        lock.withLock {
            activeMode = .inactive
        }
    }

    func stop() {
        let resources: (CFMachPort?, CFRunLoop?) = lock.withLock {
            stopping = true
            let current = (eventTap, runLoop)
            activeMode = .inactive
            return current
        }

        if let tap = resources.0 {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoop = resources.1 {
            CFRunLoopStop(runLoop)
        } else {
            lock.withLock { stopping = false }
        }
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }

        let context = Unmanaged<TapCallbackContext>.fromOpaque(userInfo).takeUnretainedValue()
        let keyCode: Int
        let flags: CGEventFlags
        if type == .flagsChanged || type == .keyDown {
            keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            flags = event.flags
        } else {
            keyCode = 0
            flags = []
        }

        let result = context.core.processTapEvent(type: type, keyCode: keyCode, flags: flags)

        if result.shouldReenableTap {
            context.reenableTap()
        } else if result.trippedTimeoutBreaker {
            context.tripBreakerAndStopTap()
            context.notifyTimeoutBreaker(
                "Hotkey listener paused after repeated macOS event-tap timeouts. Re-open Yap to retry."
            )
        }

        if result.action != .none {
            context.dispatchAction(result.action)
        }

        return result.shouldSwallow ? nil : Unmanaged.passUnretained(event)
    }
}

@MainActor
public final class HotkeyMonitor {
    public typealias ActionHandler = @MainActor (HotkeyAction) -> Void
    public typealias DisabledHandler = @MainActor (String) -> Void

    private let runner = EventTapRunner()
    private let core: HotkeyTapCore
    private let onAction: ActionHandler
    private let onTapDisabledPermanently: DisabledHandler?

    public init(
        preset: HotkeyPreset,
        triggerMode: TriggerMode,
        onTapDisabledPermanently: DisabledHandler? = nil,
        onAction: @escaping ActionHandler
    ) {
        self.core = HotkeyTapCore(
            preset: preset,
            triggerMode: triggerMode,
            flagsProvider: { CGEventSource.flagsState(.combinedSessionState) },
            clockNanoseconds: { DispatchTime.now().uptimeNanoseconds }
        )
        self.onTapDisabledPermanently = onTapDisabledPermanently
        self.onAction = onAction
    }

    init(
        preset: HotkeyPreset,
        triggerMode: TriggerMode,
        flagsProvider: @escaping @Sendable () -> CGEventFlags,
        clockNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds },
        onTapDisabledPermanently: DisabledHandler? = nil,
        onAction: @escaping ActionHandler
    ) {
        self.core = HotkeyTapCore(
            preset: preset,
            triggerMode: triggerMode,
            flagsProvider: flagsProvider,
            clockNanoseconds: clockNanoseconds
        )
        self.onTapDisabledPermanently = onTapDisabledPermanently
        self.onAction = onAction
    }

    deinit {
        runner.stop()
    }

    public var isRunning: Bool {
        runner.isInstalled
    }

    public var mode: HotkeyMonitorMode {
        runner.mode
    }

    @discardableResult
    public func start() -> Bool {
        let mode = runner.start(
            core: core,
            dispatchAction: { [weak self] action in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.onAction(action)
                    }
                }
            },
            notifyTimeoutBreaker: { [weak self] reason in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.onTapDisabledPermanently?(reason)
                    }
                }
            }
        )
        return mode.isActive
    }

    public func stop() {
        runner.stop()
        core.reset()
    }

    public func updateConfiguration(preset: HotkeyPreset, triggerMode: TriggerMode) {
        core.updateConfiguration(preset: preset, triggerMode: triggerMode)
    }

    public func notifySessionStartedExternally() {
        core.notifySessionStartedExternally()
    }

    public func notifySessionEndedExternally() {
        core.notifySessionEndedExternally()
    }

    public func dispatch(_ action: HotkeyAction, to controller: DictationController) {
        controller.handle(action)
        if action == .start && !controller.state.isActiveSession {
            notifySessionEndedExternally()
        }
    }

    func processTapEvent(type: CGEventType, keyCode: Int, flags: CGEventFlags) -> TapEventResult {
        core.processTapEvent(type: type, keyCode: keyCode, flags: flags)
    }

    func handleEvent(type: CGEventType, keyCode: Int, flags: CGEventFlags) -> Bool {
        let result = core.processTapEvent(type: type, keyCode: keyCode, flags: flags)
        if result.trippedTimeoutBreaker {
            runner.stop()
            onTapDisabledPermanently?(
                "Hotkey listener paused after repeated macOS event-tap timeouts. Re-open Yap to retry."
            )
        }
        if result.action != .none {
            onAction(result.action)
        }
        return result.shouldSwallow
    }
}
