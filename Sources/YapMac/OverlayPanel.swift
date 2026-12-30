import AppKit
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

private struct OverlayCapsuleView: View {
    let state: DictationState
    let language: String

    var body: some View {
        Group {
            switch state {
            case .idle:
                EmptyView()

            case .listening(let committedText, let partialText, let audioLevel):
                pillContent {
                    WaveformView(audioLevel: audioLevel)
                    transcriptText(committed: committedText, partial: partialText)
                    languageTag(language)
                }

            case .finalizing:
                pillContent {
                    ProgressView()
                        .controlSize(.small)
                        .colorScheme(.dark)
                    Text("Finalizing…")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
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
        .frame(maxWidth: 500)
    }

    @ViewBuilder
    private func pillContent<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 10) {
            content()
        }
        .padding(.leading, 12)
        .padding(.trailing, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 40)
        .background {
            ZStack {
                VisualEffectBackground()
                Color(red: 0.08, green: 0.09, blue: 0.11).opacity(0.68)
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
            Text("Listening…")
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.6))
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

public final class OverlayPanel: NSPanel {
    public nonisolated static let waveformRestingBarHeight: CGFloat = 4
    public nonisolated static let waveformMaxBarHeight: CGFloat = 16
    private nonisolated static let waveformGain: Float = 6.0

    private static let bottomMargin: CGFloat = 24
    private static let minWidth: CGFloat = 148
    private static let maxWidth: CGFloat = 520
    private static let minHeight: CGFloat = 40

    private let hostingView: NSHostingView<OverlayCapsuleView>

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    public override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        self.hostingView = NSHostingView(
            rootView: OverlayCapsuleView(state: .idle, language: AppSettings.defaultLanguage)
        )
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
            contentRect: NSRect(x: 0, y: 0, width: 180, height: minHeight),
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
        panel.ignoresMouseEvents = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        return panel
    }

    public func update(state: DictationState, language: String) {
        hostingView.rootView = OverlayCapsuleView(state: state, language: language)

        if state == .idle {
            orderOut(nil)
            return
        }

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
