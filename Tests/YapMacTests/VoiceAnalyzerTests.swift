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
        // Fundamental + gentle 2nd & 3rd harmonics to resemble human vocal timbre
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
    func normalizedLoudnessGatesRoomFloorAndPreservesSpeechDynamicRange() {
        #expect(VoiceAnalyzer.normalizedLoudness(rms: 0.0) == 0.0)
        #expect(VoiceAnalyzer.normalizedLoudness(rms: -0.5) == 0.0)
        #expect(VoiceAnalyzer.normalizedLoudness(rms: .nan) == 0.0)
        #expect(VoiceAnalyzer.normalizedLoudness(rms: .infinity) == 0.0)
        #expect(VoiceAnalyzer.normalizedLoudness(rms: 0.001) == 0.0)

        let quiet = VoiceAnalyzer.normalizedLoudness(rms: 0.015)
        let conversational = VoiceAnalyzer.normalizedLoudness(rms: 0.045)
        let loud = VoiceAnalyzer.normalizedLoudness(rms: 0.22)

        #expect(quiet > 0.30)
        #expect(conversational > quiet + 0.15)
        #expect(conversational < 0.90)
        #expect(loud == 1.0)
    }

    @Test
    func detectsFundamentalPitchAcrossLowMidAndHighVoices() {
        let lowAnalyzer = VoiceAnalyzer()
        let lowTelemetry = lowAnalyzer.analyze(samples: makeVoicedWave(frequencyHz: 110, sampleCount: 960))
        let low = lowTelemetry.latestFrame

        let midAnalyzer = VoiceAnalyzer()
        let midTelemetry = midAnalyzer.analyze(samples: makeVoicedWave(frequencyHz: 185, sampleCount: 960))
        let mid = midTelemetry.latestFrame

        let highAnalyzer = VoiceAnalyzer()
        let highTelemetry = highAnalyzer.analyze(samples: makeVoicedWave(frequencyHz: 310, sampleCount: 960))
        let high = highTelemetry.latestFrame

        #expect(abs(low.pitchHz - 110) < 6)
        #expect(abs(mid.pitchHz - 185) < 9)
        #expect(abs(high.pitchHz - 310) < 15)

        #expect(low.pitchConfidence > 0.7)
        #expect(mid.pitchConfidence > 0.7)
        #expect(high.pitchConfidence > 0.7)

        #expect(low.normalizedPitch < 0.35)
        #expect(mid.normalizedPitch > 0.45 && mid.normalizedPitch < 0.65)
        #expect(high.normalizedPitch > 0.75)
        #expect(low.normalizedPitch < mid.normalizedPitch)
        #expect(mid.normalizedPitch < high.normalizedPitch)
    }

    @Test
    func chunksLongAudioBufferIntoSequentialTwentyMillisecondFrames() {
        let analyzer = VoiceAnalyzer()
        let silence = [Float](repeating: 0, count: 640) // 40 ms
        let tone = makeVoicedWave(frequencyHz: 220, amplitude: 0.09, sampleCount: 960) // 60 ms
        let telemetry = analyzer.analyze(samples: silence + tone)

        #expect(telemetry.frames.count == 5)
        #expect(telemetry.frames[0].level == 0)
        #expect(telemetry.frames[1].level == 0)
        #expect(telemetry.frames[2].level > 0.5)
        #expect(telemetry.frames[4].level > 0.5)
        #expect(abs(telemetry.frames[4].pitchHz - 220) < 12)
        for frame in telemetry.frames {
            #expect(abs(frame.duration - 0.02) < 0.0001)
        }
    }

    @Test
    func handlesSilenceAndUnvoicedNoiseWithoutFalsePitchOrNaN() {
        let analyzer = VoiceAnalyzer()
        let silent = analyzer.analyze(samples: [Float](repeating: 0, count: 640))
        #expect(silent.latestFrame.level == 0)
        #expect(silent.latestFrame.pitchHz == 0)
        #expect(silent.latestFrame.pitchConfidence == 0)

        let noise = analyzer.analyze(samples: makeDeterministicNoise(amplitude: 0.12, sampleCount: 960))
        let frame = noise.latestFrame
        #expect(frame.level > 0.4)
        #expect(frame.pitchConfidence < 0.35)
        #expect(frame.level.isFinite && frame.pitchHz.isFinite && frame.normalizedPitch.isFinite)
    }

    @Test
    func tracksPitchAcrossShortStreamingChunksUsingRollingWindow() {
        let analyzer = VoiceAnalyzer()
        let fullWave = makeVoicedWave(frequencyHz: 140, amplitude: 0.08, sampleCount: 1024)
        var latest = VoiceFrame.silent

        for start in stride(from: 0, to: fullWave.count, by: 256) {
            let chunk = Array(fullWave[start..<min(start + 256, fullWave.count)])
            latest = analyzer.analyze(samples: chunk).latestFrame
        }

        #expect(latest.level > 0.45)
        #expect(abs(latest.pitchHz - 140) < 8)
        #expect(latest.pitchConfidence > 0.7)
    }
}
