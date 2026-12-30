import AppKit
import SwiftUI
import YapMac

@MainActor
final class OnboardingSessionState: ObservableObject {
    @Published var step: OnboardingStep
    var autoAdvanceFromAccess: Bool

    init(step: OnboardingStep, autoAdvanceFromAccess: Bool) {
        self.step = step
        self.autoAdvanceFromAccess = autoAdvanceFromAccess
    }
}

struct OnboardingView: View {
    @ObservedObject var appDelegate: AppDelegate
    @ObservedObject var settings: AppSettings
    @ObservedObject var session: OnboardingSessionState
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var testText = ""
    @FocusState private var testFieldFocused: Bool

    private var accessReady: Bool {
        OnboardingFlow.isAccessReady(
            permissions: appDelegate.permissionStatus,
            hotkeyMonitorActive: appDelegate.hotkeyMonitorActive
        )
    }

    private var showInputMonitoringFallback: Bool {
        OnboardingFlow.needsInputMonitoringFallback(
            permissions: appDelegate.permissionStatus,
            hotkeyMonitorActive: appDelegate.hotkeyMonitorActive
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            switch session.step {
            case .access:
                accessStep
            case .tryDictation:
                tryDictationStep
            case .ready:
                readyStep
            }
        }
        .frame(width: 480, height: 330)
        .background(canvasBackground)
        .onAppear {
            appDelegate.refreshPermissions()
            appDelegate.refreshLaunchAtLoginStatus()
            if session.step == .tryDictation {
                focusTestField()
            }
        }
        .onChange(of: accessReady) { _, ready in
            guard ready,
                  session.step == .access,
                  session.autoAdvanceFromAccess
            else {
                return
            }
            session.autoAdvanceFromAccess = false
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard session.step == .access, accessReady else { return }
                withAnimation(.easeInOut(duration: 0.18)) {
                    session.step = .tryDictation
                }
            }
        }
        .onChange(of: session.step) { _, newStep in
            if newStep == .tryDictation {
                focusTestField()
            } else if newStep == .ready {
                appDelegate.refreshLaunchAtLoginStatus()
            }
        }
    }

    private var accessStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    YapLogoView(fontSize: 22)
                    Text("Allow two macOS permissions to start.")
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                stepDots(active: .access)
                    .padding(.top, 5)
            }
            .padding(.bottom, 18)

            hairline

            permissionRow(
                title: "Microphone",
                subtitle: "Hear your voice locally",
                granted: appDelegate.permissionStatus.microphoneGranted
            ) {
                if appDelegate.canRequestMicrophone {
                    appDelegate.requestMicrophonePermission()
                } else {
                    appDelegate.openMicrophoneSettings()
                }
            }

            hairline

            permissionRow(
                title: "Accessibility",
                subtitle: "Trigger shortcut & paste text",
                granted: appDelegate.permissionStatus.accessibilityGranted
            ) {
                appDelegate.requestAccessibilityPermission()
            }

            if showInputMonitoringFallback {
                hairline
                permissionRow(
                    title: "Input Monitoring",
                    subtitle: "Fallback listener if shortcut stays inactive",
                    granted: appDelegate.permissionStatus.inputMonitoringGranted
                ) {
                    appDelegate.requestInputMonitoringPermission()
                }
            }

            Spacer()

            HStack(spacing: 12) {
                if showInputMonitoringFallback {
                    monochromeSecondaryButton("Restart yap") {
                        appDelegate.relaunchApp()
                    }
                } else {
                    Text("100% offline · 4 languages")
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                monochromePrimaryButton("Continue", disabled: !accessReady) {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        session.step = .tryDictation
                    }
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var tryDictationStep: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set your shortcut & try it")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(tryStepInstruction)
                        .font(.system(size: 12.5, weight: .regular))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                stepDots(active: .tryDictation)
                    .padding(.top, 5)
            }
            .padding(.bottom, 16)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $testText)
                    .font(.system(size: 13.5, weight: .regular))
                    .foregroundStyle(.primary)
                    .scrollContentBackground(.hidden)
                    .focused($testFieldFocused)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)

                if testText.isEmpty {
                    Text("\(settings.triggerMode.actionVerb) \(settings.shortcut.shortLabel) and say a sentence…")
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 10)
                        .allowsHitTesting(false)
                }

                if !testText.isEmpty {
                    HStack {
                        Spacer()
                        Button("Clear") {
                            testText = ""
                            focusTestField()
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                        .padding(.top, 8)
                        .padding(.trailing, 10)
                    }
                }
            }
            .frame(height: 118)
            .background(
                Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(testFieldFocused ? 0.24 : 0.12), lineWidth: 1)
            )

            HStack(spacing: 6) {
                Text(liveTestHint)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.top, 8)

            Spacer()

            HStack(alignment: .bottom, spacing: 12) {
                ShortcutRecorderView(
                    shortcut: $settings.shortcut,
                    alignment: .leading,
                    onRecordingChanged: appDelegate.setRecordingShortcut
                )
                Spacer()
                monochromePrimaryButton("Continue →") {
                    appDelegate.setRecordingShortcut(false)
                    withAnimation(.easeInOut(duration: 0.18)) {
                        session.step = .ready
                    }
                }
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var readyStep: some View {
        VStack(spacing: 0) {
            Spacer()

            stepDots(active: .ready)
                .padding(.bottom, 18)

            YapLogoView(fontSize: 24)
                .padding(.bottom, 12)

            Text("You're all set.")
                .font(.system(size: 16.5, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.bottom, 6)

            Text("Closing this window keeps yap ready in your menu bar.")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
                .padding(.bottom, 20)

            if appDelegate.canManageLaunchAtLogin {
                Button {
                    appDelegate.setLaunchAtLogin(!appDelegate.launchAtLoginEnabled)
                } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(appDelegate.launchAtLoginEnabled ? Color.primary : Color.clear)
                                .frame(width: 14, height: 14)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(
                                            Color.primary.opacity(appDelegate.launchAtLoginEnabled ? 1.0 : 0.35),
                                            lineWidth: 1.2
                                        )
                                )
                            if appDelegate.launchAtLoginEnabled {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                            }
                        }
                        Text("Launch yap at login")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 20)
            }

            Button(action: onFinish) {
                Text("Done")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                    .padding(.horizontal, 30)
                    .padding(.vertical, 7.5)
                    .background(Color.primary, in: RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stepDots(active: OnboardingStep) -> some View {
        HStack(spacing: 6) {
            ForEach(OnboardingStep.allCases, id: \.self) { item in
                if item == active {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 6.5, height: 6.5)
                } else if item.rawValue < active.rawValue {
                    Circle()
                        .fill(Color.primary.opacity(0.32))
                        .frame(width: 6.5, height: 6.5)
                } else {
                    Circle()
                        .strokeBorder(Color.secondary.opacity(0.65), lineWidth: 1.3)
                        .frame(width: 6.5, height: 6.5)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private func permissionRow(
        title: String,
        subtitle: String,
        granted: Bool,
        onAllow: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                HStack(spacing: 6) {
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 6, height: 6)
                    Text("Granted")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            } else {
                monochromePrimaryButton("Allow", action: onAllow)
            }
        }
        .padding(.vertical, 12)
    }

    private func monochromePrimaryButton(
        _ title: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color.black : Color.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 6.5)
                .background(
                    Color.primary.opacity(disabled ? 0.35 : 1.0),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func monochromeSecondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var hairline: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 1)
    }

    private var canvasBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.094, green: 0.098, blue: 0.114)
            : Color(red: 0.980, green: 0.982, blue: 0.988)
    }

    private var tryStepInstruction: String {
        switch settings.triggerMode {
        case .hold:
            return "Hold \(settings.shortcut.shortLabel), speak, then release to paste."
        case .toggle:
            return "Tap \(settings.shortcut.shortLabel), speak, then tap again to paste."
        }
    }

    private var liveTestHint: String {
        switch appDelegate.dictationState {
        case .listening:
            return settings.triggerMode == .hold
                ? "Listening… release to paste."
                : "Listening… tap \(settings.shortcut.shortLabel) to paste."
        case .finalizing:
            return "Transcribing…"
        case .cancelled:
            return "Cancelled · try again whenever ready."
        case .error(let message):
            return message
        case .idle:
            if !testText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Working smoothly · press Continue when ready."
            }
            return "Esc cancels dictation at any time."
        }
    }

    private func focusTestField() {
        DispatchQueue.main.async {
            testFieldFocused = true
        }
    }
}
