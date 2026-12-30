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
        badgeView.layer?.cornerRadius = 2.75
        badgeView.translatesAutoresizingMaskIntoConstraints = false
        badgeView.isHidden = true
        button.addSubview(badgeView)

        NSLayoutConstraint.activate([
            badgeView.widthAnchor.constraint(equalToConstant: 5.5),
            badgeView.heightAnchor.constraint(equalToConstant: 5.5),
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
        let isActiveSession: Bool
        switch appDelegate.dictationState {
        case .listening, .finalizing:
            isActiveSession = true
        case .idle, .cancelled, .error:
            isActiveSession = false
        }

        let needsAttention = appDelegate.modelLoadError != nil
            || appDelegate.hotkeyDisabledReason != nil
            || appDelegate.needsPermissionAttention

        guard let button = statusItem.button, isActiveSession || needsAttention else {
            badgeView.isHidden = true
            return
        }

        button.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = NSColor.labelColor.cgColor
            if isActiveSession {
                self.badgeView.layer?.backgroundColor = color
                self.badgeView.layer?.borderWidth = 0
                self.badgeView.layer?.borderColor = nil
            } else {
                self.badgeView.layer?.backgroundColor = NSColor.clear.cgColor
                self.badgeView.layer?.borderWidth = 1.25
                self.badgeView.layer?.borderColor = color
            }
        }
        badgeView.isHidden = false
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

        menu.addItem(.separator())

        let openWindowItem = NSMenuItem(
            title: "Open yap…",
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        openWindowItem.target = self
        menu.addItem(openWindowItem)

        let setupGuideItem = NSMenuItem(
            title: "Run Setup Guide…",
            action: #selector(handleOpenOnboarding),
            keyEquivalent: ""
        )
        setupGuideItem.target = self
        menu.addItem(setupGuideItem)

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
                return "Shortcut paused — open yap"
            }
            if appDelegate.needsPermissionAttention {
                return "Setup needed — open yap"
            }
            return "Ready · \(appDelegate.settings.language) · Offline"
        }
    }

    @objc private func handleToggleDictation() {
        appDelegate.toggleDictation()
    }

    @objc private func handleCancelDictation() {
        appDelegate.cancelDictation()
    }

    @objc private func handleOpenSettings() {
        appDelegate.openSettings()
    }

    @objc private func handleOpenOnboarding() {
        appDelegate.openOnboarding(forceStartAtAccess: true)
    }

    @objc private func handleQuit() {
        appDelegate.quit()
    }
}
