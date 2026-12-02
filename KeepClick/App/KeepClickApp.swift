import SwiftUI

@main
struct KeepClickApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            if let settings = appDelegate.settings,
               let coordinator = appDelegate.coordinator {
                SettingsView(settings: settings, coordinator: coordinator)
            }
        }
    }
}
