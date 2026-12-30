import AppKit
import Combine
import YapMac

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem: NSStatusItem
    private let badgeView = NSView()
    private let menu = NSMenu()
    private unowned let appDelegate: AppDelegate
    private var cancellables = Set<AnyCancellable>()

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        menu.delegate = self
        statusItem.menu = menu
        configureButton()
        observeState()
        updateBadge()
    }

    func menuWillOpen(_ menu: NSMenu) {
        appDelegate.refreshPermissions()
        rebuildMenu()
    }

    private func configureButton() {
        guard let button = statusItem.button else { return }
        let symbol = NSImage(systemSymbolName: "waveform", accessibilityDescription: "yap")
        symbol?.isTemplate = true
        button.image = symbol
        button.imagePosition = .imageOnly
        button.setAccessibilityLabel("yap")
        button.toolTip = "yap — \(appDelegate.settings.shortcutSummary)"

        badgeView.wantsLayer = true
        badgeView.layer?.cornerRadius = 3
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.isHidden = true
        button.addSubview(badgeView)

        NSLayoutConstraint.activate([
            badgeView.widthAnchor.constraint(equalToConstant: 6),
            badgeView.heightAnchor.constraint(equalToConstant: 6),
            badgeView.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -2),
            badgeView.bottomAnchor.constraint(equalTo: button.bottomAnchor, constant: -3),
        ])
    }

    private func observeState() {
        appDelegate.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.updateBadge()
                }
            }
            .store(in: &cancellables)

        appDelegate.settings.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.statusItem.button?.toolTip = self.map {
                        "yap — \($0.appDelegate.settings.shortcutSummary)"
                    }
                }
            }
            .store(in: &cancellables)
    }

    private func updateBadge() {
        let color: NSColor?
        switch appDelegate.dictationState {
        case .listening, .finalizing:
            color = .systemRed
        case .idle, .cancelled, .error:
            if appDelegate.modelLoadError != nil
                || appDelegate.serverError != nil
                || appDelegate.hotkeyDisabledReason != nil
                || appDelegate.needsPermissionAttention
            {
                color = .systemOrange
            } else if case .running = appDelegate.serverStatus {
                color = .systemGreen
            } else {
                color = nil
            }
        }

        if let color {
            badgeView.layer?.backgroundColor = color.cgColor
            badgeView.isHidden = false
        } else {
            badgeView.isHidden = true
        }
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        let statusLine = NSMenuItem(title: statusSummaryText(), action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        let shortcutLine = NSMenuItem(
            title: "Shortcut: \(appDelegate.settings.shortcutSummary) · Esc cancels",
            action: nil,
            keyEquivalent: ""
        )
        shortcutLine.isEnabled = false
        menu.addItem(shortcutLine)

        menu.addItem(.separator())

        let dictationItem: NSMenuItem
        switch appDelegate.dictationState {
        case .listening:
            dictationItem = NSMenuItem(
                title: "Stop & Insert Dictation",
                action: #selector(handleToggleDictation),
                keyEquivalent: ""
            )
            dictationItem.target = self
            menu.addItem(dictationItem)

            let cancelItem = NSMenuItem(
                title: "Cancel Dictation (Esc)",
                action: #selector(handleCancelDictation),
                keyEquivalent: ""
            )
            cancelItem.target = self
            menu.addItem(cancelItem)
        case .finalizing:
            dictationItem = NSMenuItem(title: "Finalizing…", action: nil, keyEquivalent: "")
            dictationItem.isEnabled = false
            menu.addItem(dictationItem)

            let cancelItem = NSMenuItem(
                title: "Cancel Dictation (Esc)",
                action: #selector(handleCancelDictation),
                keyEquivalent: ""
            )
            cancelItem.target = self
            menu.addItem(cancelItem)
        case .idle, .cancelled, .error:
            dictationItem = NSMenuItem(
                title: "Start Dictation (\(appDelegate.settings.compactShortcutSummary))",
                action: #selector(handleToggleDictation),
                keyEquivalent: ""
            )
            dictationItem.target = self
            dictationItem.isEnabled = appDelegate.hasLoadedModels
            menu.addItem(dictationItem)
        }

        let apiItem = NSMenuItem(title: apiMenuTitle(), action: #selector(handleToggleAPI), keyEquivalent: "")
        apiItem.target = self
        apiItem.isEnabled = appDelegate.hasLoadedModels
        if case .running = appDelegate.serverStatus {
            apiItem.state = .on
        }
        menu.addItem(apiItem)

        menu.addItem(.separator())

        let openWindowItem = NSMenuItem(
            title: "Open yap Window…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        openWindowItem.target = self
        menu.addItem(openWindowItem)

        let quitItem = NSMenuItem(title: "Quit yap", action: #selector(handleQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    private func statusSummaryText() -> String {
        if appDelegate.modelLoadError != nil {
            return "Models unavailable — open yap"
        }
        switch appDelegate.dictationState {
        case .listening:
            return "Listening… · \(appDelegate.settings.language)"
        case .finalizing:
            return "Finalizing…"
        case .cancelled(let reason):
            return reason
        case .error(let message):
            return message
        case .idle:
            if appDelegate.hotkeyDisabledReason != nil {
                return "Hotkey paused — open yap"
            }
            if appDelegate.needsPermissionAttention {
                return "Shortcut setup needed — open yap"
            }
            return "Ready · \(appDelegate.settings.language) · Offline"
        }
    }

    private func apiMenuTitle() -> String {
        switch appDelegate.serverStatus {
        case .running(let port):
            return "Local HTTP API · :\(port)"
        case .starting:
            return "Local HTTP API · Starting…"
        case .stopped:
            return appDelegate.serverError != nil ? "Local HTTP API · Error" : "Local HTTP API"
        }
    }

    @objc private func handleToggleDictation() {
        appDelegate.toggleDictation()
    }

    @objc private func handleCancelDictation() {
        appDelegate.cancelDictation()
    }

    @objc private func handleToggleAPI() {
        appDelegate.toggleHTTPApi()
    }

    @objc private func handleOpenSettings() {
        appDelegate.openSettings()
    }

    @objc private func handleQuit() {
        appDelegate.quit()
    }
}
