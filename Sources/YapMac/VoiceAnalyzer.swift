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
    public static let subFrameSampleCount: Int = 320 // max 20 ms per frame; shorter chunks emit 1:1
    public static let analysisWindowSize: Int = 512  // 32 ms at 16 kHz
    public static let minPitchHz: Float = 70.0
    public static let maxPitchHz: Float = 420.0
    public static let defaultSyllableContrast: Float = 1.20

    private static let minFloorDB: Float = -88.0
    private static let maxFloorDB: Float = -38.0
    private static let primeFloorCeilingDB: Float = -68.0
    private static let gateOffsetDB: Float = 8.5
    private static let minDynamicSpanDB: Float = 14.0
    private static let minPeakMarginDB: Float = 18.0
    private static let yinPrimaryThreshold: Float = 0.24
    private static let yinFallbackThreshold: Float = 0.42
    private static let pitchOctaveSpan: Float = 1.05

    private let sampleRate: Double
    private let syllableContrast: Float
    private let lock = NSLock()
    private var historyWindow: [Float]
    private var validSampleCount: Int = 0
    private var primed: Bool = false
    private var noiseFloorDB: Float = -72.0
    private var speechPeakDB: Float = -50.0
    private var voiceCenterLogHz: Float = log2(130.0)
    private var voicedObservationCount: Int = 0
    private var lastVoicedNormalizedPitch: Float = 0.5
    private var lastPitchHz: Float = 0
    private var lastPitchConfidence: Float = 0
    private var samplesSincePitchEstimate: Int = analysisWindowSize

    public init(
        sampleRate: Double = defaultSampleRate,
        syllableContrast: Float = defaultSyllableContrast
    ) {
        self.sampleRate = sampleRate > 0 ? sampleRate : Self.defaultSampleRate
        self.syllableContrast = syllableContrast
        self.historyWindow = [Float](repeating: 0, count: Self.analysisWindowSize)
    }

    public func reset() {
        lock.withLock {
            historyWindow = [Float](repeating: 0, count: Self.analysisWindowSize)
            validSampleCount = 0
            primed = false
            noiseFloorDB = -72.0
            speechPeakDB = -50.0
            voiceCenterLogHz = log2(130.0)
            voicedObservationCount = 0
            lastVoicedNormalizedPitch = 0.5
            lastPitchHz = 0
            lastPitchConfidence = 0
            samplesSincePitchEstimate = Self.analysisWindowSize
        }
    }

    public static func applySyllableContrast(
        _ rawLevel: Float,
        contrast: Float = defaultSyllableContrast
    ) -> Float {
        guard rawLevel.isFinite, rawLevel > 0 else {
            return 0
        }
        let clamped = min(max(rawLevel, 0), 1)
        let safeContrast = contrast.isFinite ? max(contrast, 0.2) : defaultSyllableContrast
        let gateBoost = max(0, (safeContrast - 0.8) * 0.14)
        let gated = max(0, (clamped - gateBoost) / max(0.15, 1.0 - gateBoost))
        return pow(min(1.0, gated), safeContrast)
    }

    public static func normalizedLoudness(rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else {
            return 0
        }
        let db = 20.0 * log10(rms)
        let scaled = (db - (-64.0)) / ((-24.0) - (-64.0))
        return applySyllableContrast(min(max(scaled, 0), 1))
    }

    public static func normalizedPitch(hz: Float, centerHz: Float = 130.0) -> Float {
        guard hz.isFinite, hz > 0, centerHz.isFinite, centerHz > 0 else {
            return 0.5
        }
        let deltaOctaves = log2(hz) - log2(centerHz)
        return min(max(0.5 + (deltaOctaves / pitchOctaveSpan), 0), 1)
    }

    public func analyze(samples: [Float], fallbackRMS: Float = 0) -> VoiceTelemetry {
        lock.withLock {
            guard !samples.isEmpty else {
                let dt = Double(Self.subFrameSampleCount) / sampleRate
                let raw = updateAdaptiveEnergy(rms: fallbackRMS, dt: dt)
                let level = Self.applySyllableContrast(raw, contrast: syllableContrast)
                return VoiceTelemetry(frames: [
                    VoiceFrame(
                        level: level,
                        pitchHz: 0,
                        normalizedPitch: lastVoicedNormalizedPitch,
                        pitchConfidence: 0,
                        duration: dt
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

                let duration = Double(slice.count) / sampleRate
                let rms = Self.computeRMS(slice)
                let rawEnergy = updateAdaptiveEnergy(rms: rms, dt: duration)
                let level = Self.applySyllableContrast(rawEnergy, contrast: syllableContrast)

                samplesSincePitchEstimate += slice.count

                let pitchHz: Float
                let confidence: Float
                if rawEnergy > 0.08, validSampleCount >= Self.analysisWindowSize {
                    if samplesSincePitchEstimate >= Self.subFrameSampleCount {
                        samplesSincePitchEstimate = 0
                        let estimate = Self.estimatePitchYIN(window: historyWindow, sampleRate: sampleRate)
                        lastPitchHz = estimate.pitchHz
                        lastPitchConfidence = estimate.confidence
                    }
                    pitchHz = lastPitchHz
                    confidence = lastPitchConfidence
                } else {
                    lastPitchHz = 0
                    lastPitchConfidence = 0
                    pitchHz = 0
                    confidence = 0
                }

                let normalizedPitch: Float
                if pitchHz > 0, confidence > 0 {
                    if confidence > 0.55 {
                        let logHz = log2(pitchHz)
                        let tau: Double = voicedObservationCount < 10 ? 0.35 : 4.5
                        let alpha = Float(1.0 - exp(-duration / tau))
                        voiceCenterLogHz += (logHz - voiceCenterLogHz) * alpha
                        voicedObservationCount += 1
                    }
                    let deltaOctaves = log2(pitchHz) - voiceCenterLogHz
                    normalizedPitch = min(max(0.5 + (deltaOctaves / Self.pitchOctaveSpan), 0), 1)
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

    private func updateAdaptiveEnergy(rms: Float, dt: Double) -> Float {
        guard rms.isFinite, rms > 1e-6 else {
            return 0
        }
        let db = 20.0 * log10(rms)
        let safeDt = max(0.002, min(dt, 0.1))

        if !primed && db > -115.0 {
            primed = true
            let initialFloor = min(Self.primeFloorCeilingDB, max(Self.minFloorDB, db))
            noiseFloorDB = initialFloor
            speechPeakDB = max(initialFloor + 20.0, db)
        }

        if db < noiseFloorDB + 3.0 {
            let alpha = Float(1.0 - exp(-safeDt / 0.30))
            noiseFloorDB += (db - noiseFloorDB) * alpha
        } else if db < noiseFloorDB + 7.0 {
            let alpha = Float(1.0 - exp(-safeDt / 6.0))
            noiseFloorDB += (db - noiseFloorDB) * alpha
        }
        noiseFloorDB = min(max(noiseFloorDB, Self.minFloorDB), Self.maxFloorDB)

        if db > speechPeakDB {
            let alpha = Float(1.0 - exp(-safeDt / 0.05))
            speechPeakDB += (db - speechPeakDB) * alpha
        } else {
            let floorTarget = max(noiseFloorDB + Self.minPeakMarginDB, db)
            let alpha = Float(1.0 - exp(-safeDt / 5.0))
            speechPeakDB += (floorTarget - speechPeakDB) * alpha
        }

        let gateFloor = noiseFloorDB + Self.gateOffsetDB
        let dynamicSpan = max(Self.minDynamicSpanDB, speechPeakDB - gateFloor)
        return min(max((db - gateFloor) / dynamicSpan, 0), 1)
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
        guard energy > 1e-10 else {
            return (0, 0)
        }

        let integrationLength = count - maxLag - 2
        guard integrationLength > 32 else {
            return (0, 0)
        }

        let tauLimit = maxLag + 1
        var cmndf = [Float](repeating: 1.0, count: tauLimit + 1)
        var runningSum: Float = 0

        for tau in 1...tauLimit {
            var diff: Float = 0
            for j in 0..<integrationLength {
                let delta = centered[j] - centered[j + tau]
                diff += delta * delta
            }
            runningSum += diff
            if runningSum > 0 {
                cmndf[tau] = (diff * Float(tau)) / runningSum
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
