import Foundation

public enum HotkeyInput: Equatable, Sendable {
    case modifierChanged(keyCode: Int, isPressed: Bool)
    case keyDown(keyCode: Int)
    case keyComboDown(keyCode: Int, modifiers: HotkeyModifiers, isRepeat: Bool)
    case keyUp(keyCode: Int)
    case modifiersUpdated(HotkeyModifiers)
    case escapePressed
    case sessionStartedExternally
    case sessionEndedExternally
}

public enum HotkeyAction: Equatable, Sendable {
    case none
    case start
    case stop
    case cancel(swallowKey: Bool)
}

public struct HotkeyTransition: Equatable, Sendable {
    public let action: HotkeyAction
    public let swallowKey: Bool

    public init(action: HotkeyAction, swallowKey: Bool) {
        self.action = action
        self.swallowKey = swallowKey
    }
}

public struct HotkeyStateMachine: Sendable {
    private enum State: Equatable, Sendable {
        case idle
        case holding
        case pendingToggleStart
        case toggleActive
        case pendingToggleStop
        case suppressed
    }

    public private(set) var shortcut: HotkeyShortcut
    public private(set) var triggerMode: TriggerMode
    private var state: State = .idle
    private var swallowingTargetKeyUp = false

    public var preset: HotkeyPreset {
        shortcut.matchingPreset ?? .rightOption
    }

    public init(shortcut: HotkeyShortcut, triggerMode: TriggerMode) {
        self.shortcut = shortcut
        self.triggerMode = triggerMode
    }

    public init(preset: HotkeyPreset, triggerMode: TriggerMode) {
        self.shortcut = HotkeyShortcut(preset: preset)
        self.triggerMode = triggerMode
    }

    public mutating func updateConfiguration(shortcut: HotkeyShortcut, triggerMode: TriggerMode) {
        self.shortcut = shortcut
        self.triggerMode = triggerMode
        state = .idle
        swallowingTargetKeyUp = false
    }

    public mutating func updateConfiguration(preset: HotkeyPreset, triggerMode: TriggerMode) {
        updateConfiguration(shortcut: HotkeyShortcut(preset: preset), triggerMode: triggerMode)
    }

    public mutating func reset() {
        state = .idle
        swallowingTargetKeyUp = false
    }

    public mutating func reconcile(isHotkeyPressed: Bool) -> HotkeyAction {
        guard !isHotkeyPressed else {
            return .none
        }
        swallowingTargetKeyUp = false

        switch state {
        case .holding, .pendingToggleStop:
            state = .idle
            return .stop
        case .pendingToggleStart, .suppressed:
            state = .idle
            return .none
        case .idle, .toggleActive:
            return .none
        }
    }

    public mutating func handle(_ input: HotkeyInput) -> HotkeyAction {
        handleWithSwallow(input).action
    }

    public mutating func handleWithSwallow(_ input: HotkeyInput) -> HotkeyTransition {
        switch input {
        case .modifierChanged(let keyCode, let isPressed):
            guard case .singleModifier(let targetKeyCode) = shortcut.kind,
                  keyCode == targetKeyCode
            else {
                return HotkeyTransition(action: .none, swallowKey: false)
            }
            return HotkeyTransition(action: handleTargetModifier(isPressed: isPressed), swallowKey: false)

        case .keyDown:
            guard case .singleModifier = shortcut.kind else {
                return HotkeyTransition(action: .none, swallowKey: false)
            }
            switch state {
            case .holding:
                state = .suppressed
                return HotkeyTransition(action: .cancel(swallowKey: false), swallowKey: false)
            case .pendingToggleStart:
                state = .suppressed
                return HotkeyTransition(action: .none, swallowKey: false)
            case .pendingToggleStop:
                state = .toggleActive
                return HotkeyTransition(action: .none, swallowKey: false)
            case .idle, .toggleActive, .suppressed:
                return HotkeyTransition(action: .none, swallowKey: false)
            }

        case .keyComboDown(let keyCode, let modifiers, let isRepeat):
            guard case .keyCombo(let targetKeyCode, let requiredModifiers) = shortcut.kind else {
                return HotkeyTransition(action: .none, swallowKey: false)
            }
            guard keyCode == targetKeyCode, modifiers == requiredModifiers else {
                return HotkeyTransition(action: .none, swallowKey: false)
            }
            if isRepeat {
                let shouldSwallow = swallowingTargetKeyUp || state == .holding || state == .suppressed
                return HotkeyTransition(action: .none, swallowKey: shouldSwallow)
            }

            switch triggerMode {
            case .hold:
                switch state {
                case .idle:
                    state = .holding
                    swallowingTargetKeyUp = true
                    return HotkeyTransition(action: .start, swallowKey: true)
                case .toggleActive:
                    state = .idle
                    swallowingTargetKeyUp = true
                    return HotkeyTransition(action: .stop, swallowKey: true)
                case .holding, .pendingToggleStart, .pendingToggleStop, .suppressed:
                    swallowingTargetKeyUp = true
                    return HotkeyTransition(action: .none, swallowKey: true)
                }
            case .toggle:
                switch state {
                case .idle, .suppressed:
                    state = .toggleActive
                    swallowingTargetKeyUp = true
                    return HotkeyTransition(action: .start, swallowKey: true)
                case .toggleActive, .holding, .pendingToggleStart, .pendingToggleStop:
                    state = .idle
                    swallowingTargetKeyUp = true
                    return HotkeyTransition(action: .stop, swallowKey: true)
                }
            }

        case .keyUp(let keyCode):
            guard case .keyCombo(let targetKeyCode, _) = shortcut.kind,
                  keyCode == targetKeyCode
            else {
                return HotkeyTransition(action: .none, swallowKey: false)
            }
            let swallow = swallowingTargetKeyUp
            swallowingTargetKeyUp = false

            switch state {
            case .holding:
                state = .idle
                return HotkeyTransition(action: .stop, swallowKey: swallow)
            case .suppressed:
                state = .idle
                return HotkeyTransition(action: .none, swallowKey: swallow)
            case .idle, .pendingToggleStart, .toggleActive, .pendingToggleStop:
                return HotkeyTransition(action: .none, swallowKey: swallow)
            }

        case .modifiersUpdated(let currentModifiers):
            guard case .keyCombo(_, let requiredModifiers) = shortcut.kind,
                  !requiredModifiers.isEmpty,
                  triggerMode == .hold
            else {
                return HotkeyTransition(action: .none, swallowKey: false)
            }
            if !currentModifiers.isSuperset(of: requiredModifiers) {
                switch state {
                case .holding:
                    state = .idle
                    return HotkeyTransition(action: .stop, swallowKey: false)
                case .suppressed:
                    state = .idle
                    return HotkeyTransition(action: .none, swallowKey: false)
                case .idle, .pendingToggleStart, .toggleActive, .pendingToggleStop:
                    return HotkeyTransition(action: .none, swallowKey: false)
                }
            }
            return HotkeyTransition(action: .none, swallowKey: false)

        case .escapePressed:
            switch state {
            case .holding, .pendingToggleStop:
                state = .suppressed
                return HotkeyTransition(action: .cancel(swallowKey: true), swallowKey: true)
            case .toggleActive:
                state = .idle
                return HotkeyTransition(action: .cancel(swallowKey: true), swallowKey: true)
            case .idle, .pendingToggleStart, .suppressed:
                return HotkeyTransition(action: .none, swallowKey: false)
            }

        case .sessionStartedExternally:
            switch state {
            case .idle, .suppressed:
                state = .toggleActive
            case .holding, .pendingToggleStart, .toggleActive, .pendingToggleStop:
                break
            }
            return HotkeyTransition(action: .none, swallowKey: false)

        case .sessionEndedExternally:
            switch state {
            case .holding, .pendingToggleStart, .pendingToggleStop:
                state = .suppressed
            case .toggleActive:
                state = .idle
            case .idle, .suppressed:
                break
            }
            return HotkeyTransition(action: .none, swallowKey: false)
        }
    }

    private mutating func handleTargetModifier(isPressed: Bool) -> HotkeyAction {
        if isPressed {
            switch state {
            case .idle:
                switch triggerMode {
                case .hold:
                    state = .holding
                    return .start
                case .toggle:
                    state = .pendingToggleStart
                    return .none
                }
            case .toggleActive:
                state = .pendingToggleStop
                return .none
            case .holding, .pendingToggleStart, .pendingToggleStop, .suppressed:
                return .none
            }
        }

        switch state {
        case .holding:
            state = .idle
            return .stop
        case .pendingToggleStart:
            state = .toggleActive
            return .start
        case .pendingToggleStop:
            state = .idle
            return .stop
        case .suppressed:
            state = .idle
            return .none
        case .idle, .toggleActive:
            return .none
        }
    }
}
