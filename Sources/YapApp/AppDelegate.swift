import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import Foundation
import SwiftUI
import YapEngine
import YapMac
import YapServer

enum LocalServerStatus: Equatable {
    case stopped
    case starting
    case running(port: Int)
}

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

private final class ServerLifecycleBox: @unchecked Sendable {
    private let lock = NSLock()
    private var activeServer: YapServer?
    private var startingServer: YapServer?
    private var terminating = false

    func beginStarting(_ server: YapServer) -> Bool {
        lock.withLock {
            guard !terminating else { return false }
            startingServer = server
            return true
        }
    }

    func finishStarting(_ server: YapServer) -> Bool {
        lock.withLock {
            if startingServer === server {
                startingServer = nil
            }
            guard !terminating else { return false }
            activeServer = server
            return true
        }
    }

    func clearStarting(_ server: YapServer) {
        lock.withLock {
            if startingServer === server {
                startingServer = nil
            }
        }
    }

    func takeActive() -> YapServer? {
        lock.withLock {
            let current = activeServer
            activeServer = nil
            return current
        }
    }

    func beginTermination() -> [YapServer] {
        lock.withLock {
            terminating = true
            var servers: [YapServer] = []
            if let activeServer {
                servers.append(activeServer)
                self.activeServer = nil
            }
            if let startingServer {
                servers.append(startingServer)
                self.startingServer = nil
            }
            return servers
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    let settings = AppSettings()
    let permissions = PermissionService()

    @Published private(set) var supportedLanguages: [String] = [AppSettings.defaultLanguage]
    @Published private(set) var modelLoadError: String?
    @Published private(set) var dictationState: DictationState = .idle
    @Published private(set) var serverStatus: LocalServerStatus = .stopped
    @Published private(set) var serverError: String?
    @Published private(set) var permissionStatus = PermissionStatus(
        microphoneGranted: false,
        accessibilityGranted: false,
        inputMonitoringGranted: false
    )
    @Published private(set) var canRequestMicrophone = false
    @Published private(set) var hotkeyMonitorMode: HotkeyMonitorMode = .inactive
    @Published private(set) var hotkeyDisabledReason: String?

    private let overlayPanel = OverlayPanel.makePanel()
    private let languageBox = SelectedLanguageBox(language: AppSettings.defaultLanguage)
    private let serverBox = ServerLifecycleBox()

    private var models: YapModels?
    private var hotkeyMonitor: HotkeyMonitor?
    private var dictationController: DictationController?
    private var statusBarController: StatusBarController?
    private var settingsWindow: NSWindow?
    private var permissionRecoveryTimer: Timer?
    private var localKeyMonitor: Any?
    private var cancellables = Set<AnyCancellable>()

    private var activeSessionLanguage: String = AppSettings.defaultLanguage
    private var wasDictationActive = false
    private var desiredServerGeneration: UInt64 = 0
    private var lastFailedServerGeneration: UInt64?
    private var serverNeedsReconcile = false
    private var serverTransitionTask: Task<Void, Never>?

    var hasLoadedModels: Bool {
        models != nil
    }

    var hotkeyMonitorActive: Bool {
        hotkeyMonitorMode.isActive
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
        observeSettings()
        statusBarController = StatusBarController(appDelegate: self)
        openSettings()

        if settings.httpApiEnabled && models != nil {
            desiredServerGeneration &+= 1
            requestServerReconcile()
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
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
        serverTransitionTask?.cancel()

        let serversToStop = serverBox.beginTermination()
        guard !serversToStop.isEmpty else { return }

        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            for server in serversToStop {
                await server.stop()
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + .seconds(2))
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

    func toggleHTTPApi() {
        guard models != nil else { return }
        settings.httpApiEnabled.toggle()
    }

    func retryServer() {
        guard models != nil, settings.httpApiEnabled else { return }
        lastFailedServerGeneration = nil
        serverError = nil
        desiredServerGeneration &+= 1
        requestServerReconcile()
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

        if newStatus.accessibilityGranted || newStatus.inputMonitoringGranted {
            ensureHotkeyMonitorRunning()
        } else {
            syncHotkeyMonitorMode()
        }

        updatePermissionRecoveryTimer()
    }

    func retryHotkeyMonitor() {
        hotkeyDisabledReason = nil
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
        serverTransitionTask?.cancel()

        Task { @MainActor [weak self] in
            if let self {
                let serversToStop = self.serverBox.beginTermination()
                for server in serversToStop {
                    await Self.stopOffMainActor(server)
                }
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: bundleURL, configuration: configuration) { _, _ in
                DispatchQueue.main.async {
                    NSApp.terminate(nil)
                }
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
        window.setContentSize(NSSize(width: 500, height: 700))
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
            self.dictationController = controller

            let monitor = HotkeyMonitor(
                preset: settings.hotkey,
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
            ensureHotkeyMonitorRunning()
        } catch {
            self.models = nil
            self.modelLoadError = error.localizedDescription
            self.hotkeyMonitorMode = .inactive
        }
    }

    private func ensureHotkeyMonitorRunning() {
        guard let hotkeyMonitor else {
            syncHotkeyMonitorMode()
            return
        }
        if hotkeyDisabledReason != nil {
            syncHotkeyMonitorMode()
            return
        }
        if !hotkeyMonitor.isRunning {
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
        if needsPermissionAttention && hotkeyDisabledReason == nil {
            guard permissionRecoveryTimer == nil else { return }
            let timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshPermissions()
                }
            }
            timer.tolerance = 0.25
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
        let settingsItem = NSMenuItem(
            title: "Open yap Window…",
            action: #selector(handleOpenSettingsMenuItem),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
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

    private func handleDictationStateChange(_ newState: DictationState) {
        let wasActive = wasDictationActive
        let isActive = newState.isActiveSession
        wasDictationActive = isActive

        if !wasActive, case .listening = newState {
            activeSessionLanguage = languageBox.get()
        }

        dictationState = newState
        overlayPanel.update(
            state: newState,
            language: isActive ? activeSessionLanguage : settings.language,
            shortcutHint: overlayShortcutHint()
        )

        if wasActive && !isActive {
            hotkeyMonitor?.notifySessionEndedExternally()
        }
    }

    private func overlayShortcutHint() -> String {
        switch settings.triggerMode {
        case .hold:
            return "Release \(settings.hotkey.shortLabel) or click ■"
        case .toggle:
            return "Tap \(settings.hotkey.shortLabel) or click ■"
        }
    }

    private func observeSettings() {
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.refreshPermissions()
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

        settings.$hotkey
            .combineLatest(settings.$triggerMode)
            .dropFirst()
            .sink { [weak self] preset, triggerMode in
                self?.hotkeyMonitor?.updateConfiguration(preset: preset, triggerMode: triggerMode)
            }
            .store(in: &cancellables)

        settings.$httpApiEnabled
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                guard let self else { return }
                if !enabled {
                    self.serverError = nil
                    self.lastFailedServerGeneration = nil
                }
                self.desiredServerGeneration &+= 1
                self.requestServerReconcile()
            }
            .store(in: &cancellables)

        settings.$httpPort
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] _ in
                guard let self else { return }
                self.desiredServerGeneration &+= 1
                self.lastFailedServerGeneration = nil
                if self.settings.httpApiEnabled {
                    self.requestServerReconcile()
                } else {
                    self.serverError = nil
                }
            }
            .store(in: &cancellables)
    }

    private func requestServerReconcile() {
        serverNeedsReconcile = true
        guard serverTransitionTask == nil else { return }

        serverTransitionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.serverTransitionTask = nil }
            await self.runServerReconcileLoop()
        }
    }

    private func runServerReconcileLoop() async {
        while serverNeedsReconcile && !Task.isCancelled {
            serverNeedsReconcile = false
            let enabled = settings.httpApiEnabled
            let port = settings.httpPort
            let generation = desiredServerGeneration

            guard enabled, let models else {
                serverError = nil
                lastFailedServerGeneration = nil
                if let active = serverBox.takeActive() {
                    await Self.stopOffMainActor(active)
                }
                serverStatus = .stopped
                continue
            }

            if case .running(let activePort) = serverStatus, activePort == port {
                serverError = nil
                continue
            }

            if lastFailedServerGeneration == generation {
                continue
            }

            serverStatus = .starting
            serverError = nil

            if let active = serverBox.takeActive() {
                await Self.stopOffMainActor(active)
            }

            guard !Task.isCancelled && !serverNeedsReconcile else {
                continue
            }

            let candidate = YapServer(models: models, port: port)
            guard serverBox.beginStarting(candidate) else {
                serverStatus = .stopped
                return
            }

            do {
                let boundPort = try await Task.detached {
                    try await candidate.start()
                }.value

                guard !Task.isCancelled else {
                    serverBox.clearStarting(candidate)
                    await Self.stopOffMainActor(candidate)
                    serverStatus = .stopped
                    return
                }

                guard !serverNeedsReconcile,
                      settings.httpApiEnabled,
                      settings.httpPort == port,
                      desiredServerGeneration == generation
                else {
                    serverBox.clearStarting(candidate)
                    await Self.stopOffMainActor(candidate)
                    if !settings.httpApiEnabled {
                        serverStatus = .stopped
                    }
                    continue
                }

                guard serverBox.finishStarting(candidate) else {
                    await Self.stopOffMainActor(candidate)
                    serverStatus = .stopped
                    return
                }

                lastFailedServerGeneration = nil
                serverStatus = .running(port: boundPort)
            } catch {
                serverBox.clearStarting(candidate)
                await Self.stopOffMainActor(candidate)
                guard !Task.isCancelled else {
                    serverStatus = .stopped
                    return
                }
                guard !serverNeedsReconcile,
                      settings.httpApiEnabled,
                      settings.httpPort == port,
                      desiredServerGeneration == generation
                else {
                    if !settings.httpApiEnabled {
                        serverError = nil
                        serverStatus = .stopped
                    }
                    continue
                }
                lastFailedServerGeneration = generation
                serverStatus = .stopped
                serverError = "Could not listen on 127.0.0.1:\(port): \(error.localizedDescription)"
            }
        }
    }

    private static func stopOffMainActor(_ server: YapServer) async {
        await Task.detached {
            await server.stop()
        }.value
    }
}
