import Carbon.HIToolbox
import Foundation
import Testing
import YapMac

@Suite
struct AppSettingsTests {
    @Test
    func defaultsAndPersistence() {
        let suiteName = "yap.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = AppSettings(defaults: defaults)
        #expect(initial.hotkey == .rightOption)
        #expect(initial.triggerMode == .hold)
        #expect(initial.language == "en")
        #expect(initial.httpApiEnabled == false)
        #expect(initial.httpPort == 18456)

        initial.hotkey = .rightCommand
        initial.triggerMode = .toggle
        initial.language = "fr"
        initial.httpApiEnabled = true
        initial.httpPort = 19000

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.hotkey == .rightCommand)
        #expect(reloaded.triggerMode == .toggle)
        #expect(reloaded.language == "fr")
        #expect(reloaded.httpApiEnabled == true)
        #expect(reloaded.httpPort == 19000)
    }

    @Test
    func portValidationFallsBackToDefault() {
        let suiteName = "yap.tests.settings.port.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set(80, forKey: "yap.httpPort")
        let fromLowStored = AppSettings(defaults: defaults)
        #expect(fromLowStored.httpPort == 18456)

        defaults.set(70000, forKey: "yap.httpPort")
        let fromHighStored = AppSettings(defaults: defaults)
        #expect(fromHighStored.httpPort == 18456)

        fromHighStored.httpPort = 1023
        #expect(fromHighStored.httpPort == 18456)
        #expect(AppSettings(defaults: defaults).httpPort == 18456)

        fromHighStored.httpPort = 1024
        #expect(fromHighStored.httpPort == 1024)
        #expect(AppSettings(defaults: defaults).httpPort == 1024)

        fromHighStored.httpPort = 65535
        #expect(fromHighStored.httpPort == 65535)
        #expect(AppSettings(defaults: defaults).httpPort == 65535)

        fromHighStored.httpPort = 65536
        #expect(fromHighStored.httpPort == 18456)
        #expect(AppSettings(defaults: defaults).httpPort == 18456)
    }

    @Test
    func hotkeyPresetKeyCodesMatchHardwareConstants() {
        #expect(HotkeyPreset.rightOption.keyCode == kVK_RightOption)
        #expect(HotkeyPreset.rightOption.keyCode == 61)
        #expect(HotkeyPreset.leftOption.keyCode == kVK_Option)
        #expect(HotkeyPreset.leftOption.keyCode == 58)
        #expect(HotkeyPreset.rightCommand.keyCode == kVK_RightCommand)
        #expect(HotkeyPreset.rightCommand.keyCode == 54)
        #expect(HotkeyPreset.control.keyCode == kVK_Control)
        #expect(HotkeyPreset.control.keyCode == 59)
    }

    @Test
    func shortcutSummaryReflectsPresetAndTriggerMode() {
        let suiteName = "yap.tests.settings.shortcut.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.shortcutSummary == "Hold Right Option (⌥)")
        #expect(settings.compactShortcutSummary == "Hold Right ⌥")

        settings.hotkey = .leftOption
        settings.triggerMode = .toggle
        #expect(settings.shortcutSummary == "Tap Left Option (⌥)")
        #expect(settings.compactShortcutSummary == "Tap Left ⌥")
    }
}
