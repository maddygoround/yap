import AppKit
import Testing
import YapMac

@Suite
struct OverlayPanelConfigTests {
    @Test @MainActor
    func overlayPanelNeverStealsFocusAndFloatsOverFullscreenSpaces() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()
        defer { panel.orderOut(nil) }

        #expect(panel.styleMask.contains(.borderless))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.level == .screenSaver)
        #expect(panel.collectionBehavior.contains([
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]))
        #expect(panel.isFloatingPanel == true)
        #expect(panel.hidesOnDeactivate == false)
        #expect(panel.ignoresMouseEvents == false)
        #expect(panel.canBecomeKey == false)
        #expect(panel.canBecomeMain == false)
        #expect(panel.isOpaque == false)
        #expect(panel.backgroundColor == .clear)
        #expect(panel.hasShadow == true)
    }

    @Test @MainActor
    func overlayPanelAllowsClicksOnlyWhileSessionIsActive() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()
        defer { panel.orderOut(nil) }

        panel.update(state: .listening(committedText: "", partialText: "", audioLevel: 0.1), language: "en")
        #expect(panel.ignoresMouseEvents == false)

        panel.update(state: .finalizing, language: "en")
        #expect(panel.ignoresMouseEvents == false)

        panel.update(state: .cancelled(reason: "Cancelled"), language: "en")
        #expect(panel.ignoresMouseEvents == true)

        panel.update(state: .idle, language: "en")
        #expect(panel.isVisible == false)
    }

    @Test @MainActor
    func idleUpdateHidesOverlayPanel() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()

        panel.update(state: .idle, language: "en")
        #expect(panel.isVisible == false)
    }

    @Test
    func waveformBarHeightReactsClearlyToTypicalSpeechRMS() {
        let resting = OverlayPanel.waveformBarHeight(for: 0.0, multiplier: 1.0)
        let speech = OverlayPanel.waveformBarHeight(for: 0.08, multiplier: 1.0)
        let loud = OverlayPanel.waveformBarHeight(for: 1.0, multiplier: 1.0)

        #expect(resting == OverlayPanel.waveformRestingBarHeight)
        #expect(OverlayPanel.waveformBarHeight(for: -0.2, multiplier: 1.0) == OverlayPanel.waveformRestingBarHeight)
        #expect(OverlayPanel.waveformBarHeight(for: .nan, multiplier: 1.0) == OverlayPanel.waveformRestingBarHeight)
        #expect(speech > resting + 6.0)
        #expect(speech < OverlayPanel.waveformMaxBarHeight)
        #expect(loud == OverlayPanel.waveformMaxBarHeight)
    }
}
