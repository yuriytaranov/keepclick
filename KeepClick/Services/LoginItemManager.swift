import Foundation
import OSLog
import ServiceManagement

public final class LoginItemManager: Sendable {
    private let logger = Logger(subsystem: "com.keepclick.app", category: "LoginItemManager")

    public init() {}

    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> Bool {
        // SMAppService requires running inside a valid .app bundle
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            logger.debug("Skipping SMAppService registration outside .app bundle")
            return enabled
        }

        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
            return SMAppService.mainApp.status == .enabled
        } catch {
            logger.error("Failed to update login item (enabled=\(enabled)): \(error.localizedDescription)")
            return SMAppService.mainApp.status == .enabled
        }
    }
}
