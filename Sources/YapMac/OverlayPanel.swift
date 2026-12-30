import AppKit
import Combine
import QuartzCore
import SwiftUI

public struct HarmonicSilkWeights: Equatable, Sendable {
    public let low: Double
    public let mid: Double
    public let high: Double

    public init(low: Double, mid: Double, high: Double) {
        self.low = low
        self.mid = mid
        self.high = high
    }
}

private struct CriticallyDampedSpring {
    var value: Double
    var velocity: Double = 0

    mutating func reset(to newValue: Double) {
        value = newValue
        velocity = 0
    }

    @discardableResult
    mutating func step(target: Double, omega: Double, dt: Double) -> Double {
        let f = 1.0 + (2.0 * dt * omega)
        let oo = omega * omega
        let hoo = dt * oo
        let hhoo = dt * hoo
        let detInv = 1.0 / (f + hhoo)
        let nextValue = (f * value + dt * velocity + hhoo * target) * detInv
        let nextVelocity = (velocity + hoo * (target - value)) * detInv
        value = nextValue
        velocity = nextVelocity
        return value
    }
}

private final class NonActivatingVisualEffectView: NSVisualEffectView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }
}

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NonActivatingVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.state = .active
    }
}

private final class NonActivatingHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

@MainActor
private final class DisplayLinkProxy: NSObject {
    weak var owner: NSView?
    private let onTick: @MainActor (CADisplayLink) -> Void

    init(owner: NSView, onTick: @escaping @MainActor (CADisplayLink) -> Void) {
        self.owner = owner
        self.onTick = onTick
    }

    @objc func tick(_ link: CADisplayLink) {
        guard owner != nil else {
            link.invalidate()
            return
        }
        onTick(link)
    }
}

@MainActor
final class WhisperRibbonMotionState {
    // Calibrated Model 1 — Harmonic Silk parameters:
    // smooth = 0.35, syllable contrast = 1.20 (in VoiceAnalyzer), tone = 1.0, wave drift speed = 1.5
    private static let smoothness: Double = 0.35
    private static let waveDriftSpeed: Double = 1.5
    private static let omegaBase: Double = 44.0 * pow(0.15, smoothness)
    private static let omegaAttack: Double = omegaBase * 1.35
    private static let omegaRelease: Double = omegaBase * 0.72
    private static let omegaPitch: Double = max(6.0, omegaBase * 0.65)
    private static let staleSilenceTimeout: Double = 0.16

    private var currentTarget: VoiceFrame = .silent
    private var lastTickTime: Double?
    private var lastTelemetryTime: Double = 0
    private var energySpring = CriticallyDampedSpring(value: 0)
    private var pitchSpring = CriticallyDampedSpring(value: 0.5)

    var smoothedLevel: Double {
        min(max(energySpring.value, 0), 1)
    }

    var smoothedPitch: Double {
        min(max(pitchSpring.value, 0), 1)
    }

    private(set) var phaseSlow: Double = 0
    private(set) var phaseMed: Double = 1.2
    private(set) var phaseFast: Double = 2.4

    func reset() {
        currentTarget = .silent
        lastTickTime = nil
        lastTelemetryTime = 0
        energySpring.reset(to: 0)
        pitchSpring.reset(to: 0.5)
    }

    func enqueue(_ telemetry: VoiceTelemetry, now: Double = CACurrentMediaTime()) {
        guard let latest = telemetry.frames.last else { return }
        lastTelemetryTime = now
        currentTarget = latest
    }

    func step(now: Double = CACurrentMediaTime()) {
        let dt: Double
        if let lastTickTime {
            dt = min(max(now - lastTickTime, 1.0 / 240.0), 0.05)
        } else {
            dt = 1.0 / 120.0
        }
        lastTickTime = now

        let targetLevel: Double
        if lastTelemetryTime > 0 && (now - lastTelemetryTime) > Self.staleSilenceTimeout {
            targetLevel = 0
        } else {
            targetLevel = Double(min(max(currentTarget.level, 0), 1))
        }

        let energyOmega = targetLevel > energySpring.value ? Self.omegaAttack : Self.omegaRelease
        energySpring.step(target: targetLevel, omega: energyOmega, dt: dt)

        if targetLevel > 0.04, currentTarget.pitchConfidence > 0.25 {
            let targetPitch = Double(min(max(currentTarget.normalizedPitch, 0), 1))
            pitchSpring.step(target: targetPitch, omega: Self.omegaPitch, dt: dt)
        }

        let lvl = smoothedLevel
        let pitch = smoothedPitch
        let flow = Self.waveDriftSpeed
        phaseSlow += (0.8 + (lvl * 2.8)) * flow * dt
        phaseMed += (1.2 + (lvl * 3.6)) * flow * dt
        phaseFast += (1.7 + (lvl * 4.5) + (pitch * 1.6)) * flow * dt

        let phaseWrap = Double.pi * 2000.0
        if phaseSlow > phaseWrap {
            phaseSlow.formTruncatingRemainder(dividingBy: Double.pi * 2.0)
        }
        if phaseMed > phaseWrap {
            phaseMed.formTruncatingRemainder(dividingBy: Double.pi * 2.0)
        }
        if phaseFast > phaseWrap {
            phaseFast.formTruncatingRemainder(dividingBy: Double.pi * 2.0)
        }
    }
}

@MainActor
final class HarmonicSilkRibbonNSView: NSView {
    private static let sampleCount = 48
    private static let desiredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)

    private let motion: WhisperRibbonMotionState
    private var displayLink: CADisplayLink?
    private let containerLayer = CALayer()
    private let fadeMaskLayer = CAGradientLayer()
    private let highLayer = CAShapeLayer()
    private let midLayer = CAShapeLayer()
    private let primaryLayer = CAShapeLayer()

    private let normalizedX: [Double]
    private let envHighTable: [Double]
    private let envPrimaryTable: [Double]
    private let twoPiLowX: [Double]
    private let twoPiMidX: [Double]
    private let twoPiHighX: [Double]

    var ribbonLayerCount: Int {
        containerLayer.sublayers?.count ?? 0
    }

    var activePreferredFrameRateRange: CAFrameRateRange {
        displayLink?.preferredFrameRateRange ?? Self.desiredFrameRateRange
    }

    init(motion: WhisperRibbonMotionState) {
        self.motion = motion

        var uValues: [Double] = []
        var envH: [Double] = []
        var envP: [Double] = []
        var lowAngle: [Double] = []
        var midAngle: [Double] = []
        var highAngle: [Double] = []
        uValues.reserveCapacity(Self.sampleCount + 1)
        envH.reserveCapacity(Self.sampleCount + 1)
        envP.reserveCapacity(Self.sampleCount + 1)
        lowAngle.reserveCapacity(Self.sampleCount + 1)
        midAngle.reserveCapacity(Self.sampleCount + 1)
        highAngle.reserveCapacity(Self.sampleCount + 1)

        for index in 0...Self.sampleCount {
            let u = Double(index) / Double(Self.sampleCount)
            let s = sin(.pi * u)
            uValues.append(u)
            envH.append(pow(s, 1.6))
            envP.append(pow(s, 1.55))
            lowAngle.append(2.0 * .pi * 1.2 * u)
            midAngle.append(2.0 * .pi * 2.4 * u)
            highAngle.append(2.0 * .pi * 4.0 * u)
        }
        self.normalizedX = uValues
        self.envHighTable = envH
        self.envPrimaryTable = envP
        self.twoPiLowX = lowAngle
        self.twoPiMidX = midAngle
        self.twoPiHighX = highAngle

        super.init(frame: NSRect(x: 0, y: 0, width: OverlayPanel.ribbonWidth, height: OverlayPanel.ribbonHeight))
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        configureLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        updateLayerGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopDisplayLink()
        updateLayerGeometry()
        guard window != nil else { return }

        let proxy = DisplayLinkProxy(owner: self) { [weak self] link in
            guard let self else {
                link.invalidate()
                return
            }
            let now = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
            self.motion.step(now: now)
            self.renderRibbonLayers()
        }
        let link = displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = Self.desiredFrameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
        renderRibbonLayers()
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func configureLayers() {
        fadeMaskLayer.startPoint = CGPoint(x: 0, y: 0.5)
        fadeMaskLayer.endPoint = CGPoint(x: 1, y: 0.5)
        fadeMaskLayer.colors = [
            NSColor.clear.cgColor,
            NSColor.white.cgColor,
            NSColor.white.cgColor,
            NSColor.clear.cgColor,
        ]
        fadeMaskLayer.locations = [0.0, 0.15, 0.85, 1.0]
        containerLayer.mask = fadeMaskLayer

        configureStrokeLayer(highLayer, lineWidth: 0.85)
        configureStrokeLayer(midLayer, lineWidth: 1.0)
        configureStrokeLayer(primaryLayer, lineWidth: 1.45)

        containerLayer.addSublayer(highLayer)
        containerLayer.addSublayer(midLayer)
        containerLayer.addSublayer(primaryLayer)
        layer?.addSublayer(containerLayer)
        updateLayerGeometry()
    }

    private func configureStrokeLayer(_ shapeLayer: CAShapeLayer, lineWidth: CGFloat) {
        shapeLayer.fillColor = nil
        shapeLayer.strokeColor = NSColor.white.cgColor
        shapeLayer.lineWidth = lineWidth
        shapeLayer.lineCap = .round
        shapeLayer.lineJoin = .round
        shapeLayer.actions = [
            "path": NSNull(),
            "opacity": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
        ]
    }

    private func updateLayerGeometry() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        containerLayer.frame = bounds
        fadeMaskLayer.frame = containerLayer.bounds
        for shapeLayer in [highLayer, midLayer, primaryLayer] {
            shapeLayer.frame = containerLayer.bounds
            shapeLayer.contentsScale = scale
        }
        fadeMaskLayer.contentsScale = scale
        CATransaction.commit()
    }

    private func renderRibbonLayers() {
        let width = bounds.width
        let height = bounds.height
        guard width > 4, height > 4 else { return }

        let midY = height * 0.5
        let maxAmp = min(OverlayPanel.ribbonMaxAmplitude, height * 0.43)
        let lvl = motion.smoothedLevel
        let pitch = motion.smoothedPitch
        let weights = OverlayPanel.harmonicSilkWeights(forNormalizedPitch: Float(pitch))
        let baseAmp = Double(
            OverlayPanel.ribbonPeakAmplitude(
                forNormalizedLevel: Float(lvl),
                maxAmplitude: maxAmp
            )
        )

        let highPath = CGMutablePath()
        let midPath = CGMutablePath()
        let primaryPath = CGMutablePath()

        let phaseSlow = motion.phaseSlow
        let phaseMed = motion.phaseMed
        let phaseFast = motion.phaseFast
        let highScale = baseAmp * (0.25 + (0.85 * weights.high))
        let midScale = baseAmp * 0.78
        let primaryMidPhase = (phaseSlow * 1.25) - 0.5
        let primaryFastPhase = phaseFast * 0.85

        for index in 0...Self.sampleCount {
            let x = CGFloat(normalizedX[index]) * width
            let envH = envHighTable[index]
            let envP = envPrimaryTable[index]

            let yHigh = midY + CGFloat(envH * highScale * sin(twoPiHighX[index] - phaseFast))
            let yMid = midY + CGFloat(envH * midScale * sin(twoPiMidX[index] + phaseMed))
            let primaryWave =
                (weights.low * sin(twoPiLowX[index] - phaseSlow))
                + (weights.mid * sin(twoPiMidX[index] - primaryMidPhase))
                + (weights.high * sin(twoPiHighX[index] - primaryFastPhase))
            let yPrimary = midY + CGFloat(envP * baseAmp * primaryWave)

            let ptHigh = CGPoint(x: x, y: yHigh)
            let ptMid = CGPoint(x: x, y: yMid)
            let ptPrimary = CGPoint(x: x, y: yPrimary)

            if index == 0 {
                highPath.move(to: ptHigh)
                midPath.move(to: ptMid)
                primaryPath.move(to: ptPrimary)
            } else {
                highPath.addLine(to: ptHigh)
                midPath.addLine(to: ptMid)
                primaryPath.addLine(to: ptPrimary)
            }
        }

        let highAlpha = Float(min(max(0.12 + (0.46 * lvl * (0.2 + (0.8 * weights.high))), 0), 1))
        let midAlpha = Float(min(max(0.22 + (0.42 * lvl), 0), 1))
        let primaryAlpha = Float(min(max(0.58 + (0.40 * lvl), 0), 1))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highLayer.path = highPath
        highLayer.opacity = highAlpha
        midLayer.path = midPath
        midLayer.opacity = midAlpha
        primaryLayer.path = primaryPath
        primaryLayer.opacity = primaryAlpha
        CATransaction.commit()
    }
}

@MainActor
private final class FinalizingTrackNSView: NSView {
    private static let desiredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)

    private var displayLink: CADisplayLink?
    private let trackContainer = CALayer()
    private let baseTrackLayer = CALayer()
    private let glowLayer = CAGradientLayer()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 76, height: OverlayPanel.ribbonHeight))
        wantsLayer = true
        layer?.isOpaque = false
        layer?.backgroundColor = NSColor.clear.cgColor
        configureLayers()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is unavailable")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func layout() {
        super.layout()
        updateLayerGeometry()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopDisplayLink()
        updateLayerGeometry()
        guard window != nil else { return }

        let proxy = DisplayLinkProxy(owner: self) { [weak self] link in
            guard let self else {
                link.invalidate()
                return
            }
            let now = link.targetTimestamp > 0 ? link.targetTimestamp : CACurrentMediaTime()
            self.updateGlowPosition(now: now)
        }
        let link = displayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
        link.preferredFrameRateRange = Self.desiredFrameRateRange
        link.add(to: .main, forMode: .common)
        displayLink = link
        updateGlowPosition(now: CACurrentMediaTime())
    }

    func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func configureLayers() {
        trackContainer.masksToBounds = true
        baseTrackLayer.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        baseTrackLayer.cornerRadius = 0.7

        glowLayer.startPoint = CGPoint(x: 0, y: 0.5)
        glowLayer.endPoint = CGPoint(x: 1, y: 0.5)
        glowLayer.colors = [
            NSColor.white.withAlphaComponent(0.12).cgColor,
            NSColor.white.withAlphaComponent(0.92).cgColor,
            NSColor.white.withAlphaComponent(0.12).cgColor,
        ]
        glowLayer.locations = [0.0, 0.5, 1.0]
        glowLayer.cornerRadius = 0.8

        trackContainer.addSublayer(baseTrackLayer)
        trackContainer.addSublayer(glowLayer)
        layer?.addSublayer(trackContainer)
        updateLayerGeometry()
    }

    private func updateLayerGeometry() {
        let inset: CGFloat = 4
        let trackWidth = max(1, bounds.width - (inset * 2))
        let midY = bounds.height * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trackContainer.frame = CGRect(x: inset, y: midY - 1.5, width: trackWidth, height: 3)
        baseTrackLayer.frame = CGRect(x: 0, y: 0.8, width: trackWidth, height: 1.4)
        CATransaction.commit()
    }

    private func updateGlowPosition(now: Double) {
        let trackWidth = trackContainer.bounds.width
        guard trackWidth > 1 else { return }
        let period = 0.95
        let progress = now.truncatingRemainder(dividingBy: period) / period
        let segmentWidth: CGFloat = 22
        let travel = trackWidth + segmentWidth
        let startX = -segmentWidth + (CGFloat(progress) * travel)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        glowLayer.frame = CGRect(x: startX, y: 0.7, width: segmentWidth, height: 1.6)
        CATransaction.commit()
    }
}

private struct WhisperRibbonRepresentable: NSViewRepresentable {
    let motion: WhisperRibbonMotionState

    func makeNSView(context: Context) -> HarmonicSilkRibbonNSView {
        HarmonicSilkRibbonNSView(motion: motion)
    }

    func updateNSView(_ nsView: HarmonicSilkRibbonNSView, context: Context) {}

    static func dismantleNSView(_ nsView: HarmonicSilkRibbonNSView, coordinator: ()) {
        nsView.stopDisplayLink()
    }
}

private struct WhisperFinalizingRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> FinalizingTrackNSView {
        FinalizingTrackNSView()
    }

    func updateNSView(_ nsView: FinalizingTrackNSView, context: Context) {}

    static func dismantleNSView(_ nsView: FinalizingTrackNSView, coordinator: ()) {
        nsView.stopDisplayLink()
    }
}

private enum OverlayLayoutSignature: Equatable {
    case idle
    case listening
    case finalizing
    case cancelled(reason: String)
    case error(message: String)

    init(state: DictationState) {
        switch state {
        case .idle:
            self = .idle
        case .listening:
            self = .listening
        case .finalizing:
            self = .finalizing
        case .cancelled(let reason):
            self = .cancelled(reason: reason)
        case .error(let message):
            self = .error(message: message)
        }
    }
}

@MainActor
private final class OverlayViewModel: ObservableObject {
    @Published private(set) var presentation: OverlayLayoutSignature = .idle
    private(set) var statePublishCount = 0
    let motion = WhisperRibbonMotionState()
    var onStop: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?

    func setPresentation(_ newValue: OverlayLayoutSignature) {
        guard presentation != newValue else { return }
        presentation = newValue
        statePublishCount += 1
    }
}

private struct RibbonControlButton: View {
    let systemName: String
    let iconSize: CGFloat
    let helpText: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(hovering ? 1.0 : 0.68))
                .frame(width: 22, height: 22)
                .background {
                    if hovering {
                        Circle()
                            .fill(Color.white.opacity(0.14))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
    }
}

private struct WhisperRibbonOverlayView: View {
    @ObservedObject var model: OverlayViewModel

    var body: some View {
        Group {
            switch model.presentation {
            case .idle:
                EmptyView()

            case .listening:
                ribbonCapsule {
                    HStack(spacing: 5) {
                        if let onCancel = model.onCancel {
                            RibbonControlButton(
                                systemName: "xmark",
                                iconSize: 8.5,
                                helpText: "Cancel dictation (Esc)",
                                action: onCancel
                            )
                        }
                        WhisperRibbonRepresentable(motion: model.motion)
                            .frame(width: OverlayPanel.ribbonWidth, height: OverlayPanel.ribbonHeight)
                        if let onStop = model.onStop {
                            RibbonControlButton(
                                systemName: "checkmark",
                                iconSize: 9.5,
                                helpText: "Finish and insert text",
                                action: onStop
                            )
                        }
                    }
                    .padding(.horizontal, 4)
                }

            case .finalizing:
                ribbonCapsule {
                    HStack(spacing: 6) {
                        if let onCancel = model.onCancel {
                            RibbonControlButton(
                                systemName: "xmark",
                                iconSize: 8.5,
                                helpText: "Cancel dictation (Esc)",
                                action: onCancel
                            )
                        }
                        WhisperFinalizingRepresentable()
                            .frame(width: 76, height: OverlayPanel.ribbonHeight)
                    }
                    .padding(.leading, 4)
                    .padding(.trailing, 12)
                }

            case .cancelled(let reason):
                statusCapsule {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.68))
                    Text(reason)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)
                }

            case .error(let message):
                statusCapsule {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                    Text(message)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: 460)
    }

    @ViewBuilder
    private func ribbonCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) {
            content()
        }
        .frame(height: OverlayPanel.compactHeight)
        .background {
            ZStack {
                VisualEffectBackground()
                Color(white: 0.065).opacity(0.82)
            }
            .clipShape(Capsule())
            .allowsHitTesting(false)
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .fixedSize()
    }

    @ViewBuilder
    private func statusCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 7) {
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(minHeight: OverlayPanel.compactHeight)
        .background {
            ZStack {
                VisualEffectBackground()
                Color(white: 0.065).opacity(0.84)
            }
            .clipShape(Capsule())
            .allowsHitTesting(false)
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

public final class OverlayPanel: NSPanel {
    public nonisolated static let compactHeight: CGFloat = 30
    public nonisolated static let ribbonWidth: CGFloat = 80
    public nonisolated static let ribbonHeight: CGFloat = 20
    public nonisolated static let ribbonRestingAmplitude: CGFloat = 0.5
    public nonisolated static let ribbonMaxAmplitude: CGFloat = 8.6

    private static let bottomMargin: CGFloat = 22
    private static let minWidth: CGFloat = 96
    private static let maxWidth: CGFloat = 460

    private let viewModel: OverlayViewModel
    private let hostingView: NonActivatingHostingView<WhisperRibbonOverlayView>
    private var lastLayoutSignature: OverlayLayoutSignature = .idle

    var debugViewStatePublishCount: Int {
        viewModel.statePublishCount
    }

    public var onStop: (@MainActor () -> Void)? {
        get { viewModel.onStop }
        set { viewModel.onStop = newValue }
    }

    public var onCancel: (@MainActor () -> Void)? {
        get { viewModel.onCancel }
        set { viewModel.onCancel = newValue }
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        let model = OverlayViewModel()
        self.viewModel = model
        self.hostingView = NonActivatingHostingView(rootView: WhisperRibbonOverlayView(model: model))
        super.init(
            contentRect: contentRect,
            styleMask: style,
            backing: backingStoreType,
            defer: flag
        )
        self.hostingView.wantsLayer = true
        self.hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        self.contentView = hostingView
    }

    public nonisolated static func ribbonPeakAmplitude(
        forNormalizedLevel level: Float,
        maxAmplitude: CGFloat = ribbonMaxAmplitude
    ) -> CGFloat {
        guard level.isFinite, level > 0 else {
            return ribbonRestingAmplitude
        }
        let clamped = min(max(CGFloat(level), 0), 1)
        let travel = max(0, maxAmplitude - ribbonRestingAmplitude)
        return ribbonRestingAmplitude + (travel * clamped)
    }

    public nonisolated static func harmonicSilkWeights(forNormalizedPitch pitch: Float) -> HarmonicSilkWeights {
        let p = pitch.isFinite ? min(max(Double(pitch), 0), 1) : 0.5
        let wLow = pow(max(0, 1.0 - (p * 1.45)), 1.2)
        let wMid = max(0, 1.0 - (abs(p - 0.48) * 2.1))
        let wHigh = pow(max(0, (p - 0.25) * 1.35), 1.2)
        let sum = max(0.01, wLow + wMid + wHigh)
        return HarmonicSilkWeights(
            low: wLow / sum,
            mid: wMid / sum,
            high: wHigh / sum
        )
    }

    public static func makePanel() -> OverlayPanel {
        let panel = OverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 142, height: compactHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .screenSaver
        panel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
        ]
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        return panel
    }

    public func pushAudioTelemetry(_ telemetry: VoiceTelemetry) {
        viewModel.motion.enqueue(telemetry)
    }

    public func update(state: DictationState, language: String, shortcutHint: String = "") {
        _ = (language, shortcutHint)

        let signature = OverlayLayoutSignature(state: state)
        let wasListening = lastLayoutSignature == .listening
        let isListening = signature == .listening

        if !isListening || !wasListening {
            viewModel.motion.reset()
        }

        viewModel.setPresentation(signature)

        if state == .idle {
            lastLayoutSignature = .idle
            orderOut(nil)
            return
        }

        ignoresMouseEvents = !state.isActiveSession

        let needsResize = !isVisible || signature != lastLayoutSignature
        lastLayoutSignature = signature

        if needsResize {
            hostingView.invalidateIntrinsicContentSize()
            hostingView.layoutSubtreeIfNeeded()
            let fitting = hostingView.fittingSize
            let width = min(Self.maxWidth, max(Self.minWidth, ceil(fitting.width)))
            let height = max(Self.compactHeight, ceil(fitting.height))
            let size = NSSize(width: width, height: height)

            let screen = Self.screenContainingMouse()
            let frame: NSRect
            if let visibleFrame = screen?.visibleFrame {
                let x = round(visibleFrame.midX - size.width / 2)
                let y = round(visibleFrame.minY + Self.bottomMargin)
                frame = NSRect(origin: NSPoint(x: x, y: y), size: size)
            } else {
                frame = NSRect(origin: self.frame.origin, size: size)
            }

            if self.frame != frame {
                setFrame(frame, display: true)
            }
        }

        if !isVisible {
            orderFrontRegardless()
        }
    }

    private static func screenContainingMouse() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouseLocation) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
