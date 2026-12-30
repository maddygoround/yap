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
        #expect(panel.ignoresMouseEvents == true)
        #expect(panel.canBecomeKey == false)
        #expect(panel.canBecomeMain == false)
        #expect(panel.isOpaque == false)
        #expect(panel.backgroundColor == .clear)
        #expect(panel.hasShadow == true)
    }

    @Test @MainActor
    func idleUpdateHidesOverlayPanel() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()

        panel.update(state: .idle, language: "en")
        #expect(panel.isVisible == false)
    }
}
