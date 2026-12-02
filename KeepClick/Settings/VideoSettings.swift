import AVFoundation
import Foundation

public enum VideoCodecOption: String, Codable, CaseIterable, Identifiable, Sendable {
    case h264 = "h264"
    case hevc = "hevc"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .h264:
            return "H.264"
        case .hevc:
            return "HEVC (H.265)"
        }
    }

    public var avCodecType: AVVideoCodecType {
        switch self {
        case .h264:
            return .h264
        case .hevc:
            return .hevc
        }
    }
}

public enum VideoFrameRate: Int, Codable, CaseIterable, Identifiable, Sendable {
    case fps15 = 15
    case fps30 = 30
    case fps60 = 60

    public var id: Int { rawValue }

    public var displayName: String {
        "\(rawValue) FPS"
    }
}

public struct VideoSettings: Codable, Equatable, Sendable {
    public var codec: VideoCodecOption
    public var frameRate: VideoFrameRate
    public var capturesSystemAudio: Bool
    public var capturesMicrophone: Bool
    public var showsCursor: Bool

    public init(
        codec: VideoCodecOption = .h264,
        frameRate: VideoFrameRate = .fps30,
        capturesSystemAudio: Bool = true,
        capturesMicrophone: Bool = false,
        showsCursor: Bool = true
    ) {
        self.codec = codec
        self.frameRate = frameRate
        self.capturesSystemAudio = capturesSystemAudio
        self.capturesMicrophone = capturesMicrophone
        self.showsCursor = showsCursor
    }

    public var fileExtension: String { "mp4" }
}
