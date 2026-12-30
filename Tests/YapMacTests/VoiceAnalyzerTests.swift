import Foundation
import Testing
@testable import YapMac

private func makeVoicedWave(
    frequencyHz: Double,
    amplitude: Float = 0.08,
    sampleCount: Int,
    sampleRate: Double = 16_000
) -> [Float] {
    (0..<sampleCount).map { index in
        let t = Double(index) / sampleRate
        let fundamental = sin(2.0 * .pi * frequencyHz * t)
        let second = 0.35 * sin(2.0 * .pi * (frequencyHz * 2.0) * t)
        let third = 0.15 * sin(2.0 * .pi * (frequencyHz * 3.0) * t)
        return amplitude * Float((fundamental + second + third) / 1.5)
    }
}

private func makeDeterministicNoise(amplitude: Float, sampleCount: Int) -> [Float] {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    return (0..<sampleCount).map { _ in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        let unit = Float(Double(state >> 33) / Double(1 << 31)) * 2.0 - 1.0
        return unit * amplitude
    }
}

@Suite
struct VoiceAnalyzerTests {
    @Test
    func syllableContrastAppliesCalibratedGateAndPowerCurve() {
        #expect(VoiceAnalyzer.applySyllableContrast(0.0) == 0.0)
        #expect(VoiceAnalyzer.applySyllableContrast(-0.3) == 0.0)
        #expect(VoiceAnalyzer.applySyllableContrast(.nan) == 0.0)
        #expect(VoiceAnalyzer.applySyllableContrast(0.04, contrast: 1.20) == 0.0)
        #expect(VoiceAnalyzer.applySyllableContrast(1.0, contrast: 1.20) == 1.0)

        let mid = VoiceAnalyzer.applySyllableContrast(0.55, contrast: 1.20)
        let high = VoiceAnalyzer.applySyllableContrast(0.85, contrast: 1.20)
        #expect(mid > 0.35 && mid < 0.60)
        #expect(high > mid + 0.25)
    }

    @Test
    func adaptsToQuietMacBookMicFloorAndTracksQuietSpeechAndPitch() {
        let analyzer = VoiceAnalyzer()

        // Prime with quiet room noise around -78 dB (RMS ~0.00013)
        let quietRoom = makeDeterministicNoise(amplitude: 0.00022, sampleCount: 640)
        let roomResult = analyzer.analyze(samples: quietRoom)
        #expect(roomResult.latestFrame.level < 0.05)

        // Quiet conversational speech around -45 dB (RMS ~0.0056) at 115 Hz
        // Previously hardcoded -52..-14 dB capped this at ~17% and dropped pitch!
        let quietSpeech = makeVoicedWave(frequencyHz: 115, amplitude: 0.011, sampleCount: 960)
        let speechResult = analyzer.analyze(samples: quietSpeech)
        let frame = speechResult.latestFrame

        #expect(frame.level > 0.65)
        #expect(abs(frame.pitchHz - 115) < 8)
        #expect(frame.pitchConfidence > 0.7)

        // Returning to quiet room noise drops cleanly back to zero
        let trailingRoom = analyzer.analyze(samples: quietRoom)
        #expect(trailingRoom.latestFrame.level < 0.05)
    }

    @Test
    func handlesFirstWordImmediatelyWithoutPriorSilencePriming() {
        let analyzer = VoiceAnalyzer()

        // User starts speaking mid-word (-45 dB) the millisecond dictation starts
        let immediateSpeech = makeVoicedWave(frequencyHz: 130, amplitude: 0.011, sampleCount: 960)
        let frame = analyzer.analyze(samples: immediateSpeech).latestFrame

        #expect(frame.level > 0.55)
        #expect(abs(frame.pitchHz - 130) < 8)
    }

    @Test
    func relativePitchNormalizesAroundSpeakersNaturalCenter() {
        let analyzer = VoiceAnalyzer()

        // Establish a deep speaker center around 115 Hz over ~1.5s of speech
        let baseTone = makeVoicedWave(frequencyHz: 115, amplitude: 0.04, sampleCount: 1600)
        for _ in 0..<15 {
            _ = analyzer.analyze(samples: baseTone)
        }
        let centerFrame = analyzer.analyze(samples: baseTone).latestFrame
        #expect(centerFrame.normalizedPitch > 0.42 && centerFrame.normalizedPitch < 0.58)

        // Drop low (85 Hz) -> moves strongly toward low end (< 0.25)
        let lowFrame = analyzer.analyze(samples: makeVoicedWave(frequencyHz: 85, amplitude: 0.04, sampleCount: 960)).latestFrame
        #expect(abs(lowFrame.pitchHz - 85) < 6)
        #expect(lowFrame.normalizedPitch < 0.25)

        // Rise high (175 Hz) -> moves strongly toward high end (> 0.75)
        let highFrame = analyzer.analyze(samples: makeVoicedWave(frequencyHz: 175, amplitude: 0.04, sampleCount: 960)).latestFrame
        #expect(abs(highFrame.pitchHz - 175) < 10)
        #expect(highFrame.normalizedPitch > 0.75)
    }

    @Test
    func chunksLongAudioBufferIntoSequentialSubFramesAndHandlesShortTenMsChunks() {
        let analyzer = VoiceAnalyzer()
        let silence = [Float](repeating: 0, count: 640) // 40 ms
        let tone = makeVoicedWave(frequencyHz: 220, amplitude: 0.08, sampleCount: 960) // 60 ms
        let telemetry = analyzer.analyze(samples: silence + tone)

        #expect(telemetry.frames.count == 5)
        #expect(telemetry.frames[0].level == 0)
        #expect(telemetry.frames[1].level == 0)
        #expect(telemetry.frames[4].level > 0.65)
        #expect(abs(telemetry.frames[4].pitchHz - 220) < 12)

        // Short ~10.6ms streaming chunks (170 samples @ 16kHz from AVAudioSinkNode)
        let streaming = VoiceAnalyzer()
        let wave = makeVoicedWave(frequencyHz: 140, amplitude: 0.05, sampleCount: 1020)
        var latest = VoiceFrame.silent
        for start in stride(from: 0, to: wave.count, by: 170) {
            let chunk = Array(wave[start..<min(start + 170, wave.count)])
            let out = streaming.analyze(samples: chunk)
            #expect(out.frames.count == 1)
            latest = out.latestFrame
        }
        #expect(latest.level > 0.60)
        #expect(abs(latest.pitchHz - 140) < 8)
        #expect(latest.pitchConfidence > 0.7)
    }

    @Test
    func handlesSilenceAndUnvoicedNoiseWithoutFalsePitchOrNaN() {
        let analyzer = VoiceAnalyzer()
        let silent = analyzer.analyze(samples: [Float](repeating: 0, count: 640))
        #expect(silent.latestFrame.level == 0)
        #expect(silent.latestFrame.pitchHz == 0)
        #expect(silent.latestFrame.pitchConfidence == 0)

        let noise = analyzer.analyze(samples: makeDeterministicNoise(amplitude: 0.08, sampleCount: 960))
        let frame = noise.latestFrame
        #expect(frame.level > 0.5)
        #expect(frame.pitchConfidence < 0.35)
        #expect(frame.level.isFinite && frame.pitchHz.isFinite && frame.normalizedPitch.isFinite)
    }

    @Test
    func sustainedContinuousSpeechDoesNotDriftNoiseFloorAndStallVisualizer() {
        let analyzer = VoiceAnalyzer()
        // Prime with quiet room (-72 dB)
        let quietRoom = makeDeterministicNoise(amplitude: 0.0004, sampleCount: 640)
        _ = analyzer.analyze(samples: quietRoom)

        // Simulate 12 seconds of continuous talking at ~-36 dB without pauses
        let speechChunk = makeVoicedWave(frequencyHz: 120, amplitude: 0.032, sampleCount: 320)
        var lastLevel: Float = 0
        for _ in 0..<600 {
            lastLevel = analyzer.analyze(samples: speechChunk).latestFrame.level
        }
        // Even after 12 seconds of uninterrupted speech, softer syllables (-44 dB) must stay responsive
        let softerSyllable = makeVoicedWave(frequencyHz: 120, amplitude: 0.012, sampleCount: 320)
        let softerLevel = analyzer.analyze(samples: softerSyllable).latestFrame.level

        #expect(lastLevel > 0.80)
        #expect(softerLevel > 0.50)
    }
}
