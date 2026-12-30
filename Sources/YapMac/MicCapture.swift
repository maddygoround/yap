import AVFoundation
import Dispatch
import Foundation
import Synchronization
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

private struct UncheckedPCMBufferBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer
}

final class MicCaptureSession: @unchecked Sendable {
    private let active = Atomic<Bool>(true)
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
        active.store(false, ordering: .releasing)
    }

    var isActive: Bool {
        active.load(ordering: .acquiring)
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
    private let lock = NSLock()
    private let processingQueue = DispatchQueue(label: "yap.mac.mic.processing", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var sinkNode: AVAudioSinkNode?
    private var captureSession: MicCaptureSession?

    public init() {}

    deinit {
        stop()
    }

    static func copyPCMBuffer(
        from audioBufferList: UnsafePointer<AudioBufferList>,
        frameCount: AVAudioFrameCount,
        format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount)
        else {
            return nil
        }
        pcmBuffer.frameLength = frameCount

        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        let bufferCount = min(srcList.count, dstList.count)
        guard bufferCount > 0 else {
            return nil
        }

        for index in 0..<bufferCount {
            guard let srcData = srcList[index].mData,
                  let dstData = dstList[index].mData
            else {
                continue
            }
            let byteCount = min(Int(srcList[index].mDataByteSize), Int(dstList[index].mDataByteSize))
            if byteCount > 0 {
                memcpy(dstData, srcData, byteCount)
            }
        }
        return pcmBuffer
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

        let session = MicCaptureSession(
            converter: converter,
            inputFormat: inputFormat,
            outputFormat: targetFormat,
            onSamples: onSamples
        )
        let queue = processingQueue

        // AVAudioSinkNode receives native hardware IO slices (~10.6 ms at 48 kHz)
        // instead of AVAudioNode.installTap's macOS-clamped ~100 ms buffered chunks.
        let sinkNode = AVAudioSinkNode { _, frameCount, audioBufferList in
            guard session.isActive, frameCount > 0 else {
                return noErr
            }
            guard let copied = MicCapture.copyPCMBuffer(
                from: audioBufferList,
                frameCount: frameCount,
                format: inputFormat
            ) else {
                return noErr
            }
            let box = UncheckedPCMBufferBox(buffer: copied)
            queue.async {
                session.process(box.buffer)
            }
            return noErr
        }

        engine.attach(sinkNode)
        engine.connect(inputNode, to: sinkNode, format: inputFormat)

        do {
            try engine.start()
        } catch {
            session.deactivate()
            engine.stop()
            engine.disconnectNodeInput(sinkNode)
            engine.detach(sinkNode)
            throw error
        }

        lock.withLock {
            self.engine = engine
            self.sinkNode = sinkNode
            self.captureSession = session
        }
    }

    public func stop() {
        let resources: (AVAudioEngine?, AVAudioSinkNode?, MicCaptureSession?) = lock.withLock {
            let current = (engine, sinkNode, captureSession)
            engine = nil
            sinkNode = nil
            captureSession = nil
            return current
        }

        resources.2?.deactivate()
        if let engine = resources.0 {
            engine.stop()
            if let sinkNode = resources.1 {
                engine.disconnectNodeInput(sinkNode)
                engine.detach(sinkNode)
            }
        }
    }
}
