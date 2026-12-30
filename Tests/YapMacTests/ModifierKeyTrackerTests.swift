import ApplicationServices
import Carbon.HIToolbox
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
}
