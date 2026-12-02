import SwiftUI

public enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case audio
    case video
    case screenshots
    case shortcuts
    case storage

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .general: return "Основные"
        case .audio: return "Аудио"
        case .video: return "Видео"
        case .screenshots: return "Скриншоты"
        case .shortcuts: return "Клавиши"
        case .storage: return "Хранилище"
        }
    }

    public var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .audio: return "mic"
        case .video: return "video"
        case .screenshots: return "camera"
        case .shortcuts: return "viewfinder"
        case .storage: return "folder"
        }
    }
}

public struct SettingsView: View {
    @Bindable var settings: AppSettings
    let coordinator: CaptureCoordinator

    public init(settings: AppSettings, coordinator: CaptureCoordinator) {
        self.settings = settings
        self.coordinator = coordinator
    }

    private var selectedTab: SettingsTab {
        SettingsTab(rawValue: settings.selectedSettingsTab) ?? .general
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Custom native-styled segmented tab header matching KeepClick mockups
            HStack(spacing: 8) {
                ForEach(SettingsTab.allCases) { tab in
                    Button {
                        settings.selectedSettingsTab = tab.rawValue
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: tab.symbolName)
                                .font(.system(size: 16, weight: .regular))
                            Text(tab.title)
                                .font(.system(size: 11, weight: .medium))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .foregroundStyle(selectedTab == tab ? Color.accentColor : Color.secondary)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selectedTab == tab ? Color.accentColor.opacity(0.12) : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            Group {
                switch selectedTab {
                case .general:
                    GeneralSettingsView(settings: settings, coordinator: coordinator)
                case .audio:
                    AudioSettingsView(settings: settings)
                case .video:
                    VideoSettingsView(settings: settings)
                case .screenshots:
                    ScreenshotSettingsView(settings: settings)
                case .shortcuts:
                    ShortcutSettingsView(settings: settings, coordinator: coordinator)
                case .storage:
                    StorageSettingsView(settings: settings, storageManager: coordinator.storageManager)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)
        }
        .frame(width: 620, height: 340)
    }
}
