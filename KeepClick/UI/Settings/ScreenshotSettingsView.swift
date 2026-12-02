import SwiftUI

public struct ScreenshotSettingsView: View {
    @Bindable var settings: AppSettings

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Скриншоты")
                .font(.title3.weight(.bold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Text("Формат")
                        .frame(width: 190, alignment: .leading)
                    Picker("", selection: $settings.screenshot.format) {
                        ForEach(ScreenshotFormat.allCases) { format in
                            Text(format.displayName).tag(format)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("Область захвата")
                        .frame(width: 190, alignment: .leading)
                    Picker("", selection: $settings.screenshot.area) {
                        ForEach(ScreenshotArea.allCases) { area in
                            Text(area.displayName).tag(area)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }
            }

            Toggle("Копировать в буфер обмена", isOn: $settings.screenshot.copyToClipboard)
                .padding(.top, 4)
        }
    }
}
