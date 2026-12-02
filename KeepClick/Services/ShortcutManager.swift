import AppKit
import Foundation

public enum ClickModifier: String, Codable, CaseIterable, Identifiable, Sendable {
    case none = "none"
    case command = "command"
    case shift = "shift"
    case option = "option"
    case commandShift = "command_shift"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .none:
            return "Без модификатора + ЛКМ"
        case .command:
            return "⌘ Command + ЛКМ"
        case .shift:
            return "⇧ Shift + ЛКМ"
        case .option:
            return "⌥ Option + ЛКМ"
        case .commandShift:
            return "⌘⇧ Command + Shift + ЛКМ"
        }
    }

    public var menuHint: String {
        switch self {
        case .none:
            return "ЛКМ"
        case .command:
            return "⌘ + ЛКМ"
        case .shift:
            return "⇧ + ЛКМ"
        case .option:
            return "⌥ + ЛКМ"
        case .commandShift:
            return "⌘⇧ + ЛКМ"
        }
    }

    public static func from(eventFlags: NSEvent.ModifierFlags) -> ClickModifier? {
        let relevant = eventFlags.intersection([.command, .shift, .option, .control])
        // Control + Left Click is macOS secondary click (context menu), not a capture shortcut
        if relevant.contains(.control) {
            return nil
        }
        if relevant == [.command, .shift] {
            return .commandShift
        }
        if relevant == [.command] {
            return .command
        }
        if relevant == [.shift] {
            return .shift
        }
        if relevant == [.option] {
            return .option
        }
        if relevant.isEmpty {
            return ClickModifier.none
        }
        return nil
    }
}

public enum CaptureAction: String, Codable, CaseIterable, Identifiable, Sendable {
    case toggleAudio = "toggle_audio"
    case takeScreenshot = "take_screenshot"
    case toggleVideo = "toggle_video"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .toggleAudio:
            return "Запись аудио"
        case .takeScreenshot:
            return "Скриншот"
        case .toggleVideo:
            return "Запись видео"
        }
    }
}

public struct ShortcutBindings: Codable, Equatable, Sendable {
    public var audioModifier: ClickModifier
    public var screenshotModifier: ClickModifier
    public var videoModifier: ClickModifier

    public static let defaults = ShortcutBindings(
        audioModifier: .none,
        screenshotModifier: .command,
        videoModifier: .shift
    )

    public init(
        audioModifier: ClickModifier = .none,
        screenshotModifier: ClickModifier = .command,
        videoModifier: ClickModifier = .shift
    ) {
        self.audioModifier = audioModifier
        self.screenshotModifier = screenshotModifier
        self.videoModifier = videoModifier
    }

    public func modifier(for action: CaptureAction) -> ClickModifier {
        switch action {
        case .toggleAudio: return audioModifier
        case .takeScreenshot: return screenshotModifier
        case .toggleVideo: return videoModifier
        }
    }

    public func setting(_ modifier: ClickModifier, for action: CaptureAction) -> ShortcutBindings {
        var copy = self
        switch action {
        case .toggleAudio: copy.audioModifier = modifier
        case .takeScreenshot: copy.screenshotModifier = modifier
        case .toggleVideo: copy.videoModifier = modifier
        }
        return copy
    }
}

public struct ShortcutConflict: Equatable, LocalizedError, Sendable {
    public let firstAction: CaptureAction
    public let secondAction: CaptureAction
    public let modifier: ClickModifier

    public var errorDescription: String? {
        "Конфликт сочетаний: «\(modifier.displayName)» нельзя назначить одновременно для «\(firstAction.displayName)» и «\(secondAction.displayName)»."
    }
}

public struct ShortcutManager: Sendable {
    public init() {}

    public func validate(_ bindings: ShortcutBindings) -> ShortcutConflict? {
        let pairs: [(CaptureAction, ClickModifier)] = [
            (.toggleAudio, bindings.audioModifier),
            (.takeScreenshot, bindings.screenshotModifier),
            (.toggleVideo, bindings.videoModifier)
        ]

        for i in 0..<pairs.count {
            for j in (i + 1)..<pairs.count where pairs[i].1 == pairs[j].1 {
                return ShortcutConflict(
                    firstAction: pairs[i].0,
                    secondAction: pairs[j].0,
                    modifier: pairs[i].1
                )
            }
        }
        return nil
    }

    public func action(for eventFlags: NSEvent.ModifierFlags, bindings: ShortcutBindings) -> CaptureAction? {
        guard let modifier = ClickModifier.from(eventFlags: eventFlags) else {
            return nil
        }
        return action(for: modifier, bindings: bindings)
    }

    public func action(for modifier: ClickModifier, bindings: ShortcutBindings) -> CaptureAction? {
        if bindings.audioModifier == modifier {
            return .toggleAudio
        }
        if bindings.screenshotModifier == modifier {
            return .takeScreenshot
        }
        if bindings.videoModifier == modifier {
            return .toggleVideo
        }
        return nil
    }
}
