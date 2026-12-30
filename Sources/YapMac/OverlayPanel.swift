import AppKit
import Combine
import QuartzCore
import SwiftUI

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
final class WhisperRibbonMotionState {
    private static let maxQueuedFrames = 6
    private static let trailSlotCount = 24
    private static let staleSilenceTimeout: Double = 0.22

    private var queue: [VoiceFrame] = []
    private var currentTarget: VoiceFrame = .silent
    private var frameTimeRemaining: Double = 0
    private var lastTickTime: Double?
    private var lastTelemetryTime: Double = 0
    private var trailElapsed: Double = 0

    private(set) var smoothedLevel: Double = 0
    private(set) var smoothedPitch: Double = 0.48
    private(set) var smoothedConfidence: Double = 0
    private(set) var primaryPhase: Double = 0
    private(set) var secondaryPhase: Double = 1.15
    private(set) var energyTrail: [Double] = Array(repeating: 0, count: trailSlotCount)

    func reset() {
        queue.removeAll(keepingCapacity: true)
        currentTarget = .silent
        frameTimeRemaining = 0
        lastTickTime = nil
        lastTelemetryTime = 0
        trailElapsed = 0
        smoothedLevel = 0
        smoothedPitch = 0.48
        smoothedConfidence = 0
        energyTrail = Array(repeating: 0, count: Self.trailSlotCount)
    }

    func enqueue(_ telemetry: VoiceTelemetry, now: Double = CACurrentMediaTime()) {
        guard !telemetry.frames.isEmpty else { return }
        lastTelemetryTime = now
        queue.append(contentsOf: telemetry.frames)
        if queue.count > Self.maxQueuedFrames {
            queue.removeFirst(queue.count - Self.maxQueuedFrames)
        }
        if frameTimeRemaining <= 0, let first = queue.first {
            queue.removeFirst()
            currentTarget = first
            frameTimeRemaining = max(0.012, first.duration)
        }
    }

    func step(now: Double = CACurrentMediaTime()) {
        let dt: Double
        if let lastTickTime {
            dt = min(max(now - lastTickTime, 1.0 / 240.0), 0.05)
        } else {
            dt = 1.0 / 60.0
        }
        lastTickTime = now

        frameTimeRemaining -= dt
        while frameTimeRemaining <= 0, !queue.isEmpty {
            currentTarget = queue.removeFirst()
            frameTimeRemaining += max(0.012, currentTarget.duration)
        }

        let targetLevel: Double
        if queue.isEmpty && lastTelemetryTime > 0 && (now - lastTelemetryTime) > Self.staleSilenceTimeout {
            targetLevel = 0
        } else {
            targetLevel = Double(min(max(currentTarget.level, 0), 1))
        }

        let levelTau = targetLevel > smoothedLevel ? 0.026 : 0.115
        let levelAlpha = 1.0 - exp(-dt / levelTau)
        smoothedLevel += (targetLevel - smoothedLevel) * levelAlpha

        let targetConfidence = targetLevel > 0.04 ? Double(min(max(currentTarget.pitchConfidence, 0), 1)) : 0
        let confidenceAlpha = 1.0 - exp(-dt / 0.065)
        smoothedConfidence += (targetConfidence - smoothedConfidence) * confidenceAlpha

        if targetLevel > 0.04, currentTarget.pitchConfidence > 0.20 {
            let targetPitch = Double(min(max(currentTarget.normalizedPitch, 0), 1))
            let pitchAlpha = (1.0 - exp(-dt / 0.055)) * Double(currentTarget.pitchConfidence)
            smoothedPitch += (targetPitch - smoothedPitch) * pitchAlpha
        }

        let angularSpeed = 2.0 + (smoothedLevel * 5.2) + (smoothedPitch * 7.2)
        primaryPhase += angularSpeed * dt
        secondaryPhase += (angularSpeed * 0.74) * dt
        let phaseWrap = Double.pi * 2000.0
        if primaryPhase > phaseWrap {
            primaryPhase.formTruncatingRemainder(dividingBy: Double.pi * 2.0)
        }
        if secondaryPhase > phaseWrap {
            secondaryPhase.formTruncatingRemainder(dividingBy: Double.pi * 2.0)
        }

        trailElapsed += dt
        while trailElapsed >= 0.016 {
            trailElapsed -= 0.016
            energyTrail.removeLast()
            energyTrail.insert(smoothedLevel, at: 0)
        }
    }

    func trailEnergy(at normalizedX: Double) -> Double {
        guard energyTrail.count > 1 else { return smoothedLevel }
        // Mirror energy outward from center so syllables bloom organically across the ribbon
        let distanceFromCenter = abs(normalizedX - 0.5) * 2.0
        let position = min(max(distanceFromCenter, 0), 1) * Double(energyTrail.count - 1)
        let lowIndex = Int(position)
        let highIndex = min(lowIndex + 1, energyTrail.count - 1)
        let fraction = position - Double(lowIndex)
        return energyTrail[lowIndex] * (1.0 - fraction) + energyTrail[highIndex] * fraction
    }
}

@MainActor
private final class OverlayViewModel: ObservableObject {
    @Published var state: DictationState = .idle
    let motion = WhisperRibbonMotionState()
    var onStop: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?
}

private struct WhisperRibbonView: View {
    let motion: WhisperRibbonMotionState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 60.0)) { context in
            let tick = context.date
            Canvas { graphics, size in
                _ = tick
                drawRibbon(in: graphics, size: size, now: CACurrentMediaTime())
            }
        }
        .frame(width: OverlayPanel.ribbonWidth, height: OverlayPanel.ribbonHeight)
    }

    private func drawRibbon(in graphics: GraphicsContext, size: CGSize, now: Double) {
        motion.step(now: now)

        let width = size.width
        let height = size.height
        let midY = height * 0.5
        let maxAmp = min(OverlayPanel.ribbonMaxAmplitude, (height * 0.5) - 1.5)

        let level = motion.smoothedLevel
        let pitch = motion.smoothedPitch
        let confidence = motion.smoothedConfidence
        let cycles = Double(OverlayPanel.ribbonWaveCycles(forNormalizedPitch: Float(pitch)))
        let secondaryCycles = cycles * 1.48
        let shimmerCycles = cycles * 2.15
        let unvoicedShimmer = level * (1.0 - confidence) * 0.28

        var primaryPath = Path()
        var secondaryPath = Path()
        var harmonicPath = Path()

        let steps = max(24, Int(width / 1.5))
        for step in 0...steps {
            let u = Double(step) / Double(steps)
            let x = u * width
            let envelope = pow(sin(.pi * u), 1.55)
            let localLevel = (0.62 * level) + (0.38 * motion.trailEnergy(at: u))
            let primaryAmp = Double(
                OverlayPanel.ribbonPeakAmplitude(
                    forNormalizedLevel: Float(localLevel),
                    maxAmplitude: maxAmp
                )
            )
            let secondaryAmp = 0.55 + ((primaryAmp - 0.55) * 0.76)
            let harmonicAmp = maxAmp * 0.44 * localLevel * confidence

            let primaryAngle = (2.0 * .pi * cycles * u) - motion.primaryPhase
            let shimmerAngle = (2.0 * .pi * shimmerCycles * u) - (motion.primaryPhase * 1.85)
            let secondaryAngle = (2.0 * .pi * secondaryCycles * u) + motion.secondaryPhase
            let harmonicAngle = (2.0 * .pi * (cycles * 2.0) * u) - (motion.primaryPhase * 1.35) + 2.1

            let shimmer = unvoicedShimmer * maxAmp * sin(shimmerAngle)
            let y1 = midY + envelope * (primaryAmp * sin(primaryAngle) + shimmer)
            let y2 = midY + envelope * secondaryAmp * sin(secondaryAngle)
            let y3 = midY + envelope * harmonicAmp * sin(harmonicAngle)

            let p1 = CGPoint(x: x, y: y1)
            let p2 = CGPoint(x: x, y: y2)
            let p3 = CGPoint(x: x, y: y3)

            if step == 0 {
                primaryPath.move(to: p1)
                secondaryPath.move(to: p2)
                harmonicPath.move(to: p3)
            } else {
                primaryPath.addLine(to: p1)
                secondaryPath.addLine(to: p2)
                harmonicPath.addLine(to: p3)
            }
        }

        let startPoint = CGPoint(x: 0, y: midY)
        let endPoint = CGPoint(x: width, y: midY)

        if level * confidence > 0.12 {
            let harmonicAlpha = 0.08 + (0.18 * level * confidence)
            graphics.stroke(
                harmonicPath,
                with: .linearGradient(
                    edgeFadeGradient(peakAlpha: harmonicAlpha),
                    startPoint: startPoint,
                    endPoint: endPoint
                ),
                style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round)
            )
        }

        let secondaryAlpha = 0.24 + (0.28 * level)
        graphics.stroke(
            secondaryPath,
            with: .linearGradient(
                edgeFadeGradient(peakAlpha: secondaryAlpha),
                startPoint: startPoint,
                endPoint: endPoint
            ),
            style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round)
        )

        let primaryAlpha = 0.62 + (0.36 * level)
        graphics.stroke(
            primaryPath,
            with: .linearGradient(
                edgeFadeGradient(peakAlpha: primaryAlpha),
                startPoint: startPoint,
                endPoint: endPoint
            ),
            style: StrokeStyle(lineWidth: 1.55, lineCap: .round, lineJoin: .round)
        )
    }

    private func edgeFadeGradient(peakAlpha: Double) -> Gradient {
        Gradient(stops: [
            .init(color: Color.white.opacity(0), location: 0.0),
            .init(color: Color.white.opacity(peakAlpha), location: 0.16),
            .init(color: Color.white.opacity(peakAlpha), location: 0.84),
            .init(color: Color.white.opacity(0), location: 1.0),
        ])
    }
}

private struct WhisperFinalizingRibbonView: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1.0 / 60.0)) { context in
            let date = context.date
            Canvas { graphics, size in
                drawFinalizing(in: graphics, size: size, date: date)
            }
        }
        .frame(width: 76, height: OverlayPanel.ribbonHeight)
    }

    private func drawFinalizing(in graphics: GraphicsContext, size: CGSize, date: Date) {
        let midY = size.height * 0.5
        let inset: CGFloat = 4
        let trackWidth = max(1, size.width - (inset * 2))

        var track = Path()
        track.move(to: CGPoint(x: inset, y: midY))
        track.addLine(to: CGPoint(x: size.width - inset, y: midY))
        graphics.stroke(
            track,
            with: .color(Color.white.opacity(0.16)),
            style: StrokeStyle(lineWidth: 1.35, lineCap: .round)
        )

        let period = 0.95
        let progress = date.timeIntervalSinceReferenceDate
            .truncatingRemainder(dividingBy: period) / period
        let segmentWidth: CGFloat = 20
        let travel = trackWidth + segmentWidth
        let startX = inset - segmentWidth + (CGFloat(progress) * travel)
        let clippedStart = max(inset, startX)
        let clippedEnd = min(size.width - inset, startX + segmentWidth)

        if clippedEnd > clippedStart {
            var glow = Path()
            glow.move(to: CGPoint(x: clippedStart, y: midY))
            glow.addLine(to: CGPoint(x: clippedEnd, y: midY))
            graphics.stroke(
                glow,
                with: .linearGradient(
                    Gradient(colors: [
                        Color.white.opacity(0.15),
                        Color.white.opacity(0.92),
                        Color.white.opacity(0.15),
                    ]),
                    startPoint: CGPoint(x: startX, y: midY),
                    endPoint: CGPoint(x: startX + segmentWidth, y: midY)
                ),
                style: StrokeStyle(lineWidth: 1.55, lineCap: .round)
            )
        }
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
            switch model.state {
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
                        WhisperRibbonView(motion: model.motion)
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
                        WhisperFinalizingRibbonView()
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

public final class OverlayPanel: NSPanel {
    public nonisolated static let compactHeight: CGFloat = 30
    public nonisolated static let ribbonWidth: CGFloat = 80
    public nonisolated static let ribbonHeight: CGFloat = 20
    public nonisolated static let ribbonRestingAmplitude: CGFloat = 0.75
    public nonisolated static let ribbonMaxAmplitude: CGFloat = 8.5

    private static let bottomMargin: CGFloat = 22
    private static let minWidth: CGFloat = 96
    private static let maxWidth: CGFloat = 460

    private let viewModel: OverlayViewModel
    private let hostingView: NonActivatingHostingView<WhisperRibbonOverlayView>
    private var lastLayoutSignature: OverlayLayoutSignature = .idle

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
        let clamped = min(max(Double(level), 0), 1)
        let curved = pow(clamped, 0.82)
        let travel = max(0, maxAmplitude - ribbonRestingAmplitude)
        return ribbonRestingAmplitude + (travel * CGFloat(curved))
    }

    public nonisolated static func ribbonWaveCycles(forNormalizedPitch pitch: Float) -> CGFloat {
        let safePitch: CGFloat
        if pitch.isFinite {
            safePitch = CGFloat(min(max(pitch, 0), 1))
        } else {
            safePitch = 0.5
        }
        return 1.25 + (3.55 * safePitch)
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

        viewModel.state = state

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
