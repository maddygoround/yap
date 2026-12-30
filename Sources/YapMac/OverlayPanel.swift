import AppKit
import Combine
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
private final class OverlayViewModel: ObservableObject {
    @Published var state: DictationState = .idle
    var onStop: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?
}

private struct DetachedWaveformView: View {
    let audioLevel: Float

    private static let multipliers: [CGFloat] = [0.42, 0.72, 0.96, 1.0, 0.90, 0.68, 0.44]

    var body: some View {
        let level = OverlayPanel.normalizedWaveformLevel(for: audioLevel)
        HStack(spacing: 4.5) {
            ForEach(Self.multipliers.indices, id: \.self) { index in
                let barHeight = OverlayPanel.waveformBarHeight(
                    for: audioLevel,
                    multiplier: Self.multipliers[index]
                )
                Capsule()
                    .fill(Color.white.opacity(0.48 + (0.48 * Double(level))))
                    .frame(width: 3, height: barHeight)
            }
        }
        .frame(height: OverlayPanel.waveformMaxBarHeight)
        .animation(.easeOut(duration: 0.11), value: audioLevel)
    }
}

private struct FinalizingDotsView: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate * 4.2
            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { index in
                    let wave = (sin(phase - Double(index) * 0.9) + 1.0) * 0.5
                    Circle()
                        .fill(Color.white.opacity(0.24 + (0.72 * wave)))
                        .frame(width: 4.5, height: 4.5)
                        .scaleEffect(0.85 + (0.25 * wave))
                }
            }
        }
    }
}

private struct DetachedDiscButton: View {
    let systemName: String
    let helpText: String
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.white.opacity(hovering ? 1.0 : 0.74))
                .frame(width: 32, height: 32)
                .background {
                    ZStack {
                        VisualEffectBackground()
                        Color(white: hovering ? 0.16 : 0.08).opacity(0.80)
                    }
                    .clipShape(Circle())
                    .allowsHitTesting(false)
                }
                .overlay {
                    Circle()
                        .strokeBorder(Color.white.opacity(hovering ? 0.24 : 0.15), lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(helpText)
    }
}

private struct DetachedOverlayView: View {
    @ObservedObject var model: OverlayViewModel

    var body: some View {
        Group {
            switch model.state {
            case .idle:
                EmptyView()

            case .listening(_, _, let audioLevel):
                HStack(spacing: 8) {
                    if let onCancel = model.onCancel {
                        DetachedDiscButton(
                            systemName: "xmark",
                            helpText: "Cancel dictation (Esc)",
                            action: onCancel
                        )
                    }
                    pebble {
                        DetachedWaveformView(audioLevel: audioLevel)
                    }
                    if let onStop = model.onStop {
                        DetachedDiscButton(
                            systemName: "checkmark",
                            helpText: "Finish and insert text",
                            action: onStop
                        )
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)

            case .finalizing:
                HStack(spacing: 8) {
                    if let onCancel = model.onCancel {
                        DetachedDiscButton(
                            systemName: "xmark",
                            helpText: "Cancel dictation (Esc)",
                            action: onCancel
                        )
                    }
                    pebble {
                        FinalizingDotsView()
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 2)

            case .cancelled(let reason):
                statusCapsule {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.68))
                    Text(reason)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.84))
                        .lineLimit(1)
                }

            case .error(let message):
                statusCapsule {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.86))
                    Text(message)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: 460)
    }

    @ViewBuilder
    private func pebble<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 15)
        .frame(height: 34)
        .background {
            ZStack {
                VisualEffectBackground()
                Color(white: 0.08).opacity(0.80)
            }
            .clipShape(Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
        .fixedSize()
    }

    @ViewBuilder
    private func statusCapsule<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 34)
        .background {
            ZStack {
                VisualEffectBackground()
                Color(white: 0.08).opacity(0.82)
            }
            .clipShape(Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.15), lineWidth: 1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(2)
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
    public nonisolated static let waveformBarCount = 7
    public nonisolated static let waveformRestingBarHeight: CGFloat = 4
    public nonisolated static let waveformMaxBarHeight: CGFloat = 15
    private nonisolated static let waveformGain: Float = 6.0

    private static let bottomMargin: CGFloat = 24
    private static let minWidth: CGFloat = 96
    private static let maxWidth: CGFloat = 480
    private static let minHeight: CGFloat = 38

    private let viewModel: OverlayViewModel
    private let hostingView: NonActivatingHostingView<DetachedOverlayView>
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
        self.hostingView = NonActivatingHostingView(rootView: DetachedOverlayView(model: model))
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

    public nonisolated static func normalizedWaveformLevel(for rms: Float) -> CGFloat {
        let safeRMS = rms.isFinite ? max(rms, 0) : 0
        return CGFloat(min(safeRMS * waveformGain, 1.0).squareRoot())
    }

    public nonisolated static func waveformBarHeight(for rms: Float, multiplier: CGFloat) -> CGFloat {
        let level = normalizedWaveformLevel(for: rms)
        let clampedMultiplier = min(max(multiplier, 0), 1)
        let travel = waveformMaxBarHeight - waveformRestingBarHeight
        return waveformRestingBarHeight + (travel * level * clampedMultiplier)
    }

    public static func makePanel() -> OverlayPanel {
        let panel = OverlayPanel(
            contentRect: NSRect(x: 0, y: 0, width: 164, height: minHeight),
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

    public func update(state: DictationState, language: String, shortcutHint: String = "") {
        _ = (language, shortcutHint)
        viewModel.state = state

        let signature = OverlayLayoutSignature(state: state)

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
            let height = max(Self.minHeight, ceil(fitting.height))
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
