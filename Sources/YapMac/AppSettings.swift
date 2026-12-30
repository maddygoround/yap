import ApplicationServices
import Carbon.HIToolbox
import Combine
import Foundation

public enum HotkeyPreset: String, CaseIterable, Codable, Sendable {
    case rightOption
    case leftOption
    case rightCommand
    case control

    public var keyCode: Int {
        switch self {
        case .rightOption:
            return kVK_RightOption
        case .leftOption:
            return kVK_Option
        case .rightCommand:
            return kVK_RightCommand
        case .control:
            return kVK_Control
        }
    }

    public var modifierFlag: CGEventFlags {
        switch self {
        case .rightOption, .leftOption:
            return .maskAlternate
        case .rightCommand:
            return .maskCommand
        case .control:
            return .maskControl
        }
    }

    public var displayName: String {
        switch self {
        case .rightOption:
            return "Right Option (⌥)"
        case .leftOption:
            return "Left Option (⌥)"
        case .rightCommand:
            return "Right Command (⌘)"
        case .control:
            return "Control (⌃)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .rightOption:
            return "Right ⌥"
        case .leftOption:
            return "Left ⌥"
        case .rightCommand:
            return "Right ⌘"
        case .control:
            return "⌃"
        }
    }
}

public enum TriggerMode: String, CaseIterable, Codable, Sendable {
    case hold
    case toggle

    public var displayName: String {
        switch self {
        case .hold:
            return "Hold"
        case .toggle:
            return "Toggle"
        }
    }

    public var actionVerb: String {
        switch self {
        case .hold:
            return "Hold"
        case .toggle:
            return "Tap"
        }
    }
}

public final class AppSettings: ObservableObject {
    public static let defaultHotkey: HotkeyPreset = .rightOption
    public static let defaultShortcut: HotkeyShortcut = .defaultShortcut
    public static let defaultTriggerMode: TriggerMode = .hold
    public static let defaultLanguage = "en"
    public static let defaultHTTPApiEnabled = false
    public static let defaultHTTPPort = 18456
    public static let validPortRange = 1024...65535

    private enum Keys {
        static let hotkey = "yap.hotkey"
        static let shortcut = "yap.shortcut"
        static let triggerMode = "yap.triggerMode"
        static let language = "yap.language"
        static let httpApiEnabled = "yap.httpApiEnabled"
        static let httpPort = "yap.httpPort"
        static let hasCompletedOnboarding = "yap.hasCompletedOnboarding"
    }

    private let defaults: UserDefaults
    private var syncingShortcut = false

    @Published public var hotkey: HotkeyPreset {
        didSet {
            defaults.set(hotkey.rawValue, forKey: Keys.hotkey)
            guard !syncingShortcut else { return }
            syncingShortcut = true
            shortcut = HotkeyShortcut(preset: hotkey)
            syncingShortcut = false
        }
    }

    @Published public var shortcut: HotkeyShortcut {
        didSet {
            if let data = try? JSONEncoder().encode(shortcut) {
                defaults.set(data, forKey: Keys.shortcut)
            }
            guard !syncingShortcut else { return }
            if let preset = shortcut.matchingPreset, hotkey != preset {
                syncingShortcut = true
                hotkey = preset
                syncingShortcut = false
            }
        }
    }

    @Published public var triggerMode: TriggerMode {
        didSet { defaults.set(triggerMode.rawValue, forKey: Keys.triggerMode) }
    }

    @Published public var language: String {
        didSet { defaults.set(language, forKey: Keys.language) }
    }

    @Published public var httpApiEnabled: Bool {
        didSet { defaults.set(httpApiEnabled, forKey: Keys.httpApiEnabled) }
    }

    @Published public var httpPort: Int {
        didSet {
            let validated = Self.validatedPort(httpPort)
            if validated != httpPort {
                httpPort = validated
                return
            }
            defaults.set(validated, forKey: Keys.httpPort)
        }
    }

    @Published public var hasCompletedOnboarding: Bool {
        didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.hasCompletedOnboarding) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loadedPreset = defaults.string(forKey: Keys.hotkey)
            .flatMap(HotkeyPreset.init(rawValue:)) ?? Self.defaultHotkey
        let loadedShortcut: HotkeyShortcut
        if let data = defaults.data(forKey: Keys.shortcut),
           let decoded = try? JSONDecoder().decode(HotkeyShortcut.self, from: data)
        {
            loadedShortcut = decoded
        } else {
            loadedShortcut = HotkeyShortcut(preset: loadedPreset)
        }
        self.hotkey = loadedShortcut.matchingPreset ?? loadedPreset
        self.shortcut = loadedShortcut
        self.triggerMode = defaults.string(forKey: Keys.triggerMode)
            .flatMap(TriggerMode.init(rawValue:)) ?? Self.defaultTriggerMode
        self.language = defaults.string(forKey: Keys.language) ?? Self.defaultLanguage
        self.httpApiEnabled = defaults.object(forKey: Keys.httpApiEnabled) as? Bool
            ?? Self.defaultHTTPApiEnabled
        self.httpPort = (defaults.object(forKey: Keys.httpPort) as? Int)
            .map(Self.validatedPort) ?? Self.defaultHTTPPort
        self.hasCompletedOnboarding = defaults.object(forKey: Keys.hasCompletedOnboarding) as? Bool
            ?? false
    }

    public var shortcutSummary: String {
        "\(triggerMode.actionVerb) \(shortcut.displayName)"
    }

    public var compactShortcutSummary: String {
        "\(triggerMode.actionVerb) \(shortcut.shortLabel)"
    }

    public static func validatedPort(_ port: Int) -> Int {
        validPortRange.contains(port) ? port : defaultHTTPPort
    }
}
