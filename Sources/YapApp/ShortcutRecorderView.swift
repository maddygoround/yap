import AppKit
import SwiftUI
import YapMac

struct ShortcutRecorderView: View {
    @Binding var shortcut: HotkeyShortcut
    var alignment: HorizontalAlignment = .trailing
    let onRecordingChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isRecording = false
    @State private var hovering = false
    @State private var previewLabel: String?
    @State private var errorHint: String?
    @State private var captureSession = ShortcutCaptureSession()
    @State private var eventMonitor: Any?

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            HStack(spacing: 6) {
                if !isRecording && shortcut != .defaultShortcut {
                    Button {
                        shortcut = .defaultShortcut
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("Reset to Right Option (⌥)")
                    .accessibilityLabel("Reset shortcut to default")
                }

                Button {
                    if isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isRecording {
                            Circle()
                                .fill(Color.primary)
                                .frame(width: 5.5, height: 5.5)
                            Text(previewLabel ?? "Press shortcut…")
                                .font(.system(size: 12, weight: .medium, design: previewLabel == nil ? .default : .monospaced))
                                .foregroundStyle(.primary)
                        } else {
                            Text(shortcut.shortLabel)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.primary)
                            Text("Change")
                                .font(.system(size: 11, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5.5)
                    .frame(minWidth: 128, alignment: .center)
                    .background {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .fill(pillBackground)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                            .strokeBorder(pillBorder, lineWidth: isRecording ? 1.4 : 1)
                    }
                }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .accessibilityLabel("Dictation shortcut: \(shortcut.displayName)")
                .help(isRecording ? "Press a modifier, key combo, or F-key · Esc cancels" : "Click to set a custom shortcut")
            }

            if isRecording {
                Text(errorHint ?? "Hold a modifier, key combo, or F-key · Esc cancels")
                    .font(.system(size: 10.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .onDisappear {
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
    }

    private var pillBackground: Color {
        if isRecording {
            return Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.08)
        }
        return Color.primary.opacity(hovering ? 0.10 : 0.06)
    }

    private var pillBorder: Color {
        if isRecording {
            return Color.primary.opacity(0.62)
        }
        return Color.primary.opacity(hovering ? 0.24 : 0.13)
    }

    private func startRecording() {
        guard !isRecording else { return }
        captureSession.reset()
        previewLabel = nil
        errorHint = nil
        isRecording = true
        onRecordingChanged(true)

        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            handleLocalEvent(event)
        }
    }

    private func stopRecording() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        let wasRecording = isRecording
        isRecording = false
        previewLabel = nil
        errorHint = nil
        captureSession.reset()
        if wasRecording {
            onRecordingChanged(false)
        }
    }

    private func handleLocalEvent(_ event: NSEvent) -> NSEvent? {
        guard isRecording else { return event }

        let keyCode = Int(event.keyCode)
        let outcome: ShortcutCaptureOutcome
        switch event.type {
        case .flagsChanged:
            let modifiers = HotkeyModifiers.from(nsModifierFlags: event.modifierFlags)
            outcome = captureSession.handleFlagsChanged(keyCode: keyCode, modifiers: modifiers)
        case .keyDown:
            if event.isARepeat {
                return nil
            }
            let modifiers = HotkeyModifiers.from(nsModifierFlags: event.modifierFlags, keyCode: keyCode)
            outcome = captureSession.handleKeyDown(keyCode: keyCode, modifiers: modifiers)
        default:
            return event
        }

        switch outcome {
        case .waiting:
            previewLabel = nil
            errorHint = nil
        case .preview(let text):
            previewLabel = "\(text)…"
            errorHint = nil
        case .captured(let captured):
            shortcut = captured
            stopRecording()
        case .rejected(let message):
            previewLabel = nil
            errorHint = message
        case .cancelled:
            stopRecording()
        }

        return event.type == .keyDown ? nil : event
    }
}
