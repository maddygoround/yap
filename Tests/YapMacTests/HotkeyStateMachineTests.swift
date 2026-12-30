import Carbon.HIToolbox
import Testing
import YapMac

@Suite
struct HotkeyStateMachineTests {
    @Test
    func holdModeStartsOnPressAndStopsOnRelease() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .stop)
    }

    @Test
    func holdModeChordWithOtherKeyCancelsWithoutStopping() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(machine.handle(.keyDown(keyCode: kVK_RightArrow)) == .cancel(swallowKey: false))
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .none)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .stop)
    }

    @Test
    func unrelatedModifierReleaseDoesNotStopActiveHold() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_Shift, isPressed: false)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_Option, isPressed: false)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .stop)
    }

    @Test
    func holdModeEscapeCancelsAndSwallowsKey() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)

        #expect(machine.handle(.escapePressed) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(machine.handle(.escapePressed) == .cancel(swallowKey: true))
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .none)
    }

    @Test
    func toggleModeStartsOnFirstTapStopsOnSecondAndCancelsOnEscape() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .toggle)

        #expect(machine.handle(.escapePressed) == .none)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .start)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .stop)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .start)

        #expect(machine.handle(.escapePressed) == .cancel(swallowKey: true))
        #expect(machine.handle(.escapePressed) == .none)
    }

    @Test
    func toggleModeChordSuppressesStartAndDoesNotStopActiveSession() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .toggle)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.keyDown(keyCode: kVK_RightArrow)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .none)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .start)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.keyDown(keyCode: kVK_LeftArrow)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .none)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .stop)
    }

    @Test
    func sessionEndedExternallyPreventsSpuriousStopOnRelease() {
        var holdMachine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)
        #expect(holdMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(holdMachine.handle(.sessionEndedExternally) == .none)
        #expect(holdMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .none)
        #expect(holdMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)

        var toggleMachine = HotkeyStateMachine(preset: .rightOption, triggerMode: .toggle)
        #expect(toggleMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(toggleMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .start)
        #expect(toggleMachine.handle(.sessionEndedExternally) == .none)
        #expect(toggleMachine.handle(.escapePressed) == .none)
    }

    @Test
    func reconcileUnsticksHoldAndPendingStopWithoutSpuriousToggleStart() {
        var holdMachine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)
        #expect(holdMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(holdMachine.reconcile(isHotkeyPressed: true) == .none)
        #expect(holdMachine.reconcile(isHotkeyPressed: false) == .stop)
        #expect(holdMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)

        var suppressedMachine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)
        #expect(suppressedMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)
        #expect(suppressedMachine.handle(.keyDown(keyCode: kVK_RightArrow)) == .cancel(swallowKey: false))
        #expect(suppressedMachine.reconcile(isHotkeyPressed: false) == .none)
        #expect(suppressedMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .start)

        var toggleMachine = HotkeyStateMachine(preset: .rightOption, triggerMode: .toggle)
        #expect(toggleMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(toggleMachine.reconcile(isHotkeyPressed: false) == .none)
        #expect(toggleMachine.handle(.escapePressed) == .none)

        #expect(toggleMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(toggleMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .start)
        #expect(toggleMachine.reconcile(isHotkeyPressed: false) == .none)
        #expect(toggleMachine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(toggleMachine.reconcile(isHotkeyPressed: false) == .stop)
        #expect(toggleMachine.handle(.escapePressed) == .none)
    }

    @Test
    func externallyStartedSessionCanBeCancelledByEscapeOrStoppedByHotkey() {
        var machine = HotkeyStateMachine(preset: .rightOption, triggerMode: .hold)

        #expect(machine.handle(.sessionStartedExternally) == .none)
        #expect(machine.handle(.keyDown(keyCode: kVK_ANSI_A)) == .none)
        #expect(machine.handle(.escapePressed) == .cancel(swallowKey: true))
        #expect(machine.handle(.escapePressed) == .none)

        #expect(machine.handle(.sessionStartedExternally) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.keyDown(keyCode: kVK_RightArrow)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .none)

        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: true)) == .none)
        #expect(machine.handle(.modifierChanged(keyCode: kVK_RightOption, isPressed: false)) == .stop)
        #expect(machine.handle(.escapePressed) == .none)
    }

    @Test
    func keyComboHoldModeStartsOnPressSwallowsRepeatsAndStopsOnKeyOrModifierRelease() throws {
        let optSpace = try #require(HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: [.option]))
        var machine = HotkeyStateMachine(shortcut: optSpace, triggerMode: .hold)

        // Pressing Space without Option does nothing and is not swallowed
        let bareSpace = machine.handleWithSwallow(.keyComboDown(keyCode: kVK_Space, modifiers: [], isRepeat: false))
        #expect(bareSpace == HotkeyTransition(action: .none, swallowKey: false))

        // Holding Option + Space starts and swallows keyDown, autorepeats, and keyUp
        let start = machine.handleWithSwallow(.keyComboDown(keyCode: kVK_Space, modifiers: [.option], isRepeat: false))
        #expect(start == HotkeyTransition(action: .start, swallowKey: true))

        let repeatEvent = machine.handleWithSwallow(.keyComboDown(keyCode: kVK_Space, modifiers: [.option], isRepeat: true))
        #expect(repeatEvent == HotkeyTransition(action: .none, swallowKey: true))

        let stopOnKeyUp = machine.handleWithSwallow(.keyUp(keyCode: kVK_Space))
        #expect(stopOnKeyUp == HotkeyTransition(action: .stop, swallowKey: true))

        // Releasing Option before Space also stops cleanly, and trailing Space keyUp is swallowed
        let start2 = machine.handleWithSwallow(.keyComboDown(keyCode: kVK_Space, modifiers: [.option], isRepeat: false))
        #expect(start2 == HotkeyTransition(action: .start, swallowKey: true))

        let stopOnModRelease = machine.handleWithSwallow(.modifiersUpdated([]))
        #expect(stopOnModRelease == HotkeyTransition(action: .stop, swallowKey: false))

        let trailingKeyUp = machine.handleWithSwallow(.keyUp(keyCode: kVK_Space))
        #expect(trailingKeyUp == HotkeyTransition(action: .none, swallowKey: true))
    }

    @Test
    func bareFunctionKeyAndChordToggleModesWorkCleanly() throws {
        let f5 = try #require(HotkeyShortcut.keyCombo(keyCode: kVK_F5, modifiers: []))
        var holdF5 = HotkeyStateMachine(shortcut: f5, triggerMode: .hold)

        #expect(holdF5.handleWithSwallow(.keyComboDown(keyCode: kVK_F5, modifiers: [], isRepeat: false))
            == HotkeyTransition(action: .start, swallowKey: true))
        #expect(holdF5.handleWithSwallow(.keyUp(keyCode: kVK_F5))
            == HotkeyTransition(action: .stop, swallowKey: true))

        let ctrlSpace = try #require(HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: [.control]))
        var toggleChord = HotkeyStateMachine(shortcut: ctrlSpace, triggerMode: .toggle)

        #expect(toggleChord.handleWithSwallow(.keyComboDown(keyCode: kVK_Space, modifiers: [.control], isRepeat: false))
            == HotkeyTransition(action: .start, swallowKey: true))
        #expect(toggleChord.handleWithSwallow(.keyUp(keyCode: kVK_Space))
            == HotkeyTransition(action: .none, swallowKey: true))
        #expect(toggleChord.handleWithSwallow(.keyComboDown(keyCode: kVK_Space, modifiers: [.control], isRepeat: false))
            == HotkeyTransition(action: .stop, swallowKey: true))
        #expect(toggleChord.handleWithSwallow(.keyUp(keyCode: kVK_Space))
            == HotkeyTransition(action: .none, swallowKey: true))
    }
}
