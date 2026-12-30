import ApplicationServices
import Carbon.HIToolbox
import Foundation

struct ModifierKeyTracker: Sendable {
    private(set) var pressedKeyCodes: Set<Int> = []

    mutating func handleFlagsChanged(keyCode: Int, flags: CGEventFlags) -> Bool? {
        guard let flag = Self.modifierFlag(for: keyCode) else {
            return nil
        }

        if !flags.contains(flag) {
            pressedKeyCodes = pressedKeyCodes.filter { Self.modifierFlag(for: $0) != flag }
            return false
        }

        if pressedKeyCodes.contains(keyCode) {
            pressedKeyCodes.remove(keyCode)
            return false
        }

        pressedKeyCodes.insert(keyCode)
        return true
    }

    mutating func reset() {
        pressedKeyCodes.removeAll()
    }

    static func modifierFlag(for keyCode: Int) -> CGEventFlags? {
        switch keyCode {
        case kVK_Option, kVK_RightOption:
            return .maskAlternate
        case kVK_Command, kVK_RightCommand:
            return .maskCommand
        case kVK_Control, kVK_RightControl:
            return .maskControl
        case kVK_Shift, kVK_RightShift:
            return .maskShift
        case kVK_CapsLock:
            return .maskAlphaShift
        case kVK_Function:
            return .maskSecondaryFn
        default:
            return nil
        }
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
    private let onAction: ActionHandler

    public init(
        preset: HotkeyPreset,
        triggerMode: TriggerMode,
        onAction: @escaping ActionHandler
    ) {
        self.stateMachine = HotkeyStateMachine(preset: preset, triggerMode: triggerMode)
        self.onAction = onAction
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

    private func handleEvent(type: CGEventType, keyCode: Int, flags: CGEventFlags) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            tapHandle.reenable()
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
