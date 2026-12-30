import AppKit
import SwiftUI
import YapMac

struct SettingsView: View {
    @ObservedObject var appDelegate: AppDelegate
    @ObservedObject var settings: AppSettings

    @State private var portText: String
    @State private var portValidationError: String?
    @State private var didCopySnippet = false

    init(appDelegate: AppDelegate, settings: AppSettings) {
        self.appDelegate = appDelegate
        self.settings = settings
        self._portText = State(initialValue: String(settings.httpPort))
    }

    var body: some View {
        Form {
            Section("Dictation") {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dictationHeadline)
                            .font(.headline)
                        Text("Shortcut: \(settings.shortcutSummary) · Esc cancels")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    dictationControls
                }

                HStack(spacing: 8) {
                    Text("Global Shortcut Listener")
                    Spacer()
                    statusPill(
                        label: hotkeyStatusLabel,
                        color: hotkeyStatusColor
                    )
                    if !appDelegate.hotkeyMonitorActive {
                        Button("Retry") {
                            appDelegate.retryHotkeyMonitor()
                        }
                        .controlSize(.small)
                    }
                }

                if let disabledReason = appDelegate.hotkeyDisabledReason {
                    errorBanner(title: "Shortcut listener paused", detail: disabledReason)
                } else if !appDelegate.hotkeyMonitorActive {
                    Text(hotkeyInactiveGuidance)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Dictation Trigger") {
                Picker("Trigger Key", selection: $settings.hotkey) {
                    ForEach(HotkeyPreset.allCases, id: \.self) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }

                Picker("Mode", selection: $settings.triggerMode) {
                    ForEach(TriggerMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text("Hold mode: hold \(settings.hotkey.displayName) to speak, release to insert. Toggle mode: tap once to start, tap again to insert. Esc or the overlay buttons stop anytime.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Language") {
                if let modelLoadError = appDelegate.modelLoadError {
                    errorBanner(title: "Models unavailable", detail: modelLoadError)
                } else {
                    Picker("Language", selection: $settings.language) {
                        ForEach(appDelegate.supportedLanguages, id: \.self) { code in
                            Text(Self.languageLabel(code)).tag(code)
                        }
                    }
                }
            }

            Section("Local HTTP & Streaming API") {
                Toggle("Enable Local HTTP Service", isOn: $settings.httpApiEnabled)
                    .disabled(!appDelegate.hasLoadedModels)

                HStack {
                    Text("Loopback Port")
                    Spacer()
                    TextField("18456", text: $portText)
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.trailing)
                        .frame(width: 78)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(commitPort)
                    Button("Apply", action: commitPort)
                        .disabled(portText.trimmingCharacters(in: .whitespaces) == String(settings.httpPort))
                }

                if let portValidationError {
                    Text(portValidationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                switch appDelegate.serverStatus {
                case .starting:
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Starting on 127.0.0.1:\(settings.httpPort)…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                case .running(let port):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                Text("Listening on 127.0.0.1:\(port)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                            Spacer()
                            Button(didCopySnippet ? "Copied" : "Copy") {
                                copySnippet(port: port)
                            }
                            .controlSize(.small)
                        }

                        Text(snippet(port: port, language: settings.language))
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                    }

                case .stopped:
                    if let serverError = appDelegate.serverError {
                        VStack(alignment: .leading, spacing: 6) {
                            errorBanner(title: "Server stopped", detail: serverError)
                            if settings.httpApiEnabled && appDelegate.hasLoadedModels {
                                Button("Retry") {
                                    appDelegate.retryServer()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }

            Section("macOS Permissions") {
                permissionRow(
                    title: "Microphone",
                    granted: appDelegate.permissionStatus.microphoneGranted,
                    canRequest: appDelegate.canRequestMicrophone,
                    requestTitle: "Request",
                    onRequest: appDelegate.requestMicrophonePermission,
                    onOpenSettings: appDelegate.openMicrophoneSettings
                )

                permissionRow(
                    title: "Accessibility",
                    granted: appDelegate.permissionStatus.accessibilityGranted,
                    canRequest: !appDelegate.permissionStatus.accessibilityGranted,
                    requestTitle: "Grant",
                    onRequest: appDelegate.requestAccessibilityPermission,
                    onOpenSettings: appDelegate.openAccessibilitySettings
                )

                permissionRow(
                    title: "Input Monitoring",
                    granted: appDelegate.permissionStatus.inputMonitoringGranted,
                    canRequest: !appDelegate.permissionStatus.inputMonitoringGranted,
                    requestTitle: "Grant",
                    onRequest: appDelegate.requestInputMonitoringPermission,
                    onOpenSettings: appDelegate.openInputMonitoringSettings
                )

                HStack(spacing: 8) {
                    Button("Refresh") {
                        appDelegate.refreshPermissions()
                    }
                    Button("Restart yap") {
                        appDelegate.relaunchApp()
                    }
                    Spacer()
                }

                Text("Grant Microphone, Accessibility, and Input Monitoring so global shortcuts and cursor paste work everywhere. If macOS still ignores shortcuts after granting permissions or rebuilding, click Restart yap.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 480, minHeight: 640)
        .onAppear {
            portText = String(settings.httpPort)
            appDelegate.refreshPermissions()
        }
        .onChange(of: settings.httpPort) { _, newValue in
            portText = String(newValue)
            portValidationError = nil
        }
    }

    @ViewBuilder
    private var dictationControls: some View {
        switch appDelegate.dictationState {
        case .listening:
            HStack(spacing: 6) {
                Button("Stop & Insert") {
                    appDelegate.stopDictation()
                }
                .buttonStyle(.borderedProminent)
                Button("Cancel") {
                    appDelegate.cancelDictation()
                }
            }
        case .finalizing:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Button("Cancel") {
                    appDelegate.cancelDictation()
                }
            }
        case .idle, .cancelled, .error:
            Button("Start Dictation") {
                appDelegate.toggleDictation()
            }
            .disabled(!appDelegate.hasLoadedModels)
        }
    }

    private var dictationHeadline: String {
        switch appDelegate.dictationState {
        case .listening:
            return "Listening…"
        case .finalizing:
            return "Finalizing…"
        case .cancelled(let reason):
            return reason
        case .error(let message):
            return message
        case .idle:
            return appDelegate.hasLoadedModels ? "Ready to Dictate" : "Models Unavailable"
        }
    }

    private var hotkeyStatusLabel: String {
        switch appDelegate.hotkeyMonitorMode {
        case .activeTap:
            return "Active"
        case .listenOnlyTap:
            return "Listen-Only"
        case .inactive:
            return "Inactive"
        }
    }

    private var hotkeyStatusColor: Color {
        switch appDelegate.hotkeyMonitorMode {
        case .activeTap:
            return .green
        case .listenOnlyTap:
            return .orange
        case .inactive:
            return .red
        }
    }

    private var hotkeyInactiveGuidance: String {
        if !appDelegate.permissionStatus.accessibilityGranted
            && !appDelegate.permissionStatus.inputMonitoringGranted
        {
            return "Enable Accessibility and Input Monitoring below so holding \(settings.hotkey.displayName) triggers dictation."
        }
        return "Permissions are checked, but macOS has not enabled the global shortcut tap yet. Enable Input Monitoring if off, then click Restart yap."
    }

    private func statusPill(label: String, color: Color) -> some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func permissionRow(
        title: String,
        granted: Bool,
        canRequest: Bool,
        requestTitle: String,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            statusPill(label: granted ? "Granted" : "Missing", color: granted ? .green : .red)

            if !granted && canRequest {
                Button(requestTitle, action: onRequest)
                    .controlSize(.small)
            }
            Button("Open System Settings", action: onOpenSettings)
                .controlSize(.small)
        }
    }

    private func errorBanner(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
    }

    private func commitPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parsed = Int(trimmed), AppSettings.validPortRange.contains(parsed) else {
            portValidationError = "Enter a port between \(AppSettings.validPortRange.lowerBound) and \(AppSettings.validPortRange.upperBound)."
            return
        }
        portValidationError = nil
        settings.httpPort = parsed
    }

    private func snippet(port: Int, language: String) -> String {
        """
        curl http://127.0.0.1:\(port)/v1/health
        curl -X POST --data-binary @clip.wav \\
          -H "Content-Type: audio/wav" \\
          "http://127.0.0.1:\(port)/v1/transcribe?lang=\(language)"
        # Stream PCM: ws://127.0.0.1:\(port)/v1/stream?lang=\(language)
        """
    }

    private func copySnippet(port: Int) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(snippet(port: port, language: settings.language), forType: .string)
        didCopySnippet = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            didCopySnippet = false
        }
    }

    private static func languageLabel(_ code: String) -> String {
        switch code {
        case "en":
            return "English (en)"
        case "es":
            return "Spanish (es)"
        case "it":
            return "Italian (it)"
        case "pt":
            return "Portuguese (pt)"
        default:
            return code
        }
    }
}
