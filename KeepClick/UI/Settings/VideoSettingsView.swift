import SwiftUI

public struct VideoSettingsView: View {
    @Bindable var settings: AppSettings

    public init(settings: AppSettings) {
        self.settings = settings
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Видео")
                .font(.title3.weight(.bold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 12) {
                GridRow {
                    Text("Кодек")
                        .frame(width: 190, alignment: .leading)
                    Picker("", selection: $settings.video.codec) {
                        ForEach(VideoCodecOption.allCases) { codec in
                            Text(codec.displayName).tag(codec)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }

                GridRow {
                    Text("Частота кадров")
                        .frame(width: 190, alignment: .leading)
                    Picker("", selection: $settings.video.frameRate) {
                        ForEach(VideoFrameRate.allCases) { fps in
                            Text(fps.displayName).tag(fps)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 320)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                Toggle("Записывать системный звук", isOn: $settings.video.capturesSystemAudio)
                Toggle("Записывать микрофон", isOn: $settings.video.capturesMicrophone)
                Toggle("Показывать курсор", isOn: $settings.video.showsCursor)
            }
            .padding(.top, 4)
        }
    }
}
