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
            VoiceFrame(level: 0.72, pitchHz: 240, normalizedPitch: 0.68, pitchConfidence: 0.9, duration: 0.011),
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
    func harmonicSilkWeightsShiftSmoothlyAcrossLowMidAndHighPitchWithoutAccordion() {
        let resting = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: 0.0)
        let quietSpeech = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: 0.4)
        let loudSpeech = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: 1.0)

        #expect(resting == OverlayPanel.ribbonRestingAmplitude)
        #expect(OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: -0.5) == resting)
        #expect(OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: .nan) == resting)
        #expect(quietSpeech > resting + 2.5)
        #expect(loudSpeech > quietSpeech)
        #expect(loudSpeech <= OverlayPanel.ribbonMaxAmplitude)

        let low = OverlayPanel.harmonicSilkWeights(forNormalizedPitch: 0.10)
        let mid = OverlayPanel.harmonicSilkWeights(forNormalizedPitch: 0.50)
        let high = OverlayPanel.harmonicSilkWeights(forNormalizedPitch: 0.90)
        let nanWeights = OverlayPanel.harmonicSilkWeights(forNormalizedPitch: .nan)

        // Sum always normalized to 1.0
        #expect(abs((low.low + low.mid + low.high) - 1.0) < 0.001)
        #expect(abs((mid.low + mid.mid + mid.high) - 1.0) < 0.001)
        #expect(abs((high.low + high.mid + high.high) - 1.0) < 0.001)

        // Deep voice dominates low arch; mid dominates center; high dominates upper harmonic
        #expect(low.low > 0.65 && low.high == 0)
        #expect(mid.mid > 0.55)
        #expect(high.high > 0.75 && high.low == 0)
        #expect(nanWeights == mid)
    }

    @Test @MainActor
    func overlayVisualEffectAndRibbonSubviewsAcceptFirstMouseWithoutFocusTheft() {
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

        let allViews = collectViews(in: contentView)
        let visualEffects = allViews.compactMap { $0 as? NSVisualEffectView }
        #expect(!visualEffects.isEmpty)
        for view in visualEffects {
            #expect(view.acceptsFirstMouse(for: nil) == true)
        }

        let ribbonViews = allViews.compactMap { $0 as? HarmonicSilkRibbonNSView }
        #expect(ribbonViews.count == 1)
        #expect(ribbonViews[0].acceptsFirstMouse(for: nil) == true)
        #expect(ribbonViews[0].ribbonLayerCount == 3)
        #expect(ribbonViews[0].activePreferredFrameRateRange.preferred == 120)
        #expect(ribbonViews[0].activePreferredFrameRateRange.minimum == 60)
    }

    @Test @MainActor
    func overlayListeningTranscriptUpdatesDoNotTriggerSwiftUIPublishedChurn() {
        _ = NSApplication.shared
        let panel = OverlayPanel.makePanel()
        defer { panel.orderOut(nil) }

        panel.update(state: .listening(committedText: "", partialText: "", audioLevel: 0.05), language: "en")
        let initialPublishes = panel.debugViewStatePublishCount

        for idx in 1...15 {
            panel.update(
                state: .listening(
                    committedText: "word \(idx)",
                    partialText: "partial \(idx)",
                    audioLevel: Float(idx) * 0.03
                ),
                language: "en"
            )
        }

        #expect(panel.debugViewStatePublishCount == initialPublishes)

        panel.update(state: .finalizing, language: "en")
        #expect(panel.debugViewStatePublishCount == initialPublishes + 1)
    }

    @Test @MainActor
    func harmonicSilkSpringTracksLoudnessAndPitchAt120HzWithoutOvershootOrLag() {
        let motion = WhisperRibbonMotionState()
        var t = 100.0
        let lowTelemetry = VoiceTelemetry(frames: [
            VoiceFrame(level: 0.85, pitchHz: 95, normalizedPitch: 0.15, pitchConfidence: 0.92, duration: 0.011),
        ])
        let highTelemetry = VoiceTelemetry(frames: [
            VoiceFrame(level: 0.85, pitchHz: 185, normalizedPitch: 0.92, pitchConfidence: 0.95, duration: 0.011),
        ])

        // Stream 10.6ms telemetry over a 220 ms low-pitch syllable @ 120 Hz display refresh
        for frameIndex in 0..<26 {
            if frameIndex % 2 == 0 {
                motion.enqueue(lowTelemetry, now: t)
            }
            t += 1.0 / 120.0
            motion.step(now: t)
            // Critically damped spring must never overshoot target 0.85
            #expect(motion.smoothedLevel <= 0.86)
        }
        let lowLevel = motion.smoothedLevel
        let lowPitch = motion.smoothedPitch
        let phaseBeforeLow = motion.phaseFast
        t += 1.0 / 120.0
        motion.step(now: t)
        let lowFastDelta = motion.phaseFast - phaseBeforeLow

        #expect(lowLevel > 0.78)
        #expect(lowPitch < 0.28)

        // Shift to high-pitch syllable over 250 ms at same loudness
        for frameIndex in 0..<30 {
            if frameIndex % 2 == 0 {
                motion.enqueue(highTelemetry, now: t)
            }
            t += 1.0 / 120.0
            motion.step(now: t)
        }
        let highPitch = motion.smoothedPitch
        let phaseBeforeHigh = motion.phaseFast
        t += 1.0 / 120.0
        motion.step(now: t)
        let highFastDelta = motion.phaseFast - phaseBeforeHigh

        #expect(highPitch > 0.75)
        #expect(highFastDelta > lowFastDelta * 1.1)

        // Silence decays smoothly back near zero without ringing
        for _ in 0..<60 { // 500 ms @ 120 Hz
            t += 1.0 / 120.0
            motion.step(now: t)
            #expect(motion.smoothedLevel >= -0.001)
        }
        #expect(motion.smoothedLevel < 0.08)
    }
}
