import AppKit
import SwiftUI
import YapMac

private enum SidebarSection: Hashable {
    case dictation
    case permissions
}

struct SettingsView: View {
    @ObservedObject var appDelegate: AppDelegate
    @ObservedObject var settings: AppSettings

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedSection: SidebarSection = .dictation
    @State private var hoveringTinyASR = false

    private static let tinyASRURL = URL(string: "https://github.com/dkaraush/tinyasr")!

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            hairlineVertical
            detailPane
        }
        .frame(width: 580, height: 370)
        .background(canvasBackground)
        .onAppear {
            appDelegate.refreshPermissions()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            YapLogoView(fontSize: 23)
                .padding(.horizontal, 14)
                .padding(.top, 18)
                .padding(.bottom, 18)

            VStack(spacing: 4) {
                sidebarButton(
                    title: "Dictation",
                    isSelected: selectedSection == .dictation
                ) {
                    Text(settings.shortcut.sidebarToken)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                } action: {
                    selectedSection = .dictation
                }

                sidebarButton(
                    title: "Permissions",
                    isSelected: selectedSection == .permissions
                ) {
                    statusDot(ready: !appDelegate.needsPermissionAttention && appDelegate.hotkeyDisabledReason == nil)
                } action: {
                    selectedSection = .permissions
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            HStack(spacing: 7) {
                statusDot(ready: appDelegate.hasLoadedModels && !appDelegate.needsPermissionAttention && appDelegate.hotkeyDisabledReason == nil)
                Text(sidebarFooterText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .frame(width: 164)
        .frame(maxHeight: .infinity)
        .background(sidebarBackground)
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selectedSection {
        case .dictation:
            dictationPane
        case .permissions:
            permissionsPane
        }
    }

    private var dictationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Dictation")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text("\(settings.shortcutSummary) anywhere · Esc cancels")
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                miniWhisperRibbonPreview
            }
            .padding(.bottom, 18)

            hairlineHorizontal

            settingRow(title: "Shortcut", subtitle: "Modifier, key combo, or F-key") {
                ShortcutRecorderView(
                    shortcut: $settings.shortcut,
                    onRecordingChanged: appDelegate.setRecordingShortcut
                )
            }

            hairlineHorizontal

            settingRow(title: "Mode") {
                monochromeModePicker
            }

            hairlineHorizontal

            if let modelLoadError = appDelegate.modelLoadError {
                monochromeNotice(title: "Models unavailable", detail: modelLoadError)
                    .padding(.vertical, 12)
            } else {
                settingRow(title: "Language", subtitle: "Bundled offline speech model") {
                    Text("English")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            hairlineHorizontal

            settingRow(title: "Shortcut listener", subtitle: listenerSubtitle) {
                if appDelegate.hotkeyDisabledReason != nil {
                    monochromePrimaryButton("Retry") {
                        appDelegate.retryHotkeyMonitor()
                    }
                } else if appDelegate.hotkeyMonitorActive {
                    Text(listenerStatusLabel)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                } else {
                    monochromePrimaryButton("Fix Access") {
                        selectedSection = .permissions
                    }
                }
            }

            Spacer()

            HStack(spacing: 4) {
                Text("Speech recognition powered by")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(.tertiary)
                Button {
                    NSWorkspace.shared.open(Self.tinyASRURL)
                } label: {
                    HStack(spacing: 2.5) {
                        Text("tinyasr")
                            .font(.system(size: 11, weight: .medium))
                            .underline(hoveringTinyASR)
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 8.5, weight: .semibold))
                    }
                    .foregroundStyle(hoveringTinyASR ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .onHover { hoveringTinyASR = $0 }
                .help("Open dkaraush/tinyasr on GitHub")
                Spacer()
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var permissionsPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Permissions")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Required for mic audio, global trigger key, and cursor paste.")
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 18)

            hairlineHorizontal

            permissionRow(
                title: "Microphone",
                granted: appDelegate.permissionStatus.microphoneGranted,
                onAllow: {
                    if appDelegate.canRequestMicrophone {
                        appDelegate.requestMicrophonePermission()
                    } else {
                        appDelegate.openMicrophoneSettings()
                    }
                }
            )

            hairlineHorizontal

            permissionRow(
                title: "Accessibility",
                granted: appDelegate.permissionStatus.accessibilityGranted,
                onAllow: appDelegate.requestAccessibilityPermission
            )

            if OnboardingFlow.shouldShowInputMonitoringInSettings(
                permissions: appDelegate.permissionStatus,
                hotkeyMonitorMode: appDelegate.hotkeyMonitorMode
            ) {
                hairlineHorizontal

                permissionRow(
                    title: "Input Monitoring",
                    granted: appDelegate.permissionStatus.inputMonitoringGranted,
                    onAllow: appDelegate.requestInputMonitoringPermission
                )
            }

            hairlineHorizontal

            HStack(spacing: 12) {
                Text("Restart yap if macOS delays enabling shortcuts.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                monochromeSecondaryButton("Restart yap") {
                    appDelegate.relaunchApp()
                }
            }
            .padding(.top, 14)

            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var monochromeModePicker: some View {
        HStack(spacing: 2) {
            ForEach(TriggerMode.allCases, id: \.self) { mode in
                let active = settings.triggerMode == mode
                Button {
                    settings.triggerMode = mode
                } label: {
                    Text(mode.displayName)
                        .font(.system(size: 12, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? .primary : .secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background {
                            if active {
                                RoundedRectangle(cornerRadius: 5.5, style: .continuous)
                                    .fill(activeSegmentFill)
                                    .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.08), radius: 1, y: 0.5)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
    }

    private var miniWhisperRibbonPreview: some View {
        let level: Float
        if case .listening(_, _, let audioLevel) = appDelegate.dictationState {
            level = VoiceAnalyzer.normalizedLoudness(rms: audioLevel)
        } else {
            level = 0.58
        }
        let amplitude = OverlayPanel.ribbonPeakAmplitude(forNormalizedLevel: level, maxAmplitude: 5.5)

        return HStack(spacing: 5) {
            Image(systemName: "xmark")
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.66))
                .frame(width: 16, height: 16)

            Canvas { graphics, size in
                let midY = size.height * 0.5
                var primary = Path()
                var secondary = Path()
                let steps = 36
                for index in 0...steps {
                    let u = Double(index) / Double(steps)
                    let x = u * size.width
                    let env = pow(sin(.pi * u), 1.5)
                    let y1 = midY + env * Double(amplitude) * sin(2.0 * .pi * 2.5 * u)
                    let y2 = midY + env * Double(amplitude) * 0.72 * sin(2.0 * .pi * 3.6 * u + 1.2)
                    if index == 0 {
                        primary.move(to: CGPoint(x: x, y: y1))
                        secondary.move(to: CGPoint(x: x, y: y2))
                    } else {
                        primary.addLine(to: CGPoint(x: x, y: y1))
                        secondary.addLine(to: CGPoint(x: x, y: y2))
                    }
                }
                let fadePrimary = Gradient(stops: [
                    .init(color: .white.opacity(0), location: 0),
                    .init(color: .white.opacity(0.92), location: 0.18),
                    .init(color: .white.opacity(0.92), location: 0.82),
                    .init(color: .white.opacity(0), location: 1),
                ])
                let fadeSecondary = Gradient(stops: [
                    .init(color: .white.opacity(0), location: 0),
                    .init(color: .white.opacity(0.38), location: 0.18),
                    .init(color: .white.opacity(0.38), location: 0.82),
                    .init(color: .white.opacity(0), location: 1),
                ])
                let start = CGPoint(x: 0, y: midY)
                let end = CGPoint(x: size.width, y: midY)
                graphics.stroke(
                    secondary,
                    with: .linearGradient(fadeSecondary, startPoint: start, endPoint: end),
                    style: StrokeStyle(lineWidth: 1.0, lineCap: .round, lineJoin: .round)
                )
                graphics.stroke(
                    primary,
                    with: .linearGradient(fadePrimary, startPoint: start, endPoint: end),
                    style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round)
                )
            }
            .frame(width: 58, height: 14)

            Image(systemName: "checkmark")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(Color.white.opacity(0.66))
                .frame(width: 16, height: 16)
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
        .background(Color(white: 0.075), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.9))
        .accessibilityHidden(true)
    }

    private func sidebarButton<Trailing: View>(
        title: String,
        isSelected: Bool,
        @ViewBuilder trailing: () -> Trailing,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                Spacer()
                trailing()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.08))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func settingRow<Control: View>(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.primary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            control()
        }
        .padding(.vertical, 12)
    }

    private func permissionRow(
        title: String,
        granted: Bool,
        onAllow: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
            Spacer()
            if granted {
                Text("Granted")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                monochromePrimaryButton("Allow", action: onAllow)
            }
        }
        .padding(.vertical, 13)
    }

    private func monochromePrimaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background(Color.primary, in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func monochromeSecondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 5.5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.13), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func monochromeNotice(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
            Text(detail)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func statusDot(ready: Bool) -> some View {
        if ready {
            Circle()
                .fill(Color.primary)
                .frame(width: 6.5, height: 6.5)
        } else {
            Circle()
                .strokeBorder(Color.secondary, lineWidth: 1.4)
                .frame(width: 6.5, height: 6.5)
        }
    }

    private var hairlineHorizontal: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
    }

    private var hairlineVertical: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(width: 1)
    }

    private var sidebarBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.075, green: 0.078, blue: 0.094)
            : Color(red: 0.945, green: 0.950, blue: 0.962)
    }

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.094, green: 0.098, blue: 0.114)
            : Color(red: 0.980, green: 0.982, blue: 0.988)
    }

    private var activeSegmentFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.16) : Color.white
    }

    private var sidebarFooterText: String {
        if appDelegate.modelLoadError != nil {
            return "Models missing"
        }
        if appDelegate.hotkeyDisabledReason != nil || appDelegate.needsPermissionAttention {
            return "Setup needed"
        }
        return "Ready · Offline"
    }

    private var listenerStatusLabel: String {
        switch appDelegate.hotkeyMonitorMode {
        case .activeTap:
            return "Active"
        case .listenOnlyTap:
            return "Listen-Only"
        case .inactive:
            return "Inactive"
        }
    }

    private var listenerSubtitle: String {
        if let disabledReason = appDelegate.hotkeyDisabledReason {
            return disabledReason
        }
        switch appDelegate.hotkeyMonitorMode {
        case .activeTap:
            return "Global event tap active"
        case .listenOnlyTap:
            return "Passive listener active"
        case .inactive:
            return "Enable access to activate shortcut"
        }
    }
}
