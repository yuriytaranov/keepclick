import AppKit
import Foundation

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public private(set) var settings: AppSettings!
    public private(set) var coordinator: CaptureCoordinator!
    public private(set) var menuBarController: MenuBarController!

    public func applicationDidFinishLaunching(_ notification: Notification) {
        // KeepClick operates exclusively from the macOS Menu Bar without a Dock icon
        NSApp.setActivationPolicy(.accessory)

        let storageManager = StorageManager()
        let appSettings = AppSettings(storageManager: storageManager)
        let captureCoordinator = CaptureCoordinator(
            settings: appSettings,
            storageManager: storageManager
        )
        let menuController = MenuBarController(
            coordinator: captureCoordinator,
            settings: appSettings
        )

        self.settings = appSettings
        self.coordinator = captureCoordinator
        self.menuBarController = menuController
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let coordinator,
              coordinator.audioState.isRecording || coordinator.videoState.isRecording else {
            return .terminateNow
        }

        Task { @MainActor in
            await coordinator.stopAllActiveRecordingsForTermination()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
