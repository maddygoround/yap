import Foundation
import Testing
import YapEngine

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
        let wav = makeStereoPCM16WAV(sampleRate: 44_100, durationSec: 0.5, frequencyHz: 440.0)
        let samples = try AudioConverter.decodeWAVTo16kMonoFloat(wav)

        #expect(abs(samples.count - 8_000) <= 64)
        #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        let peak = samples.map(abs).max() ?? 0
        #expect(peak > 0.1)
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

    private func makeStereoPCM16WAV(sampleRate: UInt32, durationSec: Double, frequencyHz: Double) -> Data {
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
            let phase = 2.0 * Double.pi * frequencyHz * Double(frame) / Double(sampleRate)
            let sample = Int16((sin(phase) * 0.5 * 32_767.0).rounded())
            appendLE(sample, to: &data)
            appendLE(sample, to: &data)
        }
        return data
    }

    private func appendLE<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
