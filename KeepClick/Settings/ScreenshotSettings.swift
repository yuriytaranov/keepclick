import Foundation
import UniformTypeIdentifiers

public enum ScreenshotFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case png = "png"
    case jpeg = "jpg"
    case heic = "heic"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .png:
            return "PNG"
        case .jpeg:
            return "JPEG"
        case .heic:
            return "HEIC"
        }
    }

    public var fileExtension: String { rawValue }

    public var utType: UTType {
        switch self {
        case .png:
            return .png
        case .jpeg:
            return .jpeg
        case .heic:
            return .heic
        }
    }
}

public enum ScreenshotArea: String, Codable, CaseIterable, Identifiable, Sendable {
    case cursorDisplay = "cursor_display"
    case mainDisplay = "main_display"
    case selectedRegion = "selected_region"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cursorDisplay:
            return "Монитор с курсором"
        case .mainDisplay:
            return "Основной монитор"
        case .selectedRegion:
            return "Выбранная область"
        }
    }
}

public struct ScreenshotSettings: Codable, Equatable, Sendable {
    public var format: ScreenshotFormat
    public var area: ScreenshotArea
    public var copyToClipboard: Bool
    public var showsCursor: Bool

    public init(
        format: ScreenshotFormat = .png,
        area: ScreenshotArea = .cursorDisplay,
        copyToClipboard: Bool = false,
        showsCursor: Bool = false
    ) {
        self.format = format
        self.area = area
        self.copyToClipboard = copyToClipboard
        self.showsCursor = showsCursor
    }
}
