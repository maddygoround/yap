import Foundation
import Testing
import YapMac

@Suite
struct OnboardingFlowTests {
    @Test
    func hasCompletedOnboardingDefaultsFalseAndPersists() {
        let suiteName = "yap.tests.onboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let initial = AppSettings(defaults: defaults)
        #expect(initial.hasCompletedOnboarding == false)

        initial.hasCompletedOnboarding = true
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.hasCompletedOnboarding == true)
    }

    @Test
    func initialStepStartsAtAccessWhenMissingPermissionsAndAutoResumesAtTryDictationAfterRestart() {
        let missingAll = PermissionStatus(microphoneGranted: false, accessibilityGranted: false, inputMonitoringGranted: false)
        #expect(OnboardingFlow.initialStep(permissions: missingAll, hotkeyMonitorActive: false) == .access)

        let micOnly = PermissionStatus(microphoneGranted: true, accessibilityGranted: false, inputMonitoringGranted: false)
        #expect(OnboardingFlow.initialStep(permissions: micOnly, hotkeyMonitorActive: false) == .access)

        // Accessibility granted without Input Monitoring -> .activeTap active -> skips straight to Step 2!
        let micAndAX = PermissionStatus(microphoneGranted: true, accessibilityGranted: true, inputMonitoringGranted: false)
        #expect(OnboardingFlow.initialStep(permissions: micAndAX, hotkeyMonitorActive: true) == .tryDictation)

        // Mic + AX granted, but listener failed to activate -> stay on Step 1 and surface fallback
        #expect(OnboardingFlow.initialStep(permissions: micAndAX, hotkeyMonitorActive: false) == .access)
        #expect(OnboardingFlow.needsInputMonitoringFallback(permissions: micAndAX, hotkeyMonitorActive: false) == true)
        #expect(OnboardingFlow.needsInputMonitoringFallback(permissions: micAndAX, hotkeyMonitorActive: true) == false)
        #expect(OnboardingFlow.needsInputMonitoringFallback(permissions: micOnly, hotkeyMonitorActive: false) == false)
    }

    @Test
    func accessReadyAndWindowCloseCompletionRulesBehaveCleanly() {
        let readyPerms = PermissionStatus(microphoneGranted: true, accessibilityGranted: true, inputMonitoringGranted: false)
        let incompletePerms = PermissionStatus(microphoneGranted: true, accessibilityGranted: false, inputMonitoringGranted: false)

        #expect(OnboardingFlow.isAccessReady(permissions: readyPerms, hotkeyMonitorActive: true) == true)
        #expect(OnboardingFlow.isAccessReady(permissions: readyPerms, hotkeyMonitorActive: false) == false)
        #expect(OnboardingFlow.isAccessReady(permissions: incompletePerms, hotkeyMonitorActive: true) == false)

        // Closing the window on Step 1 before access is ready must NOT mark onboarding done
        #expect(OnboardingFlow.shouldCompleteOnWindowClose(step: .access, accessReady: false) == false)
        // Closing on Step 2 or Step 3 once access is ready cleanly completes onboarding
        #expect(OnboardingFlow.shouldCompleteOnWindowClose(step: .tryDictation, accessReady: true) == true)
        #expect(OnboardingFlow.shouldCompleteOnWindowClose(step: .ready, accessReady: true) == true)
        #expect(OnboardingFlow.shouldCompleteOnWindowClose(step: .ready, accessReady: false) == true)
    }

    @Test
    func shouldStartHotkeyMonitorRequiresAccessibilityAndNeverPrestartsListenOnlyTap() {
        let staleInputMonitoringOnly = PermissionStatus(
            microphoneGranted: true,
            accessibilityGranted: false,
            inputMonitoringGranted: true
        )
        let accessibilityGranted = PermissionStatus(
            microphoneGranted: false,
            accessibilityGranted: true,
            inputMonitoringGranted: false
        )
        let allGranted = PermissionStatus(
            microphoneGranted: true,
            accessibilityGranted: true,
            inputMonitoringGranted: true
        )

        #expect(OnboardingFlow.shouldStartHotkeyMonitor(permissions: staleInputMonitoringOnly) == false)
        #expect(OnboardingFlow.shouldStartHotkeyMonitor(permissions: accessibilityGranted) == true)
        #expect(OnboardingFlow.shouldStartHotkeyMonitor(permissions: allGranted) == true)
    }

    @Test
    func listenOnlyTapMustUpgradeToActiveTapWhenAccessibilityBecomesGranted() {
        #expect(OnboardingFlow.shouldUpgradeTapToActive(
            currentMode: .listenOnlyTap,
            accessibilityGranted: true
        ) == true)
        #expect(OnboardingFlow.shouldUpgradeTapToActive(
            currentMode: .listenOnlyTap,
            accessibilityGranted: false
        ) == false)
        #expect(OnboardingFlow.shouldUpgradeTapToActive(
            currentMode: .activeTap,
            accessibilityGranted: true
        ) == false)
        #expect(OnboardingFlow.shouldUpgradeTapToActive(
            currentMode: .inactive,
            accessibilityGranted: true
        ) == false)
    }

    @Test
    func settingsHidesInputMonitoringUnlessFallbackIsNeededOrActive() {
        let ready = PermissionStatus(microphoneGranted: true, accessibilityGranted: true, inputMonitoringGranted: false)
        let missingAX = PermissionStatus(microphoneGranted: true, accessibilityGranted: false, inputMonitoringGranted: false)

        #expect(OnboardingFlow.shouldShowInputMonitoringInSettings(permissions: ready, hotkeyMonitorMode: .activeTap) == false)
        #expect(OnboardingFlow.shouldShowInputMonitoringInSettings(permissions: missingAX, hotkeyMonitorMode: .inactive) == false)
        #expect(OnboardingFlow.shouldShowInputMonitoringInSettings(permissions: ready, hotkeyMonitorMode: .inactive) == true)
        #expect(OnboardingFlow.shouldShowInputMonitoringInSettings(permissions: ready, hotkeyMonitorMode: .listenOnlyTap) == true)
    }
}
