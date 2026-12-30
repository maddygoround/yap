import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Foundation

public struct PermissionStatus: Equatable, Sendable {
    public let microphoneGranted: Bool
    public let accessibilityGranted: Bool
    public let inputMonitoringGranted: Bool

    public init(
        microphoneGranted: Bool,
        accessibilityGranted: Bool,
        inputMonitoringGranted: Bool = true
    ) {
        self.microphoneGranted = microphoneGranted
        self.accessibilityGranted = accessibilityGranted
        self.inputMonitoringGranted = inputMonitoringGranted
    }
}

public protocol PermissionChecking: Sendable {
    func status() -> PermissionStatus
    func requestMicrophone() async -> Bool
    func requestAccessibility()
    func requestInputMonitoring()
    func openMicrophoneSettings()
    func openAccessibilitySettings()
    func openInputMonitoringSettings()
}

public extension PermissionChecking {
    func requestAccessibility() {
        openAccessibilitySettings()
    }

    func requestInputMonitoring() {
        openInputMonitoringSettings()
    }

    func openInputMonitoringSettings() {}
}

public struct PermissionService: PermissionChecking, Sendable {
    private static let microphoneSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    )!
    private static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!
    private static let inputMonitoringSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent"
    )!

    public init() {}

    public func status() -> PermissionStatus {
        PermissionStatus(
            microphoneGranted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            accessibilityGranted: AXIsProcessTrusted(),
            inputMonitoringGranted: CGPreflightListenEventAccess()
        )
    }

    public func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func requestAccessibility() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        openAccessibilitySettings()
    }

    public func requestInputMonitoring() {
        _ = CGRequestListenEventAccess()
        openInputMonitoringSettings()
    }

    public func openMicrophoneSettings() {
        NSWorkspace.shared.open(Self.microphoneSettingsURL)
    }

    public func openAccessibilitySettings() {
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
    }

    public func openInputMonitoringSettings() {
        NSWorkspace.shared.open(Self.inputMonitoringSettingsURL)
    }
}
