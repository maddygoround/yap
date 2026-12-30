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

    @Test
    func shortcutCaptureSessionRecordsSingleModifierChordFunctionKeyAndRejectsBareLetters() throws {
        var session = ShortcutCaptureSession()

        // Tap single Right Shift -> previews while held, captures on release
        #expect(session.handleFlagsChanged(keyCode: kVK_RightShift, modifiers: [.shift]) == .preview("Right ⇧"))
        #expect(session.handleFlagsChanged(keyCode: kVK_RightShift, modifiers: [])
            == .captured(try #require(HotkeyShortcut.modifier(keyCode: kVK_RightShift))))

        // Tap Fn -> captures Fn
        session.reset()
        #expect(session.handleFlagsChanged(keyCode: kVK_Function, modifiers: [.function]) == .preview("Fn"))
        #expect(session.handleFlagsChanged(keyCode: kVK_Function, modifiers: [])
            == .captured(try #require(HotkeyShortcut.modifier(keyCode: kVK_Function))))

        // Hold Option + press Space -> captures chord immediately on keyDown
        session.reset()
        #expect(session.handleFlagsChanged(keyCode: kVK_Option, modifiers: [.option]) == .preview("Left ⌥"))
        #expect(session.handleKeyDown(keyCode: kVK_Space, modifiers: [.option])
            == .captured(try #require(HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: [.option]))))

        // Bare F5 -> captures immediately
        session.reset()
        #expect(session.handleKeyDown(keyCode: kVK_F5, modifiers: [])
            == .captured(try #require(HotkeyShortcut.keyCombo(keyCode: kVK_F5, modifiers: []))))

        // Bare letter A -> rejected safely
        session.reset()
        if case .rejected = session.handleKeyDown(keyCode: kVK_ANSI_A, modifiers: []) {
            // expected
        } else {
            Issue.record("Expected bare letter A to be rejected")
        }

        // Escape -> cancels recording
        session.reset()
        #expect(session.handleKeyDown(keyCode: kVK_Escape, modifiers: []) == .cancelled)

        // Holding two modifiers and releasing without a key resets cleanly without capturing half a chord
        session.reset()
        #expect(session.handleFlagsChanged(keyCode: kVK_Command, modifiers: [.command]) == .preview("Left ⌘"))
        #expect(session.handleFlagsChanged(keyCode: kVK_Shift, modifiers: [.command, .shift]) == .preview("⇧ ⌘"))
        #expect(session.handleFlagsChanged(keyCode: kVK_Shift, modifiers: [.command]) == .preview("⌘"))
        #expect(session.handleFlagsChanged(keyCode: kVK_Command, modifiers: []) == .waiting)
    }
}
