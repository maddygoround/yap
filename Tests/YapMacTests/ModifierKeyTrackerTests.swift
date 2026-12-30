import ApplicationServices
import Carbon.HIToolbox
import Foundation
import IOKit.hidsystem
import Testing
@testable import YapMac

@Suite
struct ModifierKeyTrackerTests {
    @Test
    func distinguishesLeftAndRightOptionWhenBothAreHeld() {
        var tracker = ModifierKeyTracker()

        #expect(tracker.handleFlagsChanged(keyCode: kVK_Option, flags: .maskAlternate) == true)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: .maskAlternate) == true)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: .maskAlternate) == false)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_Option, flags: []) == false)
        #expect(tracker.pressedKeyCodes.isEmpty)
    }

    @Test
    func deviceBitsResolveReleaseWithoutParityDesyncAfterMissedPress() {
        var tracker = ModifierKeyTracker()
        let leftAlt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICELALTKEYMASK))
        let rightAlt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
        let bothAlt = CGEventFlags(
            rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK)
        )

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: leftAlt) == false)
        #expect(tracker.pressedKeyCodes == [kVK_Option])

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: bothAlt) == true)
        #expect(tracker.pressedKeyCodes == [kVK_Option, kVK_RightOption])

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: rightAlt) == true)
        #expect(tracker.pressedKeyCodes == [kVK_RightOption])

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: leftAlt) == false)
        #expect(tracker.pressedKeyCodes == [kVK_Option])
    }

    @Test
    func deviceBitsDistinguishCommandControlAndShiftSides() {
        var tracker = ModifierKeyTracker()
        let rightCmd = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICERCMDKEYMASK))
        let leftCmd = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICELCMDKEYMASK))
        let rightCtl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | UInt64(NX_DEVICERCTLKEYMASK))
        let leftCtl = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | UInt64(NX_DEVICELCTLKEYMASK))
        let rightShift = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | UInt64(NX_DEVICERSHIFTKEYMASK))
        let leftShift = CGEventFlags(rawValue: CGEventFlags.maskShift.rawValue | UInt64(NX_DEVICELSHIFTKEYMASK))

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightCommand, flags: leftCmd) == false)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightCommand, flags: rightCmd) == true)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightControl, flags: leftCtl) == false)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightControl, flags: rightCtl) == true)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightShift, flags: leftShift) == false)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightShift, flags: rightShift) == true)
    }

    @Test
    func reconcileSeedsPressedKeysFromDeviceBits() {
        var tracker = ModifierKeyTracker()
        let flags = CGEventFlags(
            rawValue: CGEventFlags.maskAlternate.rawValue
                | UInt64(NX_DEVICELALTKEYMASK)
                | CGEventFlags.maskCommand.rawValue
                | UInt64(NX_DEVICERCMDKEYMASK)
        )

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: .maskAlternate) == true)
        tracker.reconcile(with: flags)
        #expect(tracker.pressedKeyCodes == [kVK_Option, kVK_RightCommand])
        #expect(ModifierKeyTracker.isKeyPressed(keyCode: kVK_RightOption, in: flags) == false)
        #expect(ModifierKeyTracker.isKeyPressed(keyCode: kVK_Option, in: flags) == true)
        #expect(ModifierKeyTracker.isKeyPressed(keyCode: kVK_RightCommand, in: flags) == true)
        #expect(ModifierKeyTracker.isKeyPressed(keyCode: kVK_RightOption, in: .maskAlternate) == true)
    }

    @Test
    func clearingAggregateFlagResetsAllKeysSharingThatFlag() {
        var tracker = ModifierKeyTracker()

        #expect(tracker.handleFlagsChanged(keyCode: kVK_Option, flags: .maskAlternate) == true)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: .maskAlternate) == true)
        #expect(tracker.handleFlagsChanged(keyCode: kVK_Command, flags: [.maskAlternate, .maskCommand]) == true)

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightOption, flags: .maskCommand) == false)
        #expect(tracker.pressedKeyCodes == [kVK_Command])
    }

    @Test
    func ignoresNonModifierKeyCodes() {
        var tracker = ModifierKeyTracker()

        #expect(tracker.handleFlagsChanged(keyCode: kVK_RightArrow, flags: .maskAlternate) == nil)
        #expect(tracker.pressedKeyCodes.isEmpty)
    }

    @Test
    @MainActor
    func tapDisabledReconcilesHoldReleasedWhileDisabled() {
        final class FlagsBox: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: CGEventFlags
            init(_ value: CGEventFlags) { self.storage = value }
            var value: CGEventFlags {
                get { lock.withLock { storage } }
                set { lock.withLock { storage = newValue } }
            }
        }

        let rightAlt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
        let leftAlt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICELALTKEYMASK))
        let currentFlags = FlagsBox(leftAlt)
        var actions: [HotkeyAction] = []

        let monitor = HotkeyMonitor(
            preset: .rightOption,
            triggerMode: .hold,
            flagsProvider: { currentFlags.value },
            onAction: { actions.append($0) }
        )

        #expect(monitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: rightAlt) == false)
        #expect(actions == [.start])

        #expect(monitor.handleEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: []) == false)
        #expect(actions == [.start, .stop])

        #expect(monitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: rightAlt) == false)
        #expect(actions == [.start, .stop, .start])

        currentFlags.value = rightAlt
        #expect(monitor.handleEvent(type: .tapDisabledByUserInput, keyCode: 0, flags: []) == false)
        #expect(actions == [.start, .stop, .start])

        #expect(monitor.handleEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: []) == false)
        #expect(actions == [.start, .stop, .start, .stop])
    }

    @Test
    @MainActor
    func rapidTapTimeoutsTripCircuitBreakerInsteadOfInfiniteReenable() {
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: UInt64 = 1_000_000_000
            func get() -> UInt64 { lock.withLock { value } }
            func advance(_ delta: UInt64) { lock.withLock { value += delta } }
        }
        let clock = ClockBox()
        var disabledReasons: [String] = []
        let monitor = HotkeyMonitor(
            preset: .rightOption,
            triggerMode: .hold,
            flagsProvider: { [] },
            clockNanoseconds: { clock.get() },
            onTapDisabledPermanently: { disabledReasons.append($0) },
            onAction: { _ in }
        )

        #expect(monitor.processTapEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: []).shouldReenableTap == true)
        clock.advance(100_000_000)
        #expect(monitor.processTapEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: []).shouldReenableTap == true)
        clock.advance(100_000_000)
        let third = monitor.processTapEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: [])
        #expect(third.shouldReenableTap == false)
        #expect(third.trippedTimeoutBreaker == true)
        #expect(disabledReasons.isEmpty)

        #expect(monitor.handleEvent(type: .tapDisabledByTimeout, keyCode: 0, flags: []) == false)
        #expect(disabledReasons.count == 1)
    }

    @Test
    @MainActor
    func processTapEventNeverInvokesOnActionSynchronously() {
        var synchronousActionCount = 0
        let monitor = HotkeyMonitor(
            preset: .rightOption,
            triggerMode: .hold,
            flagsProvider: { [] },
            onAction: { _ in synchronousActionCount += 1 }
        )

        let rightAlt = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | UInt64(NX_DEVICERALTKEYMASK))
        let result = monitor.processTapEvent(type: .flagsChanged, keyCode: kVK_RightOption, flags: rightAlt)

        #expect(result.action == .start)
        #expect(result.shouldSwallow == false)
        #expect(synchronousActionCount == 0)
    }

    @Test
    @MainActor
    func hotkeyMonitorHandlesCustomChordAutorepeatAndPauseDuringRecording() throws {
        let optSpace = try #require(HotkeyShortcut.keyCombo(keyCode: kVK_Space, modifiers: [.option]))
        var actions: [HotkeyAction] = []
        let monitor = HotkeyMonitor(
            shortcut: optSpace,
            triggerMode: .hold,
            flagsProvider: { [] },
            onAction: { actions.append($0) }
        )

        // Hold Option + Space triggers start and swallows keyDown/repeat/keyUp
        #expect(monitor.handleEvent(type: .keyDown, keyCode: kVK_Space, flags: .maskAlternate, isRepeat: false) == true)
        #expect(actions == [.start])
        #expect(monitor.handleEvent(type: .keyDown, keyCode: kVK_Space, flags: .maskAlternate, isRepeat: true) == true)
        #expect(actions == [.start])
        #expect(monitor.handleEvent(type: .keyUp, keyCode: kVK_Space, flags: .maskAlternate) == true)
        #expect(actions == [.start, .stop])

        // Pausing while recording passes events straight through without triggering actions
        monitor.setPaused(true)
        #expect(monitor.handleEvent(type: .keyDown, keyCode: kVK_Space, flags: .maskAlternate, isRepeat: false) == false)
        #expect(actions == [.start, .stop])

        // Resuming with a new Fn single-modifier shortcut triggers immediately
        let fnShortcut = try #require(HotkeyShortcut.modifier(keyCode: kVK_Function))
        monitor.updateConfiguration(shortcut: fnShortcut, triggerMode: .hold)
        monitor.setPaused(false)

        #expect(monitor.handleEvent(type: .flagsChanged, keyCode: kVK_Function, flags: .maskSecondaryFn) == false)
        #expect(actions == [.start, .stop, .start])
        #expect(monitor.handleEvent(type: .flagsChanged, keyCode: kVK_Function, flags: []) == false)
        #expect(actions == [.start, .stop, .start, .stop])
    }

    @Test
    @MainActor
    func controlEChordTriggersWithRealMacHardwareDeviceFlagsInToggleAndHoldModes() throws {
        let ctrlE = try #require(HotkeyShortcut.keyCombo(keyCode: kVK_ANSI_E, modifiers: [.control]))
        let hwLeftCtrl = CGEventFlags(
            rawValue: CGEventFlags.maskControl.rawValue
                | UInt64(NX_DEVICELCTLKEYMASK)
                | CGEventFlags.maskNonCoalesced.rawValue
        )

        var toggleActions: [HotkeyAction] = []
        let toggleMonitor = HotkeyMonitor(
            shortcut: ctrlE,
            triggerMode: .toggle,
            flagsProvider: { [] },
            onAction: { toggleActions.append($0) }
        )

        #expect(toggleMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: hwLeftCtrl) == false)
        #expect(toggleMonitor.handleEvent(type: .keyDown, keyCode: kVK_ANSI_E, flags: hwLeftCtrl, isRepeat: false) == true)
        #expect(toggleMonitor.handleEvent(type: .keyUp, keyCode: kVK_ANSI_E, flags: hwLeftCtrl) == true)
        #expect(toggleMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: .maskNonCoalesced) == false)
        #expect(toggleActions == [.start])

        #expect(toggleMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: hwLeftCtrl) == false)
        #expect(toggleMonitor.handleEvent(type: .keyDown, keyCode: kVK_ANSI_E, flags: hwLeftCtrl, isRepeat: false) == true)
        #expect(toggleMonitor.handleEvent(type: .keyUp, keyCode: kVK_ANSI_E, flags: hwLeftCtrl) == true)
        #expect(toggleActions == [.start, .stop])

        var holdActions: [HotkeyAction] = []
        let holdMonitor = HotkeyMonitor(
            shortcut: ctrlE,
            triggerMode: .hold,
            flagsProvider: { [] },
            onAction: { holdActions.append($0) }
        )

        #expect(holdMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: hwLeftCtrl) == false)
        #expect(holdMonitor.handleEvent(type: .keyDown, keyCode: kVK_ANSI_E, flags: hwLeftCtrl, isRepeat: false) == true)
        #expect(holdMonitor.handleEvent(type: .keyDown, keyCode: kVK_ANSI_E, flags: hwLeftCtrl, isRepeat: true) == true)
        #expect(holdMonitor.handleEvent(type: .keyUp, keyCode: kVK_ANSI_E, flags: hwLeftCtrl) == true)
        #expect(holdMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: .maskNonCoalesced) == false)
        #expect(holdActions == [.start, .stop])

        // Releasing Control before E also stops cleanly in hold mode
        #expect(holdMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: hwLeftCtrl) == false)
        #expect(holdMonitor.handleEvent(type: .keyDown, keyCode: kVK_ANSI_E, flags: hwLeftCtrl, isRepeat: false) == true)
        #expect(holdMonitor.handleEvent(type: .flagsChanged, keyCode: kVK_Control, flags: .maskNonCoalesced) == false)
        #expect(holdMonitor.handleEvent(type: .keyUp, keyCode: kVK_ANSI_E, flags: .maskNonCoalesced) == true)
        #expect(holdActions == [.start, .stop, .start, .stop])
    }

    @Test
    func eventTapLifecycleAllowsImmediateRestartBeforePreviousRunLoopExits() throws {
        var lifecycle = EventTapLifecycleState()

        let firstStart = lifecycle.beginStart()
        let firstGen = try #require(firstStart)
        #expect(lifecycle.commitStart(generation: firstGen, mode: .listenOnlyTap) == true)
        #expect(lifecycle.activeMode == .listenOnlyTap)

        // Stop and immediately restart before the old thread finishes unwinding CFRunLoopRun
        lifecycle.stop()
        #expect(lifecycle.activeMode == .inactive)

        let secondStart = lifecycle.beginStart()
        let secondGen = try #require(secondStart)
        #expect(lifecycle.commitStart(generation: secondGen, mode: .activeTap) == true)
        #expect(lifecycle.activeMode == .activeTap)

        // Delayed cleanup / callback from the old generation must NOT clobber the active tap
        lifecycle.markStoppedFromCallback(generation: firstGen)
        #expect(lifecycle.activeMode == .activeTap)
        #expect(lifecycle.finishRunLoop(generation: firstGen) == false)
        #expect(lifecycle.activeMode == .activeTap)
        #expect(lifecycle.isCurrent(generation: firstGen) == false)
        #expect(lifecycle.isCurrent(generation: secondGen) == true)

        // Stopping during an in-flight start cancels the stale start cleanly
        lifecycle.stop()
        let thirdStart = lifecycle.beginStart()
        let thirdGen = try #require(thirdStart)
        lifecycle.stop()
        #expect(lifecycle.commitStart(generation: thirdGen, mode: .activeTap) == false)
        #expect(lifecycle.activeMode == .inactive)
    }
}
