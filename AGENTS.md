# AGENTS.md — KeepClick

## Обзор архитектуры

KeepClick — нативное приложение для macOS 27+ на Swift 6 без сторонних зависимостей:

- `KeepClick/App/` — точка входа (`KeepClickApp`, `AppDelegate`), режим `LSUIElement` (`.accessory`) и корректное завершение активных записей при выходе.
- `KeepClick/Core/` — `CaptureCoordinator`, независимые конечные автоматы `CaptureStateMachine` для аудио и видео, типизированные ошибки `CaptureError`.
- `KeepClick/Capture/Audio/` — `SystemAudioCapture` (`Core Audio Taps` / `CATapDescription`), `MicrophoneCapture` (`AVAudioEngine`), потокобезопасный `AudioMixer` (48 кГц Stereo + soft limiter) и `AudioRecorder` (фрагментированный `M4A` AAC и потоковый `WAV`).
- `KeepClick/Capture/Video/` — `VideoRecorder` на базе `ScreenCaptureKit` (`SCStream` + `SCRecordingOutput`).
- `KeepClick/Capture/Screenshot/` — `ScreenshotService` (`SCScreenshotManager` + интерактивный выбор области + `ImageIO`).
- `KeepClick/Services/` — `StorageManager`, `ShortcutManager`, `PermissionManager`, `LoginItemManager`, `NotificationManager`, `RecoveryManager`.
- `KeepClick/Settings/` — модели настроек и `@Observable` хранилище `AppSettings`.
- `KeepClick/UI/` — `MenuBarController` (`AppKit` / `NSStatusItem`) и вкладки настроек `SettingsView` (`SwiftUI`).

## Команды разработки

- Тесты: `swift test` (или `make test`)
- Сборка `.app` и `.dmg`: `./Scripts/build-app.sh release` (или `make app`)
