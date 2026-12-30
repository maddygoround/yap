import ApplicationServices
import Carbon.HIToolbox
import Foundation
import Testing
@testable import YapMac

@Suite
struct HotkeyShortcutTests {
    @Test
    func constructsValidSingleModifierFunctionKeyAndChordShortcuts() {
        let rightOpt = HotkeyShortcut.modifier(keyCode: kVK_RightOption)
        #expect(rightOpt != nil)
        #expect(rightOpt?.kind == .singleModifier(keyCode: kVK_RightOption))
        #expect(rightOpt?.displayName == "Right Option (⌥)")
        #expect(rightOpt?.shortLabel == "Right ⌥")

        let fnKey = HotkeyShortcut.modifier(keyCode: kVK_Function)
        #expect(fnKey != nil)
        #expect(fnKey?.displayName == "Fn (🌐)")
        #expect(fnKey?.shortLabel == "Fn")

        let f5 = HotkeyShortcut.keyCombo(keyCode: kVK_F5, modifiers: [])
        #expect(f5 != nil)
        #expect(f5?.displayName == "F5")
        #expect(f5?.shortLabel == "F5")

        let optSpace = HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: [.option])
        #expect(optSpace != nil)
        #expect(optSpace?.displayName == "⌥ Space")
        #expect(optSpace?.shortLabel == "⌥ Space")

        let cmdShiftD = HotkeyShortcut.keyCombo(keyCode: kVK_ANSI_D, modifiers: [.command, .shift])
        #expect(cmdShiftD != nil)
        #expect(cmdShiftD?.displayName == "⇧ ⌘ D")
        #expect(cmdShiftD?.shortLabel == "⇧⌘D")
    }

    @Test
    func rejectsUnsafeBareTypingKeysEscapeAndCapsLock() {
        // Bare typing keys must never hijack normal typing
        #expect(HotkeyShortcut.keyCombo(keyCode: kVK_ANSI_A, modifiers: []) == nil)
        #expect(HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: []) == nil)
        #expect(HotkeyShortcut.keyCombo(keyCode: kVK_Return, modifiers: []) == nil)

        // Escape is always reserved for cancelling dictation
        #expect(HotkeyShortcut.keyCombo(keyCode: kVK_Escape, modifiers: []) == nil)
        #expect(HotkeyShortcut.keyCombo(keyCode: kVK_Escape, modifiers: [.option]) == nil)

        // Caps Lock and non-modifier keycodes rejected as single modifier
        #expect(HotkeyShortcut.modifier(keyCode: kVK_CapsLock) == nil)
        #expect(HotkeyShortcut.modifier(keyCode: kVK_ANSI_A) == nil)
    }

    @Test
    func codableRoundTripAndLegacyPresetMigration() throws {
        let suiteName = "yap.tests.shortcut.migration.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Legacy preset stored before custom shortcuts existed
        defaults.set(HotkeyPreset.leftOption.rawValue, forKey: "yap.hotkey")
        let migrated = AppSettings(defaults: defaults)
        #expect(migrated.shortcut == HotkeyShortcut(preset: .leftOption))
        #expect(migrated.shortcutSummary == "Hold Left Option (⌥)")

        // Custom chord persists across restarts
        let custom = try #require(HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: [.control]))
        migrated.shortcut = custom
        #expect(migrated.shortcutSummary == "Hold ⌃ Space")
        #expect(migrated.compactShortcutSummary == "Hold ⌃ Space")

        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.shortcut == custom)
        #expect(reloaded.shortcutSummary == "Hold ⌃ Space")
    }
}
