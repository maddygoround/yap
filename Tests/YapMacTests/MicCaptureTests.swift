import AVFoundation
import Foundation
import Testing
@testable import YapMac

@Suite
struct MicCaptureTests {
    @Test
    func copiesAudioBufferListIntoPCMBufferAndResamplesTenMsChunkTo16kMono() throws {
        guard let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ),
            let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 16_000,
                channels: 1,
                interleaved: false
            ),
            let converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        else {
            Issue.record("Failed to construct AVAudioFormat / AVAudioConverter")
            return
        }
        converter.downmix = true

        // 512 frames @ 48 kHz = 10.67 ms (standard macOS AVAudioSinkNode hardware IO slice)
        let frameCount: AVAudioFrameCount = 512
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
            Issue.record("Failed to allocate source buffer")
            return
        }
        sourceBuffer.frameLength = frameCount
        let left = sourceBuffer.floatChannelData![0]
        let right = sourceBuffer.floatChannelData![1]
        for index in 0..<Int(frameCount) {
            let t = Double(index) / 48_000.0
            let sample = Float(0.25 * sin(2.0 * .pi * 200.0 * t))
            left[index] = sample
            right[index] = sample
        }

        let copied = MicCapture.copyPCMBuffer(
            from: sourceBuffer.audioBufferList,
            frameCount: frameCount,
            format: inputFormat
        )
        guard let copied else {
            Issue.record("Expected copyPCMBuffer to succeed")
            return
        }
        #expect(copied.frameLength == frameCount)

        final class CaptureBox: @unchecked Sendable {
            let lock = NSLock()
            var samples: [Float] = []
            var level: Float = 0
        }
        let box = CaptureBox()
        let session = MicCaptureSession(
            converter: converter,
            inputFormat: inputFormat,
            outputFormat: targetFormat,
            onSamples: { samples, level in
                box.lock.withLock {
                    box.samples = samples
                    box.level = level
                }
            }
        )

        session.process(copied)

        let (samples, level) = box.lock.withLock { (box.samples, box.level) }
        // 512 @ 48kHz -> ~170 samples @ 16kHz (~10.67 ms)
        #expect(samples.count >= 150 && samples.count <= 190)
        #expect(level > 0.12 && level < 0.25)

        // Deactivated session drops any further audio cleanly
        session.deactivate()
        box.lock.withLock { box.samples = [] }
        session.process(copied)
        #expect(box.lock.withLock { box.samples.isEmpty })
    }
}
