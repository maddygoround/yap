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
            Section("Dictation Trigger") {
                Picker("Trigger Key", selection: $settings.hotkey) {
                    ForEach(HotkeyPreset.allCases, id: \.self) { preset in
                        Text(Self.hotkeyLabel(preset)).tag(preset)
                    }
                }

                Picker("Mode", selection: $settings.triggerMode) {
                    ForEach(TriggerMode.allCases, id: \.self) { mode in
                        Text(Self.triggerModeLabel(mode)).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                Text("Esc cancels · modifier chords are ignored.")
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
                    onRequest: appDelegate.requestMicrophonePermission,
                    onOpenSettings: appDelegate.openMicrophoneSettings
                )

                permissionRow(
                    title: "Accessibility",
                    granted: appDelegate.permissionStatus.accessibilityGranted,
                    canRequest: false,
                    onRequest: {},
                    onOpenSettings: appDelegate.openAccessibilitySettings
                )

                HStack {
                    Button("Refresh") {
                        appDelegate.refreshPermissions()
                    }
                    Spacer()
                }

                Text("After rebuilding yap, toggle it off and back on in Accessibility if permissions look stale.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 440, minHeight: 560)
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
    private func permissionRow(
        title: String,
        granted: Bool,
        canRequest: Bool,
        onRequest: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Text(title)
            Spacer()
            Text(granted ? "Granted" : "Missing")
                .font(.caption.weight(.semibold))
                .foregroundStyle(granted ? .green : .red)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background((granted ? Color.green : Color.red).opacity(0.14), in: Capsule())

            if !granted && canRequest {
                Button("Request", action: onRequest)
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

    private static func hotkeyLabel(_ preset: HotkeyPreset) -> String {
        switch preset {
        case .rightOption:
            return "Right Option (⌥)"
        case .leftOption:
            return "Left Option (⌥)"
        case .rightCommand:
            return "Right Command (⌘)"
        case .control:
            return "Control (⌃)"
        }
    }

    private static func triggerModeLabel(_ mode: TriggerMode) -> String {
        switch mode {
        case .hold:
            return "Hold"
        case .toggle:
            return "Toggle"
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
