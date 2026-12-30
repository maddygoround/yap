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

        panel.update(state: .error(message: "Microphone unavailable"), language: "en")
        #expect(panel.ignoresMouseEvents == true)

        panel.update(state: .idle, language: "en")
        #expect(panel.isVisible == false)
    }

    @Test @MainActor
    func detachedControlsListeningKeepsStableFrameWithoutTextResizeChurn() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()
        defer { panel.orderOut(nil) }

        var stopped = false
        var cancelled = false
        panel.onStop = { stopped = true }
        panel.onCancel = { cancelled = true }

        #expect(OverlayPanel.waveformBarCount == 7)

        panel.update(
            state: .listening(committedText: "", partialText: "", audioLevel: 0.05),
            language: "en",
            shortcutHint: "Release Right ⌥"
        )
        let initialFrame = panel.frame

        panel.update(
            state: .listening(
                committedText: "A much longer sentence that used to widen the overlay capsule",
                partialText: "and keep shifting its window frame while speaking",
                audioLevel: 0.65
            ),
            language: "es",
            shortcutHint: "Tap Right ⌥"
        )

        #expect(panel.frame == initialFrame)
        panel.onStop?()
        panel.onCancel?()
        #expect(stopped == true)
        #expect(cancelled == true)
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

    @Test @MainActor
    func overlayVisualEffectSubviewsAcceptFirstMouseWithoutFocusTheft() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()
        defer { panel.orderOut(nil) }

        panel.onStop = {}
        panel.onCancel = {}
        panel.update(state: .listening(committedText: "", partialText: "", audioLevel: 0.2), language: "en")
        panel.contentView?.layoutSubtreeIfNeeded()

        func collectViews(in root: NSView) -> [NSView] {
            [root] + root.subviews.flatMap { collectViews(in: $0) }
        }

        guard let contentView = panel.contentView else {
            Issue.record("Expected contentView on OverlayPanel")
            return
        }
        #expect(contentView.acceptsFirstMouse(for: nil) == true)

        let visualEffects = collectViews(in: contentView).compactMap { $0 as? NSVisualEffectView }
        #expect(!visualEffects.isEmpty)
        for view in visualEffects {
            #expect(view.acceptsFirstMouse(for: nil) == true)
        }
    }
}
