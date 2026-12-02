import Foundation
import Observation

public struct CaptureConfigurationSnapshot: Sendable {
    public let rootDirectory: URL
    public let useSubdirectories: Bool
    public let notifyOnSave: Bool
    public let audio: AudioSettings
    public let video: VideoSettings
    public let screenshot: ScreenshotSettings

    public init(
        rootDirectory: URL,
        useSubdirectories: Bool,
        notifyOnSave: Bool,
        audio: AudioSettings,
        video: VideoSettings,
        screenshot: ScreenshotSettings
    ) {
        self.rootDirectory = rootDirectory
        self.useSubdirectories = useSubdirectories
        self.notifyOnSave = notifyOnSave
        self.audio = audio
        self.video = video
        self.screenshot = screenshot
    }
}

@MainActor
@Observable
public final class AppSettings {
    private enum Keys {
        static let launchAtLogin = "general.launchAtLogin"
        static let notifyOnSave = "general.notifyOnSave"
        static let showTimerInMenuBar = "general.showTimerInMenuBar"
        static let audioSettings = "capture.audioSettings"
        static let videoSettings = "capture.videoSettings"
        static let screenshotSettings = "capture.screenshotSettings"
        static let shortcutBindings = "shortcuts.bindings"
        static let storagePath = "storage.rootPath"
        static let storageBookmark = "storage.rootBookmark"
        static let useSubdirectories = "storage.useSubdirectories"
    }

    private let defaults: UserDefaults
    private let loginItemManager: LoginItemManager
    private let storageManager: StorageManager
    public let shortcutManager: ShortcutManager

    public var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
            _ = loginItemManager.setEnabled(launchAtLogin)
        }
    }

    public var notifyOnSave: Bool {
        didSet {
            defaults.set(notifyOnSave, forKey: Keys.notifyOnSave)
        }
    }

    public var showTimerInMenuBar: Bool {
        didSet {
            defaults.set(showTimerInMenuBar, forKey: Keys.showTimerInMenuBar)
        }
    }

    public var audio: AudioSettings {
        didSet {
            saveCodable(audio, forKey: Keys.audioSettings)
        }
    }

    public var video: VideoSettings {
        didSet {
            saveCodable(video, forKey: Keys.videoSettings)
        }
    }

    public var screenshot: ScreenshotSettings {
        didSet {
            saveCodable(screenshot, forKey: Keys.screenshotSettings)
        }
    }

    public private(set) var shortcuts: ShortcutBindings {
        didSet {
            saveCodable(shortcuts, forKey: Keys.shortcutBindings)
        }
    }

    public var shortcutConflict: ShortcutConflict?

    /// Transient UI state for Settings window
    public var selectedSettingsTab: String = "general"
    public var runningAudioApps: [(bundleID: String, name: String)] = []

    public private(set) var storageRootURL: URL

    public var useSubdirectories: Bool {
        didSet {
            defaults.set(useSubdirectories, forKey: Keys.useSubdirectories)
        }
    }

    public init(
        defaults: UserDefaults = .standard,
        loginItemManager: LoginItemManager = LoginItemManager(),
        storageManager: StorageManager = StorageManager(),
        shortcutManager: ShortcutManager = ShortcutManager()
    ) {
        self.defaults = defaults
        self.loginItemManager = loginItemManager
        self.storageManager = storageManager
        self.shortcutManager = shortcutManager

        let savedLaunch = defaults.object(forKey: Keys.launchAtLogin) as? Bool ?? false
        self.launchAtLogin = Bundle.main.bundleURL.pathExtension == "app" ? loginItemManager.isEnabled : savedLaunch
        self.notifyOnSave = defaults.object(forKey: Keys.notifyOnSave) as? Bool ?? true
        self.showTimerInMenuBar = defaults.object(forKey: Keys.showTimerInMenuBar) as? Bool ?? false

        self.audio = Self.loadCodable(AudioSettings.self, from: defaults, forKey: Keys.audioSettings) ?? AudioSettings()
        self.video = Self.loadCodable(VideoSettings.self, from: defaults, forKey: Keys.videoSettings) ?? VideoSettings()
        self.screenshot = Self.loadCodable(ScreenshotSettings.self, from: defaults, forKey: Keys.screenshotSettings) ?? ScreenshotSettings()

        let loadedShortcuts = Self.loadCodable(ShortcutBindings.self, from: defaults, forKey: Keys.shortcutBindings) ?? .defaults
        if shortcutManager.validate(loadedShortcuts) == nil {
            self.shortcuts = loadedShortcuts
        } else {
            self.shortcuts = .defaults
        }

        self.useSubdirectories = defaults.object(forKey: Keys.useSubdirectories) as? Bool ?? true

        if let bookmarkData = defaults.data(forKey: Keys.storageBookmark),
           let resolved = storageManager.resolveBookmark(bookmarkData) {
            self.storageRootURL = resolved.url
            if resolved.isStale, let refreshed = storageManager.createSecurityScopedBookmark(for: resolved.url) {
                defaults.set(refreshed, forKey: Keys.storageBookmark)
            }
        } else if let savedPath = defaults.string(forKey: Keys.storagePath), !savedPath.isEmpty {
            let expanded = (savedPath as NSString).expandingTildeInPath
            self.storageRootURL = URL(fileURLWithPath: expanded, isDirectory: true)
        } else {
            self.storageRootURL = StorageManager.defaultRootDirectory
        }
    }

    public var displayStoragePath: String {
        let home = NSHomeDirectory()
        let path = storageRootURL.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }

    public func updateStorageDirectory(_ url: URL) {
        storageRootURL = url
        defaults.set(url.path, forKey: Keys.storagePath)
        storageManager.beginAccessingSecurityScopedDirectory(url)
        if let bookmark = storageManager.createSecurityScopedBookmark(for: url) {
            defaults.set(bookmark, forKey: Keys.storageBookmark)
        }
    }

    @discardableResult
    public func updateShortcut(_ modifier: ClickModifier, for action: CaptureAction) -> Bool {
        let candidate = shortcuts.setting(modifier, for: action)
        if let conflict = shortcutManager.validate(candidate) {
            shortcutConflict = conflict
            return false
        }
        shortcutConflict = nil
        shortcuts = candidate
        return true
    }

    public func resetShortcutsToDefaults() {
        shortcutConflict = nil
        shortcuts = .defaults
    }

    public func snapshot() -> CaptureConfigurationSnapshot {
        CaptureConfigurationSnapshot(
            rootDirectory: storageRootURL,
            useSubdirectories: useSubdirectories,
            notifyOnSave: notifyOnSave,
            audio: audio,
            video: video,
            screenshot: screenshot
        )
    }

    private func saveCodable<T: Encodable>(_ value: T, forKey key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func loadCodable<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, forKey key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
