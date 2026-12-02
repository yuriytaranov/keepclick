import AppKit
import Foundation
import OSLog
import UserNotifications

public final class NotificationManager: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let logger = Logger(subsystem: "com.keepclick.app", category: "NotificationManager")
    private let isRunningInAppBundle: Bool

    public override init() {
        self.isRunningInAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        super.init()
        if isRunningInAppBundle {
            UNUserNotificationCenter.current().delegate = self
        }
    }

    public func notifyFileSaved(title: String, fileURL: URL, enabled: Bool) {
        guard enabled, isRunningInAppBundle else { return }

        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let refreshed = await center.notificationSettings()
            guard refreshed.authorizationStatus == .authorized || refreshed.authorizationStatus == .provisional else {
                return
            }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = fileURL.lastPathComponent
            content.userInfo = ["filePath": fileURL.path]

            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            do {
                try await center.add(request)
            } catch {
                logger.warning("Failed to post notification: \(error.localizedDescription)")
            }
        }
    }

    public func notifyWarning(title: String, message: String) {
        guard isRunningInAppBundle else {
            logger.warning("\(title): \(message)")
            return
        }

        Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .notDetermined {
                _ = try? await center.requestAuthorization(options: [.alert, .sound])
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = message
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: UUID().uuidString,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if let filePath = response.notification.request.content.userInfo["filePath"] as? String {
            let url = URL(fileURLWithPath: filePath)
            await MainActor.run {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        }
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
