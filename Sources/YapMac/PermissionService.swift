import AppKit
import ApplicationServices
import AVFoundation
import Foundation

public struct PermissionStatus: Equatable, Sendable {
    public let microphoneGranted: Bool
    public let accessibilityGranted: Bool

    public init(microphoneGranted: Bool, accessibilityGranted: Bool) {
        self.microphoneGranted = microphoneGranted
        self.accessibilityGranted = accessibilityGranted
    }
}

public protocol PermissionChecking: Sendable {
    func status() -> PermissionStatus
    func requestMicrophone() async -> Bool
    func openMicrophoneSettings()
    func openAccessibilitySettings()
}

public struct PermissionService: PermissionChecking, Sendable {
    private static let microphoneSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
    )!
    private static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    public init() {}

    public func status() -> PermissionStatus {
        PermissionStatus(
            microphoneGranted: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
            accessibilityGranted: AXIsProcessTrusted()
        )
    }

    public func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func openMicrophoneSettings() {
        NSWorkspace.shared.open(Self.microphoneSettingsURL)
    }

    public func openAccessibilitySettings() {
        NSWorkspace.shared.open(Self.accessibilitySettingsURL)
    }
}
