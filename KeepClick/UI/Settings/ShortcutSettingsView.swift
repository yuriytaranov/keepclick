import SwiftUI

public struct ShortcutSettingsView: View {
    @Bindable var settings: AppSettings
    let coordinator: CaptureCoordinator

    public init(settings: AppSettings, coordinator: CaptureCoordinator) {
        self.settings = settings
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Клавиши")
                .font(.title3.weight(.bold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 12) {
                shortcutRow(for: .toggleAudio)
                shortcutRow(for: .takeScreenshot)
                shortcutRow(for: .toggleVideo)
            }

            if let conflict = settings.shortcutConflict {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(conflict.localizedDescription)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Button("Восстановить по умолчанию") {
                settings.resetShortcutsToDefaults()
                coordinator.onStateChange?()
            }
            .buttonStyle(.link)
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private func shortcutRow(for action: CaptureAction) -> some View {
        GridRow {
            Text(action.displayName)
                .frame(width: 190, alignment: .leading)
            Picker(
                "",
                selection: Binding(
                    get: { settings.shortcuts.modifier(for: action) },
                    set: { newModifier in
                        if settings.updateShortcut(newModifier, for: action) {
                            coordinator.onStateChange?()
                        }
                    }
                )
            ) {
                ForEach(ClickModifier.allCases) { mod in
                    Text(mod.displayName).tag(mod)
                }
            }
            .labelsHidden()
            .frame(maxWidth: 320)
        }
    }
}
