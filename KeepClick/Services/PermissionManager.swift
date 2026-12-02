import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import OSLog

public enum PermissionKind: String, Sendable {
    case microphone = "Микрофон"
    case screenRecording = "Запись экрана"
    case systemAudio = "Запись системного звука"
}

public final class PermissionManager: Sendable {
    private let logger = Logger(subsystem: "com.keepclick.app", category: "PermissionManager")

    public init() {}

    public func hasMicrophonePermission() -> Bool {
        AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    }

    public func requestMicrophonePermissionIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            logger.info("Microphone permission prompt completed: granted=\(granted)")
            return granted
        case .denied, .restricted:
            logger.warning("Microphone permission denied or restricted")
            return false
        @unknown default:
            return false
        }
    }

    public func hasScreenRecordingPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public func requestScreenRecordingPermissionIfNeeded() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        let granted = CGRequestScreenCaptureAccess()
        logger.info("Screen recording permission requested: granted=\(granted)")
        return granted
    }

    @MainActor
    public func openSystemSettings(for kind: PermissionKind) {
        let urlString: String
        switch kind {
        case .microphone:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .screenRecording:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .systemAudio:
            urlString = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        }
        if let url = URL(string: urlString) {
            NSWorkspace.shared.open(url)
        }
    }
}
