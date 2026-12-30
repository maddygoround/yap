import AppKit
import Testing
@testable import YapMac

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
    func whisperRibbonListeningIsCompactAndKeepsStableFrameWithoutTextResizeChurn() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()
        defer { panel.orderOut(nil) }

        var stopped = false
        var cancelled = false
        panel.onStop = { stopped = true }
        panel.onCancel = { cancelled = true }

        panel.update(
            state: .listening(committedText: "", partialText: "", audioLevel: 0.05),
            language: "en",
            shortcutHint: "Release Right ⌥"
        )
        let initialFrame = panel.frame
        #expect(initialFrame.height == OverlayPanel.compactHeight)
        #expect(OverlayPanel.compactHeight == 30)
        #expect(initialFrame.width <= 150)

        panel.pushAudioTelemetry(VoiceTelemetry(frames: [
            VoiceFrame(level: 0.72, pitchHz: 240, normalizedPitch: 0.68, pitchConfidence: 0.9, duration: 0.02),
        ]))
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
    func ribbonAmplitudeAndWaveCyclesReactToLoudnessAndPitch() {
        let resting = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: 0.0)
        let quietSpeech = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: 0.4)
        let loudSpeech = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: 1.0)

        #expect(resting == OverlayPanel.ribbonRestingAmplitude)
        #expect(OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: -0.5) == resting)
        #expect(OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: .nan) == resting)
        #expect(quietSpeech > resting + 3.0)
        #expect(loudSpeech > quietSpeech)
        #expect(loudSpeech <= OverlayPanel.ribbonMaxAmplitude)

        let lowPitchCycles = OverlayPanel.ribbonWaveCycles(forNormalizedPitch: 0.15)
        let midPitchCycles = OverlayPanel.ribbonWaveCycles(forNormalizedPitch: 0.50)
        let highPitchCycles = OverlayPanel.ribbonWaveCycles(forNormalizedPitch: 0.90)
        let nanPitchCycles = OverlayPanel.ribbonWaveCycles(forNormalizedPitch: .nan)

        #expect(lowPitchCycles < midPitchCycles)
        #expect(midPitchCycles < highPitchCycles)
        #expect(highPitchCycles - lowPitchCycles > 2.0)
        #expect(nanPitchCycles == midPitchCycles)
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

    @Test @MainActor
    func whisperRibbonMotionStateTracksLoudnessPitchAndDecaysOnSilence() {
        let motion = WhisperRibbonMotionState()
        let baseTime = 100.0

        // Low pitch voice frames
        motion.enqueue(
            VoiceTelemetry(frames: [
                VoiceFrame(level: 0.80, pitchHz: 105, normalizedPitch: 0.20, pitchConfidence: 0.92, duration: 0.02),
                VoiceFrame(level: 0.82, pitchHz: 105, normalizedPitch: 0.20, pitchConfidence: 0.92, duration: 0.02),
                VoiceFrame(level: 0.80, pitchHz: 105, normalizedPitch: 0.20, pitchConfidence: 0.92, duration: 0.02),
            ]),
            now: baseTime
        )
        var t = baseTime
        for _ in 0..<6 {
            t += 0.016
            motion.step(now: t)
        }
        let lowLevel = motion.smoothedLevel
        let lowPitch = motion.smoothedPitch
        let phaseBeforeLowStep = motion.primaryPhase
        motion.step(now: t + 0.016)
        let lowPhaseDelta = motion.primaryPhase - phaseBeforeLowStep
        t += 0.016

        #expect(lowLevel > 0.60)
        #expect(lowPitch < 0.35)

        // High pitch voice frames at similar loudness -> higher pitch and faster phase flow
        motion.enqueue(
            VoiceTelemetry(frames: [
                VoiceFrame(level: 0.80, pitchHz: 320, normalizedPitch: 0.87, pitchConfidence: 0.95, duration: 0.02),
                VoiceFrame(level: 0.82, pitchHz: 320, normalizedPitch: 0.87, pitchConfidence: 0.95, duration: 0.02),
                VoiceFrame(level: 0.80, pitchHz: 320, normalizedPitch: 0.87, pitchConfidence: 0.95, duration: 0.02),
                VoiceFrame(level: 0.80, pitchHz: 320, normalizedPitch: 0.87, pitchConfidence: 0.95, duration: 0.02),
                VoiceFrame(level: 0.80, pitchHz: 320, normalizedPitch: 0.87, pitchConfidence: 0.95, duration: 0.02),
            ]),
            now: t
        )
        for _ in 0..<10 {
            t += 0.016
            motion.step(now: t)
        }
        let highPitch = motion.smoothedPitch
        let phaseBeforeHighStep = motion.primaryPhase
        motion.step(now: t + 0.016)
        let highPhaseDelta = motion.primaryPhase - phaseBeforeHighStep
        t += 0.016

        #expect(highPitch > 0.70)
        #expect(highPitch > lowPitch + 0.35)
        #expect(highPhaseDelta > lowPhaseDelta * 1.2)

        // Silence timeout decays smoothed level back near rest
        for _ in 0..<30 {
            t += 0.02
            motion.step(now: t)
        }
        #expect(motion.smoothedLevel < 0.10)
    }
}
