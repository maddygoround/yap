import AVFoundation
import Foundation
import YapEngine

public protocol AudioCapturing: AnyObject {
    func start(onSamples: @escaping @Sendable ([Float], Float) -> Void) throws
    func stop()
}

public enum MicCaptureError: Error, LocalizedError, Equatable, Sendable {
    case invalidInputFormat
    case targetFormatCreationFailed
    case converterCreationFailed

    public var errorDescription: String? {
        switch self {
        case .invalidInputFormat:
            return "Microphone input format is unavailable or invalid."
        case .targetFormatCreationFailed:
            return "Failed to create 16 kHz mono Float32 target audio format."
        case .converterCreationFailed:
            return "Failed to create audio format converter for microphone input."
        }
    }
}

private final class TapSession: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    private let converter: AVAudioConverter
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let onSamples: @Sendable ([Float], Float) -> Void

    init(
        converter: AVAudioConverter,
        inputFormat: AVAudioFormat,
        outputFormat: AVAudioFormat,
        onSamples: @escaping @Sendable ([Float], Float) -> Void
    ) {
        self.converter = converter
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        self.onSamples = onSamples
    }

    func deactivate() {
        lock.withLock {
            active = false
        }
    }

    private var isActive: Bool {
        lock.withLock { active }
    }

    func process(_ inputBuffer: AVAudioPCMBuffer) {
        guard isActive, inputBuffer.frameLength > 0 else {
            return
        }

        let ratio = outputFormat.sampleRate / inputFormat.sampleRate
        let capacity = AVAudioFrameCount(
            max(1, Int((Double(inputBuffer.frameLength) * ratio).rounded(.up)) + 64)
        )
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            return
        }

        var providedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if providedInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            providedInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard conversionError == nil, status != .error, outputBuffer.frameLength > 0 else {
            return
        }
        guard let channelData = outputBuffer.floatChannelData?[0] else {
            return
        }

        let count = Int(outputBuffer.frameLength)
        var samples = [Float]()
        samples.reserveCapacity(count)
        var sumSquares: Double = 0

        for index in 0..<count {
            let raw = channelData[index]
            let sample: Float = raw.isFinite ? min(max(raw, -1.0), 1.0) : 0
            samples.append(sample)
            sumSquares += Double(sample) * Double(sample)
        }

        guard !samples.isEmpty, isActive else {
            return
        }

        let rms = Float((sumSquares / Double(samples.count)).squareRoot())
        let level = min(max(rms, 0), 1)
        onSamples(samples, level)
    }
}

public final class MicCapture: AudioCapturing, @unchecked Sendable {
    private static let tapBufferSize: AVAudioFrameCount = 1024

    private let lock = NSLock()
    private var engine: AVAudioEngine?
    private var tapSession: TapSession?

    public init() {}

    deinit {
        stop()
    }

    public func start(onSamples: @escaping @Sendable ([Float], Float) -> Void) throws {
        stop()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)

        guard inputFormat.sampleRate.isFinite,
              inputFormat.sampleRate > 0,
              inputFormat.channelCount > 0
        else {
            throw MicCaptureError.invalidInputFormat
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: AudioConverter.targetSampleRate,
            channels: 1,
            interleaved: false
        ) else {
            throw MicCaptureError.targetFormatCreationFailed
        }

        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw MicCaptureError.converterCreationFailed
        }
        converter.downmix = true

        let session = TapSession(
            converter: converter,
            inputFormat: inputFormat,
            outputFormat: targetFormat,
            onSamples: onSamples
        )

        inputNode.installTap(onBus: 0, bufferSize: Self.tapBufferSize, format: inputFormat) { buffer, _ in
            session.process(buffer)
        }

        do {
            try engine.start()
        } catch {
            session.deactivate()
            inputNode.removeTap(onBus: 0)
            engine.stop()
            throw error
        }

        lock.withLock {
            self.engine = engine
            self.tapSession = session
        }
    }

    public func stop() {
        let resources: (AVAudioEngine?, TapSession?) = lock.withLock {
            let current = (engine, tapSession)
            engine = nil
            tapSession = nil
            return current
        }

        resources.1?.deactivate()
        if let engine = resources.0 {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}
