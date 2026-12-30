import AppKit
import Combine
import SwiftUI

private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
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
    @Published var language: String = AppSettings.defaultLanguage
    @Published var shortcutHint: String = ""
    var onStop: (@MainActor () -> Void)?
    var onCancel: (@MainActor () -> Void)?
}

private struct WaveformView: View {
    let audioLevel: Float

    private static let multipliers: [CGFloat] = [0.45, 0.82, 1.0, 0.76, 0.5]

    var body: some View {
        let level = OverlayPanel.normalizedWaveformLevel(for: audioLevel)
        HStack(spacing: 2.5) {
            ForEach(Self.multipliers.indices, id: \.self) { index in
                let barHeight = OverlayPanel.waveformBarHeight(
                    for: audioLevel,
                    multiplier: Self.multipliers[index]
                )
                Capsule()
                    .fill(Color.white.opacity(0.65 + (0.35 * Double(level))))
                    .frame(width: 2.5, height: barHeight)
            }
        }
        .frame(height: OverlayPanel.waveformMaxBarHeight)
        .animation(.easeOut(duration: 0.12), value: audioLevel)
    }
}

private struct PillActionButton: View {
    let systemName: String
    let tint: Color
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 22, height: 22)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
    }
}

private struct OverlayCapsuleView: View {
    @ObservedObject var model: OverlayViewModel

    var body: some View {
        Group {
            switch model.state {
            case .idle:
                EmptyView()

            case .listening(let committedText, let partialText, let audioLevel):
                pillContent {
                    WaveformView(audioLevel: audioLevel)
                    transcriptText(committed: committedText, partial: partialText)
                    languageTag(model.language)
                    if let onStop = model.onStop {
                        PillActionButton(
                            systemName: "stop.fill",
                            tint: Color(red: 0.35, green: 0.90, blue: 0.52),
                            helpText: "Stop and insert text",
                            action: onStop
                        )
                    }
                    if let onCancel = model.onCancel {
                        PillActionButton(
                            systemName: "xmark",
                            tint: Color(red: 1.0, green: 0.45, blue: 0.42),
                            helpText: "Cancel dictation (Esc)",
                            action: onCancel
                        )
                    }
                }

            case .finalizing:
                pillContent {
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                    Text("Finalizing…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                    if let onCancel = model.onCancel {
                        PillActionButton(
                            systemName: "xmark",
                            tint: Color(red: 1.0, green: 0.45, blue: 0.42),
                            helpText: "Cancel dictation (Esc)",
                            action: onCancel
                        )
                    }
                }

            case .cancelled(let reason):
                pillContent {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.41, blue: 0.38))
                    Text(reason)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(1)
                    if reason == "Cancelled" {
                        languageTag("Esc")
                    }
                }

            case .error(let message):
                pillContent {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.04))
                    Text(message)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: 540)
    }

    @ViewBuilder
    private func pillContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 9) {
            content()
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 40)
        .background {
            ZStack {
                VisualEffectBackground()
                Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.72)
            }
            .clipShape(Capsule())
        }
        .overlay {
            Capsule()
                .strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func transcriptText(committed: String, partial: String) -> some View {
        if committed.isEmpty && partial.isEmpty {
            let prompt = model.shortcutHint.isEmpty
                ? "Listening…"
                : "Listening… · \(model.shortcutHint)"
            Text(prompt)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.65))
                .lineLimit(1)
        } else {
            let committedPart = Text(committed)
                .foregroundColor(.white)
            let separatorPart = Text(!committed.isEmpty && !partial.isEmpty ? " " : "")
                .foregroundColor(.white)
            let partialPart = Text(partial)
                .foregroundColor(Color.white.opacity(0.58))
            (committedPart + separatorPart + partialPart)
                .font(.system(size: 13, weight: .regular))
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    private func languageTag(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(Color.white.opacity(0.75))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

private enum OverlayLayoutSignature: Equatable {
    case idle
    case listening(committedText: String, partialText: String, language: String, shortcutHint: String)
    case finalizing
    case cancelled(reason: String)
    case error(message: String)

    init(state: DictationState, language: String, shortcutHint: String) {
        switch state {
        case .idle:
            self = .idle
        case .listening(let committed, let partial, _):
            self = .listening(
                committedText: committed,
                partialText: partial,
                language: language,
                shortcutHint: shortcutHint
            )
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
    public nonisolated static let waveformRestingBarHeight: CGFloat = 4
    public nonisolated static let waveformMaxBarHeight: CGFloat = 16
    private nonisolated static let waveformGain: Float = 6.0

    private static let bottomMargin: CGFloat = 24
    private static let minWidth: CGFloat = 180
    private static let maxWidth: CGFloat = 560
    private static let minHeight: CGFloat = 40

    private let viewModel: OverlayViewModel
    private let hostingView: NonActivatingHostingView<OverlayCapsuleView>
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
        self.hostingView = NonActivatingHostingView(rootView: OverlayCapsuleView(model: model))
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
            contentRect: NSRect(x: 0, y: 0, width: 220, height: minHeight),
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
        viewModel.state = state
        viewModel.language = language
        viewModel.shortcutHint = shortcutHint

        let signature = OverlayLayoutSignature(
            state: state,
            language: language,
            shortcutHint: shortcutHint
        )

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
