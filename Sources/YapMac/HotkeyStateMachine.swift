import Foundation

public enum HotkeyInput: Equatable, Sendable {
    case modifierChanged(keyCode: Int, isPressed: Bool)
    case keyDown(keyCode: Int)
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

public struct HotkeyStateMachine: Sendable {
    private enum State: Equatable, Sendable {
        case idle
        case holding
        case pendingToggleStart
        case toggleActive
        case pendingToggleStop
        case suppressed
    }

    public private(set) var preset: HotkeyPreset
    public private(set) var triggerMode: TriggerMode
    private var state: State = .idle

    public init(preset: HotkeyPreset, triggerMode: TriggerMode) {
        self.preset = preset
        self.triggerMode = triggerMode
    }

    public mutating func updateConfiguration(preset: HotkeyPreset, triggerMode: TriggerMode) {
        self.preset = preset
        self.triggerMode = triggerMode
        state = .idle
    }

    public mutating func reset() {
        state = .idle
    }

    public mutating func reconcile(isHotkeyPressed: Bool) -> HotkeyAction {
        guard !isHotkeyPressed else {
            return .none
        }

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
        switch input {
        case .modifierChanged(let keyCode, let isPressed):
            guard keyCode == preset.keyCode else {
                return .none
            }
            return handleTargetModifier(isPressed: isPressed)

        case .keyDown:
            switch state {
            case .holding:
                state = .suppressed
                return .cancel(swallowKey: false)
            case .pendingToggleStart:
                state = .suppressed
                return .none
            case .pendingToggleStop:
                state = .toggleActive
                return .none
            case .idle, .toggleActive, .suppressed:
                return .none
            }

        case .escapePressed:
            switch state {
            case .holding, .pendingToggleStop:
                state = .suppressed
                return .cancel(swallowKey: true)
            case .toggleActive:
                state = .idle
                return .cancel(swallowKey: true)
            case .idle, .pendingToggleStart, .suppressed:
                return .none
            }

        case .sessionStartedExternally:
            switch state {
            case .idle, .suppressed:
                state = .toggleActive
            case .holding, .pendingToggleStart, .toggleActive, .pendingToggleStop:
                break
            }
            return .none

        case .sessionEndedExternally:
            switch state {
            case .holding, .pendingToggleStart, .pendingToggleStop:
                state = .suppressed
            case .toggleActive:
                state = .idle
            case .idle, .suppressed:
                break
            }
            return .none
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
