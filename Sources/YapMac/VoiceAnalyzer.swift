import Foundation

public struct VoiceFrame: Equatable, Sendable {
    public static let silent = VoiceFrame(
        level: 0,
        pitchHz: 0,
        normalizedPitch: 0.5,
        pitchConfidence: 0,
        duration: 0.02
    )

    public let level: Float
    public let pitchHz: Float
    public let normalizedPitch: Float
    public let pitchConfidence: Float
    public let duration: Double

    public init(
        level: Float,
        pitchHz: Float,
        normalizedPitch: Float,
        pitchConfidence: Float,
        duration: Double
    ) {
        self.level = level
        self.pitchHz = pitchHz
        self.normalizedPitch = normalizedPitch
        self.pitchConfidence = pitchConfidence
        self.duration = duration
    }
}

public struct VoiceTelemetry: Equatable, Sendable {
    public let frames: [VoiceFrame]

    public var latestFrame: VoiceFrame {
        frames.last ?? .silent
    }

    public init(frames: [VoiceFrame]) {
        self.frames = frames
    }
}

public final class VoiceAnalyzer: @unchecked Sendable {
    public static let defaultSampleRate: Double = 16_000
    public static let subFrameSampleCount: Int = 320 // 20 ms at 16 kHz
    public static let analysisWindowSize: Int = 512  // 32 ms at 16 kHz
    public static let minPitchHz: Float = 75.0
    public static let maxPitchHz: Float = 400.0

    private static let minSpeechDB: Float = -52.0
    private static let maxSpeechDB: Float = -14.0
    private static let pitchNoiseFloorRMS: Float = 0.003
    private static let yinPrimaryThreshold: Float = 0.22
    private static let yinFallbackThreshold: Float = 0.40

    private let sampleRate: Double
    private let lock = NSLock()
    private var historyWindow: [Float]
    private var validSampleCount: Int = 0
    private var lastVoicedNormalizedPitch: Float = 0.5

    public init(sampleRate: Double = defaultSampleRate) {
        self.sampleRate = sampleRate > 0 ? sampleRate : Self.defaultSampleRate
        self.historyWindow = [Float](repeating: 0, count: Self.analysisWindowSize)
    }

    public func reset() {
        lock.withLock {
            historyWindow = [Float](repeating: 0, count: Self.analysisWindowSize)
            validSampleCount = 0
            lastVoicedNormalizedPitch = 0.5
        }
    }

    public static func normalizedLoudness(rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else {
            return 0
        }
        let db = 20.0 * log10(rms)
        let scaled = (db - minSpeechDB) / (maxSpeechDB - minSpeechDB)
        return min(max(scaled, 0), 1)
    }

    public static func normalizedPitch(hz: Float) -> Float {
        guard hz.isFinite, hz > 0 else {
            return 0.5
        }
        let ratio = log2(hz / minPitchHz) / log2(maxPitchHz / minPitchHz)
        return min(max(ratio, 0), 1)
    }

    public func analyze(samples: [Float], fallbackRMS: Float = 0) -> VoiceTelemetry {
        lock.withLock {
            guard !samples.isEmpty else {
                let level = Self.normalizedLoudness(rms: fallbackRMS)
                return VoiceTelemetry(frames: [
                    VoiceFrame(
                        level: level,
                        pitchHz: 0,
                        normalizedPitch: lastVoicedNormalizedPitch,
                        pitchConfidence: 0,
                        duration: Double(Self.subFrameSampleCount) / sampleRate
                    ),
                ])
            }

            var frames: [VoiceFrame] = []
            let chunkSize = Self.subFrameSampleCount
            frames.reserveCapacity(max(1, (samples.count + chunkSize - 1) / chunkSize))

            var offset = 0
            while offset < samples.count {
                let end = min(offset + chunkSize, samples.count)
                let slice = samples[offset..<end]
                offset = end

                appendToHistory(slice)

                let rms = Self.computeRMS(slice)
                let level = Self.normalizedLoudness(rms: rms)
                let duration = Double(slice.count) / sampleRate

                let pitchHz: Float
                let confidence: Float
                if level > 0, validSampleCount >= Self.analysisWindowSize {
                    let estimate = Self.estimatePitchYIN(window: historyWindow, sampleRate: sampleRate)
                    pitchHz = estimate.pitchHz
                    confidence = estimate.confidence
                } else {
                    pitchHz = 0
                    confidence = 0
                }

                let normalizedPitch: Float
                if pitchHz > 0, confidence > 0 {
                    normalizedPitch = Self.normalizedPitch(hz: pitchHz)
                    lastVoicedNormalizedPitch = normalizedPitch
                } else {
                    normalizedPitch = lastVoicedNormalizedPitch
                }

                frames.append(VoiceFrame(
                    level: level,
                    pitchHz: pitchHz,
                    normalizedPitch: normalizedPitch,
                    pitchConfidence: confidence,
                    duration: duration
                ))
            }

            return VoiceTelemetry(frames: frames)
        }
    }

    private func appendToHistory(_ slice: ArraySlice<Float>) {
        let windowSize = Self.analysisWindowSize
        let count = slice.count
        if count >= windowSize {
            let start = slice.endIndex - windowSize
            for index in 0..<windowSize {
                let raw = slice[start + index]
                historyWindow[index] = raw.isFinite ? min(max(raw, -1), 1) : 0
            }
            validSampleCount = windowSize
            return
        }

        let keepCount = windowSize - count
        if keepCount > 0 {
            historyWindow.replaceSubrange(0..<keepCount, with: historyWindow[count..<windowSize])
        }
        var writeIndex = keepCount
        for raw in slice {
            historyWindow[writeIndex] = raw.isFinite ? min(max(raw, -1), 1) : 0
            writeIndex += 1
        }
        validSampleCount = min(windowSize, validSampleCount + count)
    }

    private static func computeRMS(_ slice: ArraySlice<Float>) -> Float {
        guard !slice.isEmpty else { return 0 }
        var sumSquares: Double = 0
        for raw in slice {
            let sample: Double = raw.isFinite ? Double(min(max(raw, -1), 1)) : 0
            sumSquares += sample * sample
        }
        return Float((sumSquares / Double(slice.count)).squareRoot())
    }

    private static func estimatePitchYIN(
        window: [Float],
        sampleRate: Double
    ) -> (pitchHz: Float, confidence: Float) {
        let count = window.count
        let minLag = max(2, Int(ceil(sampleRate / Double(maxPitchHz))))
        let maxLag = min(count / 2 - 2, Int(floor(sampleRate / Double(minPitchHz))))
        guard maxLag > minLag else {
            return (0, 0)
        }

        var mean: Float = 0
        for sample in window {
            mean += sample
        }
        mean /= Float(count)

        var centered = [Float](repeating: 0, count: count)
        var energy: Double = 0
        for index in 0..<count {
            let value = window[index] - mean
            centered[index] = value
            energy += Double(value) * Double(value)
        }
        let rms = Float((energy / Double(count)).squareRoot())
        guard rms >= pitchNoiseFloorRMS else {
            return (0, 0)
        }

        let integrationLength = count - maxLag - 2
        guard integrationLength > 32 else {
            return (0, 0)
        }

        let tauLimit = maxLag + 1
        var cmndf = [Float](repeating: 1.0, count: tauLimit + 1)
        var runningSum: Double = 0

        for tau in 1...tauLimit {
            var diff: Double = 0
            for j in 0..<integrationLength {
                let delta = Double(centered[j] - centered[j + tau])
                diff += delta * delta
            }
            runningSum += diff
            if runningSum > 0 {
                cmndf[tau] = Float(diff * Double(tau) / runningSum)
            } else {
                cmndf[tau] = 1.0
            }
        }

        var bestTau: Int?
        var tau = minLag
        while tau <= maxLag {
            if cmndf[tau] < yinPrimaryThreshold {
                while tau + 1 <= maxLag && cmndf[tau + 1] < cmndf[tau] {
                    tau += 1
                }
                bestTau = tau
                break
            }
            tau += 1
        }

        if bestTau == nil {
            var minIndex = minLag
            var minValue = cmndf[minLag]
            for candidate in (minLag + 1)...maxLag where cmndf[candidate] < minValue {
                minValue = cmndf[candidate]
                minIndex = candidate
            }
            if minValue < yinFallbackThreshold {
                bestTau = minIndex
            }
        }

        guard let selectedTau = bestTau else {
            return (0, 0)
        }

        let refinedTau: Double
        if selectedTau > 1 && selectedTau < tauLimit {
            let s0 = Double(cmndf[selectedTau - 1])
            let s1 = Double(cmndf[selectedTau])
            let s2 = Double(cmndf[selectedTau + 1])
            let denominator = 2.0 * (s0 - 2.0 * s1 + s2)
            if abs(denominator) > 1e-6 {
                let shift = min(max((s0 - s2) / denominator, -0.5), 0.5)
                refinedTau = Double(selectedTau) + shift
            } else {
                refinedTau = Double(selectedTau)
            }
        } else {
            refinedTau = Double(selectedTau)
        }

        guard refinedTau > 0 else {
            return (0, 0)
        }

        let pitchHz = Float(sampleRate / refinedTau)
        let confidence = min(max(1.0 - cmndf[selectedTau], 0), 1)
        return (pitchHz, confidence)
    }
}
