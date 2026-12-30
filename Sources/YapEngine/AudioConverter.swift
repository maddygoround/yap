import AVFoundation
import Foundation

public enum AudioConverter {
    public static let targetSampleRate: Double = 16_000
    private static let readChunkFrames: AVAudioFrameCount = 16_384
    private static let maxReserveFrames = 16_000 * 60

    public static func decodeRawPCM(_ data: Data, format: AudioSampleFormat) throws -> [Float] {
        switch format {
        case .pcmF32LE:
            guard data.count % 4 == 0 else {
                throw YapEngineError.invalidAudioFormat("pcm_f32le buffer length \(data.count) is not a multiple of 4")
            }
            return try data.withUnsafeBytes { raw in
                let sampleCount = raw.count / 4
                var samples = [Float]()
                samples.reserveCapacity(sampleCount)
                for index in 0..<sampleCount {
                    let offset = index * 4
                    let bits =
                        UInt32(raw[offset])
                        | (UInt32(raw[offset + 1]) << 8)
                        | (UInt32(raw[offset + 2]) << 16)
                        | (UInt32(raw[offset + 3]) << 24)
                    let value = Float(bitPattern: bits)
                    guard value.isFinite else {
                        throw YapEngineError.invalidAudioFormat("pcm_f32le sample at index \(index) is not finite")
                    }
                    samples.append(clamp(value))
                }
                return samples
            }

        case .pcmS16LE:
            guard data.count % 2 == 0 else {
                throw YapEngineError.invalidAudioFormat("pcm_s16le buffer length \(data.count) is not a multiple of 2")
            }
            return data.withUnsafeBytes { raw in
                let sampleCount = raw.count / 2
                var samples = [Float]()
                samples.reserveCapacity(sampleCount)
                for index in 0..<sampleCount {
                    let offset = index * 2
                    let bits = UInt16(raw[offset]) | (UInt16(raw[offset + 1]) << 8)
                    let sample = Int16(bitPattern: bits)
                    samples.append(clamp(Float(sample) / 32_768.0))
                }
                return samples
            }
        }
    }

    public static func decodeWAVTo16kMonoFloat(_ data: Data) throws -> [Float] {
        guard hasRIFFWAVEHeader(data) else {
            throw YapEngineError.invalidAudioFormat("Input is not a valid RIFF/WAVE file")
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("yap-\(UUID().uuidString).wav")
        do {
            try data.write(to: tempURL, options: .atomic)
        } catch {
            throw YapEngineError.invalidAudioFormat("Failed writing temporary WAV file: \(error.localizedDescription)")
        }
        defer {
            try? FileManager.default.removeItem(at: tempURL)
        }

        let audioFile: AVAudioFile
        do {
            audioFile = try AVAudioFile(forReading: tempURL)
        } catch {
            throw YapEngineError.invalidAudioFormat("Failed parsing WAV file: \(error.localizedDescription)")
        }

        let inputFormat = audioFile.processingFormat
        guard audioFile.length > 0,
              inputFormat.sampleRate.isFinite,
              inputFormat.sampleRate > 0,
              inputFormat.channelCount > 0
        else {
            throw YapEngineError.invalidAudioFormat("WAV contains no valid audio frames")
        }

        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw YapEngineError.invalidAudioFormat("Failed creating 16 kHz mono Float32 target format")
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw YapEngineError.invalidAudioFormat("Unsupported WAV format conversion from \(inputFormat)")
        }
        converter.downmix = true

        guard
            let readBuffer = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: readChunkFrames),
            let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: readChunkFrames)
        else {
            throw YapEngineError.invalidAudioFormat("Failed allocating audio conversion buffers")
        }

        let estimatedOutputFrames = boundedReserveFrameCount(
            inputFrames: audioFile.length,
            inputSampleRate: inputFormat.sampleRate,
            sourceByteCount: data.count
        )
        var samples = [Float]()
        samples.reserveCapacity(estimatedOutputFrames)

        var inputExhausted = false
        var readError: Error?

        while true {
            outputBuffer.frameLength = 0
            var conversionError: NSError?

            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if inputExhausted {
                    outStatus.pointee = .endOfStream
                    return nil
                }

                let remaining = audioFile.length - audioFile.framePosition
                if remaining <= 0 {
                    inputExhausted = true
                    outStatus.pointee = .endOfStream
                    return nil
                }

                let framesToRead = AVAudioFrameCount(min(Int64(readChunkFrames), remaining))
                do {
                    try audioFile.read(into: readBuffer, frameCount: framesToRead)
                } catch {
                    readError = error
                    inputExhausted = true
                    outStatus.pointee = .endOfStream
                    return nil
                }

                if readBuffer.frameLength == 0 {
                    inputExhausted = true
                    outStatus.pointee = .endOfStream
                    return nil
                }

                outStatus.pointee = .haveData
                return readBuffer
            }

            if let readError {
                throw YapEngineError.invalidAudioFormat("Failed reading WAV frames: \(readError.localizedDescription)")
            }
            if let conversionError {
                throw YapEngineError.invalidAudioFormat("WAV conversion failed: \(conversionError.localizedDescription)")
            }

            if outputBuffer.frameLength > 0 {
                guard let channelData = outputBuffer.floatChannelData?[0] else {
                    throw YapEngineError.invalidAudioFormat("Converted audio buffer missing Float32 channel data")
                }
                let count = Int(outputBuffer.frameLength)
                for index in 0..<count {
                    let value = channelData[index]
                    guard value.isFinite else {
                        throw YapEngineError.invalidAudioFormat("Converted WAV produced non-finite sample")
                    }
                    samples.append(clamp(value))
                }
            }

            switch status {
            case .haveData, .inputRanDry:
                if inputExhausted && outputBuffer.frameLength == 0 {
                    guard !samples.isEmpty else {
                        throw YapEngineError.invalidAudioFormat("WAV contains no decodable audio samples")
                    }
                    return samples
                }
            case .endOfStream:
                guard !samples.isEmpty else {
                    throw YapEngineError.invalidAudioFormat("WAV contains no decodable audio samples")
                }
                return samples
            case .error:
                throw YapEngineError.invalidAudioFormat("WAV conversion failed with unknown error")
            @unknown default:
                throw YapEngineError.invalidAudioFormat("WAV conversion returned unexpected status \(status.rawValue)")
            }
        }
    }

    static func boundedReserveFrameCount(
        inputFrames: AVAudioFramePosition,
        inputSampleRate: Double,
        sourceByteCount: Int
    ) -> Int {
        guard inputFrames > 0, inputSampleRate.isFinite, inputSampleRate > 0 else { return 0 }
        let ceiling = min(max(sourceByteCount, 0), maxReserveFrames)
        let estimate = (Double(inputFrames) * (targetSampleRate / inputSampleRate)).rounded(.up) + 64
        guard estimate.isFinite, estimate > 0 else { return 0 }
        return Int(min(estimate, Double(ceiling)))
    }

    private static func hasRIFFWAVEHeader(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let header = Array(data.prefix(12))
        return header[0] == 0x52 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x46
            && header[8] == 0x57 && header[9] == 0x41 && header[10] == 0x56 && header[11] == 0x45
    }

    private static func clamp(_ value: Float) -> Float {
        min(max(value, -1.0), 1.0)
    }
}
