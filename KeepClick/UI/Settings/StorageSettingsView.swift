import AppKit
import SwiftUI

public struct StorageSettingsView: View {
    @Bindable var settings: AppSettings
    let storageManager: StorageManager

    public init(settings: AppSettings, storageManager: StorageManager) {
        self.settings = settings
        self.storageManager = storageManager
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Хранилище")
                .font(.title3.weight(.bold))

            HStack(spacing: 16) {
                Text("Папка для сохранения файлов")
                    .frame(width: 210, alignment: .leading)

                Menu {
                    Button("Выбрать другую папку...") {
                        chooseFolder()
                    }
                    Button("Открыть в Finder") {
                        try? FileManager.default.createDirectory(at: settings.storageRootURL, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.storageRootURL)
                    }
                    Divider()
                    Button("По умолчанию (~/Documents/KeepClick)") {
                        settings.updateStorageDirectory(StorageManager.defaultRootDirectory)
                    }
                } label: {
                    HStack {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(settings.displayStoragePath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                    }
                }
                .frame(maxWidth: 310)
            }

            Toggle("Создавать отдельные папки для типов файлов", isOn: $settings.useSubdirectories)
                .padding(.top, 2)

            HStack(spacing: 12) {
                if settings.useSubdirectories {
                    Text("Audio/  •  Video/  •  Screenshots/")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Все файлы сохраняются напрямую в выбранную папку.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if let freeBytes = storageManager.availableDiskSpaceBytes(at: settings.storageRootURL) {
                    Text("Свободно: \(ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Выберите папку для сохранения записей KeepClick"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = settings.storageRootURL

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let selectedURL = panel.url {
            settings.updateStorageDirectory(selectedURL)
        }
    }
}
