import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import Foundation
import SwiftUI
import YapEngine
import YapMac

private final class SelectedLanguageBox: @unchecked Sendable {
    private let lock = NSLock()
    private var language: String

    init(language: String) {
        self.language = language
    }

    func get() -> String {
        lock.withLock { language }
    }

    func set(_ value: String) {
        lock.withLock { language = value }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, ObservableObject {
    let settings = AppSettings()
    let permissions = PermissionService()
    private let launchAtLogin = LaunchAtLoginService()

    @Published private(set) var supportedLanguages: [String] = [AppSettings.defaultLanguage]
    @Published private(set) var modelLoadError: String?
    @Published private(set) var dictationState: DictationState = .idle
    @Published private(set) var permissionStatus = PermissionStatus(
        microphoneGranted: false,
        accessibilityGranted: false,
        inputMonitoringGranted: false
    )
    @Published private(set) var canRequestMicrophone = false
    @Published private(set) var hotkeyMonitorMode: HotkeyMonitorMode = .inactive
    @Published private(set) var hotkeyDisabledReason: String?
    @Published private(set) var launchAtLoginEnabled = false

    private let overlayPanel = OverlayPanel.makePanel()
    private let languageBox = SelectedLanguageBox(language: AppSettings.defaultLanguage)

    private var models: YapModels?
    private var hotkeyMonitor: HotkeyMonitor?
    private var dictationController: DictationController?
    private var statusBarController: StatusBarController?
    private var settingsWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var onboardingSession: OnboardingSessionState?
    private var permissionRecoveryTimer: Timer?
    private var localKeyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    private var activeSessionLanguage: String = AppSettings.defaultLanguage
    private var wasDictationActive = false
    private var dictationActivityToken: NSObjectProtocol?
    private var attemptedActiveTapUpgrade = false

    var hasLoadedModels: Bool {
        models != nil
    }

    var hotkeyMonitorActive: Bool {
        hotkeyMonitorMode.isActive
    }

    var canManageLaunchAtLogin: Bool {
        launchAtLogin.isAvailable
    }

    var needsPermissionAttention: Bool {
        models != nil && (
            !hotkeyMonitorActive
                || !permissionStatus.accessibilityGranted
                || !permissionStatus.microphoneGranted
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        installMainMenu()
        configureOverlayActions()
        installLocalEscapeMonitor()
        loadModelsAndConfigureDictation()
        refreshPermissions()
        refreshLaunchAtLoginStatus()
        observeSettings()
        statusBarController = StatusBarController(appDelegate: self)
        if settings.hasCompletedOnboarding {
            openSettings()
        } else {
            openOnboarding(forceStartAtAccess: false)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let onboardingWindow, onboardingWindow.isVisible {
            NSApp.activate(ignoringOtherApps: true)
            onboardingWindow.makeKeyAndOrderFront(nil)
            return true
        }
        openSettings()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionRecoveryTimer?.invalidate()
        permissionRecoveryTimer = nil
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        dictationController?.cancel()
        hotkeyMonitor?.stop()
        overlayPanel.orderOut(nil)
        endDictationActivity()
    }

    func toggleDictation() {
        guard let dictationController else { return }
        switch dictationState {
        case .listening:
            dictationController.stop()
        case .finalizing:
            break
        case .idle, .cancelled, .error:
            dictationController.start()
            if dictationController.state.isActiveSession {
                hotkeyMonitor?.notifySessionStartedExternally()
            }
        }
    }

    func stopDictation() {
        dictationController?.stop()
    }

    func cancelDictation() {
        dictationController?.cancel()
    }

    func setRecordingShortcut(_ isRecording: Bool) {
        if isRecording && dictationState.isActiveSession {
            dictationController?.cancel()
        }
        hotkeyMonitor?.setPaused(isRecording)
    }

    func refreshLaunchAtLoginStatus() {
        let enabled = launchAtLogin.isEnabled
        if launchAtLoginEnabled != enabled {
            launchAtLoginEnabled = enabled
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        _ = launchAtLogin.setEnabled(enabled)
        refreshLaunchAtLoginStatus()
    }

    func openOnboarding(forceStartAtAccess: Bool = false) {
        refreshPermissions()
        refreshLaunchAtLoginStatus()

        let startStep: OnboardingStep = forceStartAtAccess
            ? .access
            : OnboardingFlow.initialStep(
                permissions: permissionStatus,
                hotkeyMonitorActive: hotkeyMonitorActive
            )
        let shouldAutoAdvance = !forceStartAtAccess || !OnboardingFlow.isAccessReady(
            permissions: permissionStatus,
            hotkeyMonitorActive: hotkeyMonitorActive
        )

        if let onboardingWindow, let onboardingSession {
            onboardingSession.step = startStep
            onboardingSession.autoAdvanceFromAccess = shouldAutoAdvance
            NSApp.activate(ignoringOtherApps: true)
            onboardingWindow.makeKeyAndOrderFront(nil)
            updatePermissionRecoveryTimer()
            return
        }

        let session = OnboardingSessionState(
            step: startStep,
            autoAdvanceFromAccess: shouldAutoAdvance
        )
        let rootView = OnboardingView(
            appDelegate: self,
            settings: settings,
            session: session,
            onFinish: { [weak self] in
                self?.completeOnboardingAndClose()
            }
        )
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "yap"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(NSSize(width: 480, height: 330))
        window.center()

        onboardingSession = session
        onboardingWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        updatePermissionRecoveryTimer()
    }

    func completeOnboardingAndClose() {
        setRecordingShortcut(false)
        settings.hasCompletedOnboarding = true
        onboardingWindow?.orderOut(nil)
        updatePermissionRecoveryTimer()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closedWindow = notification.object as? NSWindow,
              closedWindow === onboardingWindow
        else {
            return
        }
        setRecordingShortcut(false)
        if let session = onboardingSession {
            let accessReady = OnboardingFlow.isAccessReady(
                permissions: permissionStatus,
                hotkeyMonitorActive: hotkeyMonitorActive
            )
            if OnboardingFlow.shouldCompleteOnWindowClose(step: session.step, accessReady: accessReady) {
                settings.hasCompletedOnboarding = true
            }
        }
        updatePermissionRecoveryTimer()
    }

    func refreshPermissions() {
        let newStatus = permissions.status()
        if permissionStatus != newStatus {
            permissionStatus = newStatus
        }

        let newCanRequestMic = AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        if canRequestMicrophone != newCanRequestMic {
            canRequestMicrophone = newCanRequestMic
        }

        if OnboardingFlow.shouldStartHotkeyMonitor(permissions: newStatus) {
            ensureHotkeyMonitorRunning(accessibilityGranted: newStatus.accessibilityGranted)
        } else {
            attemptedActiveTapUpgrade = false
            if hotkeyMonitor?.isRunning == true {
                hotkeyMonitor?.stop()
            }
            syncHotkeyMonitorMode()
        }

        updatePermissionRecoveryTimer()
    }

    func retryHotkeyMonitor() {
        hotkeyDisabledReason = nil
        attemptedActiveTapUpgrade = false
        hotkeyMonitor?.stop()
        refreshPermissions()
    }

    func requestMicrophonePermission() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            _ = await self.permissions.requestMicrophone()
            self.refreshPermissions()
        }
    }

    func requestAccessibilityPermission() {
        permissions.requestAccessibility()
        refreshPermissions()
    }

    func requestInputMonitoringPermission() {
        permissions.requestInputMonitoring()
        refreshPermissions()
    }

    func openMicrophoneSettings() {
        permissions.openMicrophoneSettings()
    }

    func openAccessibilitySettings() {
        permissions.openAccessibilitySettings()
    }

    func openInputMonitoringSettings() {
        permissions.openInputMonitoringSettings()
    }

    func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        guard bundleURL.pathExtension == "app" else {
            NSApp.terminate(nil)
            return
        }

        dictationController?.cancel()
        hotkeyMonitor?.stop()

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async {
                NSApp.terminate(nil)
            }
        }
    }

    func openSettings() {
        refreshPermissions()
        if let settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }

        let rootView = SettingsView(appDelegate: self, settings: settings)
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "yap"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 580, height: 370))
        window.center()
        settingsWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func quit() {
        NSApp.terminate(nil)
    }

    private func configureOverlayActions() {
        overlayPanel.onStop = { [weak self] in
            self?.stopDictation()
        }
        overlayPanel.onCancel = { [weak self] in
            self?.cancelDictation()
        }
    }

    private func installLocalEscapeMonitor() {
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == UInt16(kVK_Escape), self.dictationState.isActiveSession else {
                return event
            }
            self.cancelDictation()
            return nil
        }
    }

    private func loadModelsAndConfigureDictation() {
        do {
            let paths = try ModelManager().resolveModels(bundleResourceURL: Bundle.main.resourceURL)
            let loadedModels = try YapModels(paths: paths)
            self.models = loadedModels
            self.modelLoadError = nil

            let languages = loadedModels.supportedLanguages.isEmpty
                ? [AppSettings.defaultLanguage]
                : loadedModels.supportedLanguages
            self.supportedLanguages = languages

            let resolvedLanguage = (try? loadedModels.validateLanguage(settings.language)) ?? languages[0]
            if settings.language != resolvedLanguage {
                settings.language = resolvedLanguage
            }
            languageBox.set(resolvedLanguage)
            activeSessionLanguage = resolvedLanguage

            let languageBox = self.languageBox
            let controller = DictationController(
                permissions: permissions,
                audioCapture: MicCapture(),
                textInserter: TextInserter(),
                sessionFactory: {
                    try YapSession(models: loadedModels, language: languageBox.get())
                }
            )
            controller.onStateChange = { [weak self] newState in
                self?.handleDictationStateChange(newState)
            }
            controller.onAudioTelemetry = { [weak self] telemetry in
                self?.overlayPanel.pushAudioTelemetry(telemetry)
            }
            self.dictationController = controller

            let monitor = HotkeyMonitor(
                shortcut: settings.shortcut,
                triggerMode: settings.triggerMode,
                onTapDisabledPermanently: { [weak self] reason in
                    guard let self else { return }
                    self.hotkeyDisabledReason = reason
                    self.syncHotkeyMonitorMode()
                    self.updatePermissionRecoveryTimer()
                },
                onAction: { [weak self] action in
                    guard let self, let controller = self.dictationController else { return }
                    self.hotkeyMonitor?.dispatch(action, to: controller)
                }
            )
            self.hotkeyMonitor = monitor
        } catch {
            self.models = nil
            self.modelLoadError = error.localizedDescription
            self.hotkeyMonitorMode = .inactive
        }
    }

    private func ensureHotkeyMonitorRunning(accessibilityGranted: Bool) {
        guard let hotkeyMonitor else {
            syncHotkeyMonitorMode()
            return
        }
        if hotkeyDisabledReason != nil {
            syncHotkeyMonitorMode()
            return
        }
        if OnboardingFlow.shouldUpgradeTapToActive(
            currentMode: hotkeyMonitor.mode,
            accessibilityGranted: accessibilityGranted
        ) && !attemptedActiveTapUpgrade {
            attemptedActiveTapUpgrade = true
            hotkeyMonitor.stop()
            _ = hotkeyMonitor.start()
        } else if !hotkeyMonitor.isRunning {
            _ = hotkeyMonitor.start()
        }
        syncHotkeyMonitorMode()
    }

    private func syncHotkeyMonitorMode() {
        let currentMode = hotkeyMonitor?.mode ?? .inactive
        if hotkeyMonitorMode != currentMode {
            hotkeyMonitorMode = currentMode
        }
    }

    private func updatePermissionRecoveryTimer() {
        let onboardingVisible = onboardingWindow?.isVisible == true
        if (needsPermissionAttention && hotkeyDisabledReason == nil) || onboardingVisible {
            guard permissionRecoveryTimer == nil else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshPermissions()
                }
            }
            timer.tolerance = 0.2
            permissionRecoveryTimer = timer
        } else {
            permissionRecoveryTimer?.invalidate()
            permissionRecoveryTimer = nil
        }
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        let openItem = NSMenuItem(
            title: "Open yap…",
            action: #selector(handleOpenSettingsMenuItem),
            keyEquivalent: ","
        )
        openItem.target = self
        appMenu.addItem(openItem)
        let onboardingItem = NSMenuItem(
            title: "Run Setup Guide…",
            action: #selector(handleOpenOnboardingMenuItem),
            keyEquivalent: ""
        )
        onboardingItem.target = self
        appMenu.addItem(onboardingItem)
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit yap",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApp.mainMenu = mainMenu
    }

    @objc private func handleOpenSettingsMenuItem() {
        openSettings()
    }

    @objc private func handleOpenOnboardingMenuItem() {
        openOnboarding(forceStartAtAccess: true)
    }

    private func handleDictationStateChange(_ newState: DictationState) {
        let wasActive = wasDictationActive
        let isActive = newState.isActiveSession
        wasDictationActive = isActive

        if !wasActive && isActive {
            beginDictationActivity()
        } else if wasActive && !isActive {
            endDictationActivity()
        }

        if !wasActive, case .listening = newState {
            activeSessionLanguage = languageBox.get()
        }

        let staysListening: Bool
        if case .listening = dictationState, case .listening = newState {
            staysListening = true
        } else {
            staysListening = false
        }
        if !staysListening {
            dictationState = newState
        }

        overlayPanel.update(
            state: newState,
            language: isActive ? activeSessionLanguage : settings.language
        )

        if wasActive && !isActive {
            hotkeyMonitor?.notifySessionEndedExternally()
        }
    }

    private func beginDictationActivity() {
        guard dictationActivityToken == nil else { return }
        dictationActivityToken = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
            reason: "Active voice dictation and live audio overlay"
        )
    }

    private func endDictationActivity() {
        guard let token = dictationActivityToken else { return }
        ProcessInfo.processInfo.endActivity(token)
        dictationActivityToken = nil
    }

    private func observeSettings() {
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.attemptedActiveTapUpgrade = false
                self.refreshPermissions()
            }
            .store(in: &cancellables)

        settings.$language
            .removeDuplicates()
            .sink { [weak self] newLanguage in
                guard let self else { return }
                let resolved: String
                if let models = self.models {
                    resolved = (try? models.validateLanguage(newLanguage)) ?? self.supportedLanguages[0]
                    if resolved != newLanguage {
                        self.settings.language = resolved
                        return
                    }
                } else {
                    resolved = newLanguage
                }
                self.languageBox.set(resolved)
                if !self.dictationState.isActiveSession {
                    self.activeSessionLanguage = resolved
                }
            }
            .store(in: &cancellables)

        settings.$shortcut
            .combineLatest(settings.$triggerMode)
            .dropFirst()
            .sink { [weak self] shortcut, triggerMode in
                self?.hotkeyMonitor?.updateConfiguration(shortcut: shortcut, triggerMode: triggerMode)
            }
            .store(in: &cancellables)
    }
}
