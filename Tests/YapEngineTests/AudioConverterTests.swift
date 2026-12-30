import Foundation
import Testing
@testable import YapEngine

@Suite
struct AudioConverterTests {
    @Test
    func decodeRawPCMFloat32AndInt16() throws {
        let floatInputs: [Float] = [-1.5, -0.5, 0.0, 0.5, 1.5]
        var floatData = Data()
        for value in floatInputs {
            var le = value.bitPattern.littleEndian
            withUnsafeBytes(of: &le) { floatData.append(contentsOf: $0) }
        }
        let decodedFloats = try AudioConverter.decodeRawPCM(floatData, format: .pcmF32LE)
        #expect(decodedFloats == [-1.0, -0.5, 0.0, 0.5, 1.0])

        let intInputs: [Int16] = [.min, -16_384, 0, 16_384, .max]
        var intData = Data()
        for value in intInputs {
            var le = value.littleEndian
            withUnsafeBytes(of: &le) { intData.append(contentsOf: $0) }
        }
        let decodedInts = try AudioConverter.decodeRawPCM(intData, format: .pcmS16LE)
        #expect(decodedInts.count == intInputs.count)
        #expect(decodedInts.allSatisfy { $0 >= -1.0 && $0 <= 1.0 })
        #expect(decodedInts[0] == -1.0)
        #expect(abs(decodedInts[1] + 0.5) < 0.001)
        #expect(decodedInts[2] == 0.0)
        #expect(abs(decodedInts[3] - 0.5) < 0.001)
        #expect(decodedInts[4] > 0.999)

        #expect(throws: YapEngineError.self) {
            _ = try AudioConverter.decodeRawPCM(Data([0x01, 0x02, 0x03]), format: .pcmF32LE)
        }
        do {
            _ = try AudioConverter.decodeRawPCM(Data([0x01]), format: .pcmS16LE)
            Issue.record("Expected invalidAudioFormat for odd-byte pcm_s16le buffer")
        } catch let error as YapEngineError {
            guard case .invalidAudioFormat = error else {
                Issue.record("Unexpected YapEngineError: \(error)")
                return
            }
        }
    }

    @Test
    func decode44100StereoWAVResamplesTo16kMono() throws {
        let wav = makeStereoPCM16WAV(
            sampleRate: 44_100,
            durationSec: 0.5,
            leftFrequencyHz: nil,
            rightFrequencyHz: 440.0
        )
        let samples = try AudioConverter.decodeWAVTo16kMonoFloat(wav)

        #expect(abs(samples.count - 8_000) <= 64)
        #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        let peak = samples.map(abs).max() ?? 0
        #expect(peak > 0.1)
    }

    @Test
    func decodeInflatedAndZeroRateWAVHeadersDoNotTrap() {
        var inflated = makeStereoPCM16WAV(
            sampleRate: 44_100,
            durationSec: 0.01,
            leftFrequencyHz: 440.0,
            rightFrequencyHz: 440.0
        )
        let hugeSizeLE = UInt32(0x7FFF_0000).littleEndian
        withUnsafeBytes(of: hugeSizeLE) { bytes in
            inflated.replaceSubrange(4..<8, with: bytes)
            inflated.replaceSubrange(40..<44, with: bytes)
        }

        do {
            let samples = try AudioConverter.decodeWAVTo16kMonoFloat(inflated)
            #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        } catch let error as YapEngineError {
            guard case .invalidAudioFormat = error else {
                Issue.record("Unexpected YapEngineError for inflated WAV header: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type for inflated WAV header: \(error)")
        }

        var zeroRate = makeStereoPCM16WAV(
            sampleRate: 16_000,
            durationSec: 0.01,
            leftFrequencyHz: 440.0,
            rightFrequencyHz: 440.0
        )
        let zeroLE = UInt32(0).littleEndian
        withUnsafeBytes(of: zeroLE) { bytes in
            zeroRate.replaceSubrange(24..<28, with: bytes)
        }
        do {
            _ = try AudioConverter.decodeWAVTo16kMonoFloat(zeroRate)
            Issue.record("Expected invalidAudioFormat for zero-sample-rate WAV")
        } catch let error as YapEngineError {
            guard case .invalidAudioFormat = error else {
                Issue.record("Unexpected YapEngineError for zero-rate WAV: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type for zero-rate WAV: \(error)")
        }

        #expect(AudioConverter.boundedReserveFrameCount(
            inputFrames: Int64.max,
            inputSampleRate: Double.leastNonzeroMagnitude,
            sourceByteCount: 256
        ) == 0)
        #expect(AudioConverter.boundedReserveFrameCount(
            inputFrames: Int64.max,
            inputSampleRate: 1.0,
            sourceByteCount: 10_000_000
        ) == 960_000)
        #expect(AudioConverter.boundedReserveFrameCount(
            inputFrames: 22_050,
            inputSampleRate: Double.infinity,
            sourceByteCount: 100_000
        ) == 0)
        #expect(AudioConverter.boundedReserveFrameCount(
            inputFrames: 100,
            inputSampleRate: 1.0,
            sourceByteCount: 444
        ) == 444)
    }

    @Test
    func decodeTruncatedWAVThrowsInvalidAudio() {
        let truncatedHeader = Data("RIFF\u{00}\u{00}\u{00}\u{00}WAVEfmt ".utf8)
        let randomBytes = Data((0..<20).map { UInt8($0 &* 13 &+ 7) })

        for badData in [truncatedHeader, randomBytes, Data()] {
            do {
                _ = try AudioConverter.decodeWAVTo16kMonoFloat(badData)
                Issue.record("Expected invalidAudioFormat for invalid WAV of \(badData.count) bytes")
            } catch let error as YapEngineError {
                guard case .invalidAudioFormat = error else {
                    Issue.record("Unexpected YapEngineError: \(error)")
                    return
                }
            } catch {
                Issue.record("Unexpected error type: \(error)")
            }
        }
    }

    private func makeStereoPCM16WAV(
        sampleRate: UInt32,
        durationSec: Double,
        leftFrequencyHz: Double?,
        rightFrequencyHz: Double?
    ) -> Data {
        let channels: UInt16 = 2
        let bitsPerSample: UInt16 = 16
        let bytesPerSample = bitsPerSample / 8
        let frameCount = Int(Double(sampleRate) * durationSec)
        let dataSize = UInt32(frameCount * Int(channels) * Int(bytesPerSample))
        let byteRate = sampleRate * UInt32(channels) * UInt32(bytesPerSample)
        let blockAlign = channels * bytesPerSample

        var data = Data()
        data.append(contentsOf: "RIFF".utf8)
        appendLE(UInt32(36) + dataSize, to: &data)
        data.append(contentsOf: "WAVE".utf8)
        data.append(contentsOf: "fmt ".utf8)
        appendLE(UInt32(16), to: &data)
        appendLE(UInt16(1), to: &data)
        appendLE(channels, to: &data)
        appendLE(sampleRate, to: &data)
        appendLE(byteRate, to: &data)
        appendLE(blockAlign, to: &data)
        appendLE(bitsPerSample, to: &data)
        data.append(contentsOf: "data".utf8)
        appendLE(dataSize, to: &data)

        for frame in 0..<frameCount {
            let leftSample: Int16 = leftFrequencyHz.map { freq in
                let phase = 2.0 * Double.pi * freq * Double(frame) / Double(sampleRate)
                return Int16((sin(phase) * 0.5 * 32_767.0).rounded())
            } ?? 0
            let rightSample: Int16 = rightFrequencyHz.map { freq in
                let phase = 2.0 * Double.pi * freq * Double(frame) / Double(sampleRate)
                return Int16((sin(phase) * 0.5 * 32_767.0).rounded())
            } ?? 0
            appendLE(leftSample, to: &data)
            appendLE(rightSample, to: &data)
        }
        return data
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
