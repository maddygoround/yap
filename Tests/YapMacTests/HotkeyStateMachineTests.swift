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
}
