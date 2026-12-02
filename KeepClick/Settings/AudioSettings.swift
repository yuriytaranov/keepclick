import Foundation

public enum AudioSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case microphoneAndSystem = "mic_and_system"
    case microphone = "microphone"
    case systemAudio = "system_audio"
    case application = "application"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .microphoneAndSystem:
            return "Микрофон + система"
        case .microphone:
            return "Микрофон"
        case .systemAudio:
            return "Системный звук"
        case .application:
            return "Выбранное приложение"
        }
    }

    public var requiresMicrophone: Bool {
        switch self {
        case .microphoneAndSystem, .microphone:
            return true
        case .systemAudio, .application:
            return false
        }
    }

    public var requiresSystemAudio: Bool {
        switch self {
        case .microphoneAndSystem, .systemAudio, .application:
            return true
        case .microphone:
            return false
        }
    }
}

public enum AudioFileFormat: String, Codable, CaseIterable, Identifiable, Sendable {
    case m4a = "m4a"
    case wav = "wav"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .m4a:
            return "M4A (AAC)"
        case .wav:
            return "WAV"
        }
    }

    public var fileExtension: String { rawValue }
}

public enum AACBitrate: Int, Codable, CaseIterable, Identifiable, Sendable {
    case kbps64 = 64
    case kbps128 = 128
    case kbps192 = 192
    case kbps256 = 256

    public var id: Int { rawValue }

    public var displayName: String {
        "\(rawValue) Кбит/с"
    }

    public var bitsPerSecond: Int {
        rawValue * 1_000
    }
}

public struct AudioSettings: Codable, Equatable, Sendable {
    public var source: AudioSource
    public var format: AudioFileFormat
    public var bitrate: AACBitrate
    public var sampleRate: Double
    public var channels: Int
    public var targetAppBundleID: String?
    public var targetAppName: String?

    public init(
        source: AudioSource = .microphoneAndSystem,
        format: AudioFileFormat = .m4a,
        bitrate: AACBitrate = .kbps128,
        sampleRate: Double = 48_000,
        channels: Int = 2,
        targetAppBundleID: String? = nil,
        targetAppName: String? = nil
    ) {
        self.source = source
        self.format = format
        self.bitrate = bitrate
        self.sampleRate = sampleRate
        self.channels = channels
        self.targetAppBundleID = targetAppBundleID
        self.targetAppName = targetAppName
    }

    /// Approximate size in megabytes (MB) for 1 hour of recording.
    public var estimatedHourlySizeMB: Int {
        switch format {
        case .m4a:
            // bits/sec * 3600 / 8 / 1_000_000 (+ ~1% container overhead)
            let bytesPerHour = Double(bitrate.bitsPerSecond) * 3600.0 / 8.0 * 1.01
            return Int((bytesPerHour / 1_000_000.0).rounded())
        case .wav:
            // 16-bit PCM: sampleRate * channels * 2 bytes * 3600
            let bytesPerHour = sampleRate * Double(channels) * 2.0 * 3600.0
            return Int((bytesPerHour / 1_000_000.0).rounded())
        }
    }
}
