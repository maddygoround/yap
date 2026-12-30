import Foundation

public enum OnboardingStep: Int, CaseIterable, Equatable, Sendable {
    case access = 0
    case tryDictation = 1
    case ready = 2
}

public enum OnboardingFlow {
    public static func isAccessReady(
        permissions: PermissionStatus,
        hotkeyMonitorActive: Bool
    ) -> Bool {
        permissions.microphoneGranted
            && permissions.accessibilityGranted
            && hotkeyMonitorActive
    }

    public static func needsInputMonitoringFallback(
        permissions: PermissionStatus,
        hotkeyMonitorActive: Bool
    ) -> Bool {
        permissions.microphoneGranted
            && permissions.accessibilityGranted
            && !hotkeyMonitorActive
    }

    public static func shouldShowInputMonitoringInSettings(
        permissions: PermissionStatus,
        hotkeyMonitorMode: HotkeyMonitorMode
    ) -> Bool {
        hotkeyMonitorMode == .listenOnlyTap
            || needsInputMonitoringFallback(
                permissions: permissions,
                hotkeyMonitorActive: hotkeyMonitorMode.isActive
            )
    }

    public static func initialStep(
        permissions: PermissionStatus,
        hotkeyMonitorActive: Bool
    ) -> OnboardingStep {
        isAccessReady(permissions: permissions, hotkeyMonitorActive: hotkeyMonitorActive)
            ? .tryDictation
            : .access
    }

    public static func shouldStartHotkeyMonitor(
        permissions: PermissionStatus
    ) -> Bool {
        permissions.accessibilityGranted
    }

    public static func shouldUpgradeTapToActive(
        currentMode: HotkeyMonitorMode,
        accessibilityGranted: Bool
    ) -> Bool {
        accessibilityGranted && currentMode == .listenOnlyTap
    }

    public static func shouldCompleteOnWindowClose(
        step: OnboardingStep,
        accessReady: Bool
    ) -> Bool {
        switch step {
        case .access:
            return false
        case .tryDictation:
            return accessReady
        case .ready:
            return true
        }
    }
}
