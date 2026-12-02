import SwiftUI

public struct GeneralSettingsView: View {
    @Bindable var settings: AppSettings
    let coordinator: CaptureCoordinator

    public init(settings: AppSettings, coordinator: CaptureCoordinator) {
        self.settings = settings
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Основные")
                .font(.title3.weight(.bold))

            VStack(alignment: .leading, spacing: 12) {
                Toggle("Запускать при входе в macOS", isOn: $settings.launchAtLogin)
                Toggle("Уведомлять о сохранении файлов", isOn: $settings.notifyOnSave)
                Toggle("Показывать таймер записи в Menu Bar", isOn: $settings.showTimerInMenuBar)
                    .onChange(of: settings.showTimerInMenuBar) { _, _ in
                        coordinator.refreshTimerLabel()
                        coordinator.onStateChange?()
                    }
            }

            Text("KeepClick работает в фоне и не отображается в Dock.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }
}
