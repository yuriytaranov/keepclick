import AppKit
import SwiftUI

public struct AudioSettingsView: View {
    @Bindable var settings: AppSettings

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Аудио")
                .font(.title3.weight(.bold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Text("Источник звука")
                        .frame(width: 190, alignment: .leading)
                    Picker("", selection: $settings.audio.source) {
                        ForEach(AudioSource.allCases) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                if settings.audio.source == .application {
                    GridRow {
                        Text("Приложение")
                            .frame(width: 190, alignment: .leading)
                        Picker(
                            "",
                            selection: Binding(
                                get: { settings.audio.targetAppBundleID ?? "" },
                                set: { newBundleID in
                                    settings.audio.targetAppBundleID = newBundleID.isEmpty ? nil : newBundleID
                                    settings.audio.targetAppName = settings.runningAudioApps.first(where: { $0.bundleID == newBundleID })?.name
                                }
                            )
                        ) {
                            Text("Выберите приложение...").tag("")
                            ForEach(settings.runningAudioApps, id: \.bundleID) { app in
                                Text(app.name).tag(app.bundleID)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 320)
                    }
                }

                GridRow {
                    Text("Формат файла")
                        .frame(width: 190, alignment: .leading)
                    Picker("", selection: $settings.audio.format) {
                        ForEach(AudioFileFormat.allCases) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("Битрейт")
                        .frame(width: 190, alignment: .leading)
                        .foregroundStyle(settings.audio.format == .m4a ? .primary : .secondary)
                    Picker("", selection: $settings.audio.bitrate) {
                        ForEach(AACBitrate.allCases) { rate in
                            Text(rate.displayName).tag(rate)
                        }
                    }
                    .labelsHidden()
                    .disabled(settings.audio.format != .m4a)
                    .frame(maxWidth: 320)
                }
            }

            Text("Примерный размер часа записи: \(settings.audio.estimatedHourlySizeMB) МБ")
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .onAppear {
            refreshRunningApps()
        }
    }

    private func refreshRunningApps() {
        let ownBundleID = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (bundleID: String, name: String)? in
                guard let id = app.bundleIdentifier,
                      id != ownBundleID,
                      let name = app.localizedName,
                      !name.isEmpty else {
                    return nil
                }
                return (id, name)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        var seen = Set<String>()
        settings.runningAudioApps = apps.filter { seen.insert($0.bundleID).inserted }
    }
}
