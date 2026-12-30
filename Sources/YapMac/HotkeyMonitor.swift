import ApplicationServices
import Carbon.HIToolbox
import Foundation
import IOKit.hidsystem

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

private final class EventTapHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    var isInstalled: Bool {
        lock.withLock { eventTap != nil }
    }

    func install(eventTap: CFMachPort, runLoopSource: CFRunLoopSource) {
        lock.withLock {
            self.eventTap = eventTap
            self.runLoopSource = runLoopSource
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: eventTap, enable: true)
    }

    func reenable() {
        let tap = lock.withLock { eventTap }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
    }

    func invalidate() {
        let resources: (CFMachPort?, CFRunLoopSource?) = lock.withLock {
            let current = (eventTap, runLoopSource)
            eventTap = nil
            runLoopSource = nil
            return current
        }

        if let tap = resources.0 {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = resources.1 {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = resources.0 {
            CFMachPortInvalidate(tap)
        }
    }
}

@MainActor
public final class HotkeyMonitor {
    public typealias ActionHandler = @MainActor (HotkeyAction) -> Void

    private let tapHandle = EventTapHandle()
    private var modifierTracker = ModifierKeyTracker()
    private var stateMachine: HotkeyStateMachine
    private var flagsProvider: @MainActor () -> CGEventFlags = {
        CGEventSource.flagsState(.combinedSessionState)
    }
    private let onAction: ActionHandler

    public init(
        preset: HotkeyPreset,
        triggerMode: TriggerMode,
        onAction: @escaping ActionHandler
    ) {
        self.stateMachine = HotkeyStateMachine(preset: preset, triggerMode: triggerMode)
        self.onAction = onAction
    }

    convenience init(
        preset: HotkeyPreset,
        triggerMode: TriggerMode,
        flagsProvider: @escaping @MainActor () -> CGEventFlags,
        onAction: @escaping ActionHandler
    ) {
        self.init(preset: preset, triggerMode: triggerMode, onAction: onAction)
        self.flagsProvider = flagsProvider
    }

    deinit {
        tapHandle.invalidate()
    }

    public var isRunning: Bool {
        tapHandle.isInstalled
    }

    public func start() -> Bool {
        if tapHandle.isInstalled {
            return true
        }

        let mask =
            (CGEventMask(1) << CGEventType.flagsChanged.rawValue)
            | (CGEventMask(1) << CGEventType.keyDown.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()

        guard
            let eventTap = CGEvent.tapCreate(
                tap: .cgSessionEventTap,
                place: .headInsertEventTap,
                options: .defaultTap,
                eventsOfInterest: mask,
                callback: Self.eventTapCallback,
                userInfo: userInfo
            )
        else {
            return false
        }

        guard let runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, eventTap, 0) else {
            CFMachPortInvalidate(eventTap)
            return false
        }

        tapHandle.install(eventTap: eventTap, runLoopSource: runLoopSource)
        return true
    }

    public func stop() {
        tapHandle.invalidate()
        modifierTracker.reset()
        stateMachine.reset()
    }

    public func updateConfiguration(preset: HotkeyPreset, triggerMode: TriggerMode) {
        modifierTracker.reset()
        stateMachine.updateConfiguration(preset: preset, triggerMode: triggerMode)
    }

    public func notifySessionEndedExternally() {
        _ = stateMachine.handle(.sessionEndedExternally)
    }

    public func dispatch(_ action: HotkeyAction, to controller: DictationController) {
        controller.handle(action)
        if action == .start && !controller.state.isActiveSession {
            notifySessionEndedExternally()
        }
    }

    func handleEvent(type: CGEventType, keyCode: Int, flags: CGEventFlags) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tapHandle.reenable()
            let currentFlags = flagsProvider()
            modifierTracker.reconcile(with: currentFlags)
            let isHotkeyPressed = ModifierKeyTracker.isKeyPressed(
                keyCode: stateMachine.preset.keyCode,
                in: currentFlags
            )
            let action = stateMachine.reconcile(isHotkeyPressed: isHotkeyPressed)
            if action != .none {
                onAction(action)
            }
            return false

        case .flagsChanged:
            guard let isPressed = modifierTracker.handleFlagsChanged(keyCode: keyCode, flags: flags) else {
                return false
            }
            let action = stateMachine.handle(.modifierChanged(keyCode: keyCode, isPressed: isPressed))
            if action != .none {
                onAction(action)
            }
            return false

        case .keyDown:
            let input: HotkeyInput = keyCode == kVK_Escape ? .escapePressed : .keyDown(keyCode: keyCode)
            let action = stateMachine.handle(input)
            if action != .none {
                onAction(action)
            }
            if case .cancel(swallowKey: true) = action {
                return true
            }
            return false

        default:
            return false
        }
    }

    private static let eventTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else {
            return Unmanaged.passUnretained(event)
        }
        let keyCode: Int
        let flags: CGEventFlags
        if type == .flagsChanged || type == .keyDown {
            keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
            flags = event.flags
        } else {
            keyCode = 0
            flags = []
        }
        let monitor = Unmanaged<HotkeyMonitor>.fromOpaque(userInfo).takeUnretainedValue()
        let shouldSwallow = MainActor.assumeIsolated {
            monitor.handleEvent(type: type, keyCode: keyCode, flags: flags)
        }
        return shouldSwallow ? nil : Unmanaged.passUnretained(event)
    }
}
