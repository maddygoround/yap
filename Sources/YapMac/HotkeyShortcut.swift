import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

public struct HotkeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let control = HotkeyModifiers(rawValue: 1 << 0)
    public static let option = HotkeyModifiers(rawValue: 1 << 1)
    public static let shift = HotkeyModifiers(rawValue: 1 << 2)
    public static let command = HotkeyModifiers(rawValue: 1 << 3)
    public static let function = HotkeyModifiers(rawValue: 1 << 4)

    public static func from(cgEventFlags flags: CGEventFlags, keyCode: Int? = nil) -> HotkeyModifiers {
        var result: HotkeyModifiers = []
        if flags.contains(.maskControl) { result.insert(.control) }
        if flags.contains(.maskAlternate) { result.insert(.option) }
        if flags.contains(.maskShift) { result.insert(.shift) }
        if flags.contains(.maskCommand) { result.insert(.command) }
        if flags.contains(.maskSecondaryFn), !HotkeyShortcut.implicitlySetsFunctionFlag(keyCode: keyCode) {
            result.insert(.function)
        }
        return result
    }

    public static func from(nsModifierFlags flags: NSEvent.ModifierFlags, keyCode: Int? = nil) -> HotkeyModifiers {
        var result: HotkeyModifiers = []
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.function), !HotkeyShortcut.implicitlySetsFunctionFlag(keyCode: keyCode) {
            result.insert(.function)
        }
        return result
    }

    public var symbols: [String] {
        var tokens: [String] = []
        if contains(.function) { tokens.append("Fn") }
        if contains(.control) { tokens.append("⌃") }
        if contains(.option) { tokens.append("⌥") }
        if contains(.shift) { tokens.append("⇧") }
        if contains(.command) { tokens.append("⌘") }
        return tokens
    }
}

public struct HotkeyShortcut: Equatable, Hashable, Codable, Sendable {
    public enum Kind: Equatable, Hashable, Codable, Sendable {
        case singleModifier(keyCode: Int)
        case keyCombo(keyCode: Int, modifiers: HotkeyModifiers)
    }

    public static let defaultShortcut = HotkeyShortcut(preset: .rightOption)

    public static let allowedSingleModifierKeyCodes: Set<Int> = [
        kVK_Option,
        kVK_RightOption,
        kVK_Command,
        kVK_RightCommand,
        kVK_Control,
        kVK_RightControl,
        kVK_Shift,
        kVK_RightShift,
        kVK_Function,
    ]

    public static let functionKeyCodes: Set<Int> = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6,
        kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12,
        kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19,
    ]

    private static let navigationKeyCodes: Set<Int> = [
        kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow,
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete,
    ]

    public let kind: Kind

    public init(preset: HotkeyPreset) {
        self.kind = .singleModifier(keyCode: preset.keyCode)
    }

    private init(kind: Kind) {
        self.kind = kind
    }

    public static func modifier(keyCode: Int) -> HotkeyShortcut? {
        guard allowedSingleModifierKeyCodes.contains(keyCode) else {
            return nil
        }
        return HotkeyShortcut(kind: .singleModifier(keyCode: keyCode))
    }

    public static func keyCombo(keyCode: Int, modifiers: HotkeyModifiers) -> HotkeyShortcut? {
        guard keyCode != kVK_Escape,
              keyCode != kVK_CapsLock,
              !allowedSingleModifierKeyCodes.contains(keyCode)
        else {
            return nil
        }
        let cleanedModifiers = implicitlySetsFunctionFlag(keyCode: keyCode)
            ? modifiers.subtracting(.function)
            : modifiers
        if cleanedModifiers.isEmpty && !functionKeyCodes.contains(keyCode) {
            return nil
        }
        return HotkeyShortcut(kind: .keyCombo(keyCode: keyCode, modifiers: cleanedModifiers))
    }

    public static func implicitlySetsFunctionFlag(keyCode: Int?) -> Bool {
        guard let keyCode else { return false }
        return functionKeyCodes.contains(keyCode) || navigationKeyCodes.contains(keyCode)
    }

    public var keyCode: Int {
        switch kind {
        case .singleModifier(let keyCode):
            return keyCode
        case .keyCombo(let keyCode, _):
            return keyCode
        }
    }

    public var matchingPreset: HotkeyPreset? {
        guard case .singleModifier(let keyCode) = kind else {
            return nil
        }
        return HotkeyPreset.allCases.first { $0.keyCode == keyCode }
    }

    public var displayName: String {
        switch kind {
        case .singleModifier(let keyCode):
            return Self.singleModifierDisplayName(for: keyCode)
        case .keyCombo(let keyCode, let modifiers):
            let keyLabel = Self.keyLabel(for: keyCode)
            let parts = modifiers.symbols + [keyLabel]
            return parts.joined(separator: " ")
        }
    }

    public var shortLabel: String {
        switch kind {
        case .singleModifier(let keyCode):
            return Self.singleModifierShortLabel(for: keyCode)
        case .keyCombo(let keyCode, let modifiers):
            let keyLabel = Self.keyLabel(for: keyCode)
            if modifiers.isEmpty {
                return keyLabel
            }
            if keyLabel.count > 1 {
                return (modifiers.symbols + [keyLabel]).joined(separator: " ")
            }
            return modifiers.symbols.joined() + keyLabel
        }
    }

    public var sidebarToken: String {
        switch kind {
        case .singleModifier(let keyCode):
            switch keyCode {
            case kVK_Option, kVK_RightOption: return "⌥"
            case kVK_Command, kVK_RightCommand: return "⌘"
            case kVK_Control, kVK_RightControl: return "⌃"
            case kVK_Shift, kVK_RightShift: return "⇧"
            case kVK_Function: return "Fn"
            default: return "⌥"
            }
        case .keyCombo(let keyCode, let modifiers):
            let key = keyCode == kVK_Space ? "␣" : Self.keyLabel(for: keyCode)
            return modifiers.symbols.joined() + key
        }
    }

    private static func singleModifierDisplayName(for keyCode: Int) -> String {
        switch keyCode {
        case kVK_RightOption: return "Right Option (⌥)"
        case kVK_Option: return "Left Option (⌥)"
        case kVK_RightCommand: return "Right Command (⌘)"
        case kVK_Command: return "Left Command (⌘)"
        case kVK_Control: return "Control (⌃)"
        case kVK_RightControl: return "Right Control (⌃)"
        case kVK_Shift: return "Left Shift (⇧)"
        case kVK_RightShift: return "Right Shift (⇧)"
        case kVK_Function: return "Fn (🌐)"
        default: return "Key \(keyCode)"
        }
    }

    private static func singleModifierShortLabel(for keyCode: Int) -> String {
        switch keyCode {
        case kVK_RightOption: return "Right ⌥"
        case kVK_Option: return "Left ⌥"
        case kVK_RightCommand: return "Right ⌘"
        case kVK_Command: return "Left ⌘"
        case kVK_Control: return "⌃"
        case kVK_RightControl: return "Right ⌃"
        case kVK_Shift: return "Left ⇧"
        case kVK_RightShift: return "Right ⇧"
        case kVK_Function: return "Fn"
        default: return "Key \(keyCode)"
        }
    }

    public static func keyLabel(for keyCode: Int) -> String {
        switch keyCode {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Tab: return "Tab"
        case kVK_Return: return "Return"
        case kVK_Delete: return "Delete"
        case kVK_ForwardDelete: return "Fwd Del"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_ANSI_Grave: return "`"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        default: return "Key \(keyCode)"
        }
    }
}

public enum ShortcutCaptureOutcome: Equatable, Sendable {
    case waiting
    case preview(String)
    case captured(HotkeyShortcut)
    case rejected(String)
    case cancelled
}

public struct ShortcutCaptureSession: Sendable {
    private var candidateModifierKeyCode: Int?
    private var hadMultipleModifiers = false
    private var consumedKeyDown = false

    public init() {}

    public mutating func reset() {
        candidateModifierKeyCode = nil
        hadMultipleModifiers = false
        consumedKeyDown = false
    }

    public mutating func handleFlagsChanged(
        keyCode: Int,
        modifiers: HotkeyModifiers
    ) -> ShortcutCaptureOutcome {
        if modifiers.isEmpty {
            defer { reset() }
            if !consumedKeyDown,
               !hadMultipleModifiers,
               let candidateKeyCode = candidateModifierKeyCode,
               let shortcut = HotkeyShortcut.modifier(keyCode: candidateKeyCode)
            {
                return .captured(shortcut)
            }
            return .waiting
        }

        let modifierCount = modifiers.symbols.count
        if modifierCount > 1 {
            hadMultipleModifiers = true
            candidateModifierKeyCode = nil
            return .preview(modifiers.symbols.joined(separator: " "))
        }

        if !hadMultipleModifiers,
           HotkeyShortcut.allowedSingleModifierKeyCodes.contains(keyCode),
           let candidate = HotkeyShortcut.modifier(keyCode: keyCode)
        {
            candidateModifierKeyCode = keyCode
            return .preview(candidate.shortLabel)
        }

        return .preview(modifiers.symbols.joined(separator: " "))
    }

    public mutating func handleKeyDown(
        keyCode: Int,
        modifiers: HotkeyModifiers
    ) -> ShortcutCaptureOutcome {
        if keyCode == kVK_Escape {
            reset()
            return .cancelled
        }

        consumedKeyDown = true
        candidateModifierKeyCode = nil

        if let shortcut = HotkeyShortcut.keyCombo(keyCode: keyCode, modifiers: modifiers) {
            reset()
            return .captured(shortcut)
        }

        return .rejected("Use a modifier, combo, or F-key")
    }
}
