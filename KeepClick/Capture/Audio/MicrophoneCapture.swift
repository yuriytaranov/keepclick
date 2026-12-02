import AVFoundation
import Foundation
import OSLog

/// Captures microphone audio via `AVAudioEngine`, normalizing mono/multi-channel hardware formats
/// to canonical 48 kHz Stereo Float32 and automatically recovering across device / AirPods changes.
public final class MicrophoneCapture: @unchecked Sendable {
    public typealias BufferHandler = @Sendable (AVAudioPCMBuffer) -> Void

    private let logger = Logger(subsystem: "com.keepclick.app", category: "MicrophoneCapture")
    private let lock = NSLock()
    private let targetFormat: AVAudioFormat

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var onBuffer: BufferHandler?
    private var isRunning = false

    public init(sampleRate: Double = 48_000) {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            fatalError("Failed to create target stereo format")
        }
        self.targetFormat = fmt
    }

    deinit {
        stop()
    }

    public func start(onBuffer: @escaping BufferHandler) throws {
        lock.lock()
        defer { lock.unlock() }

        if isRunning {
            teardownEngineUnlocked()
        }

        self.onBuffer = onBuffer
        try setupAndStartEngineUnlocked(onBuffer: onBuffer)
        isRunning = true
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        teardownEngineUnlocked()
        onBuffer = nil
        isRunning = false
    }

    private func setupAndStartEngineUnlocked(onBuffer: @escaping BufferHandler) throws {
        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode
        let hwFormat = inputNode.outputFormat(forBus: 0)

        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw CaptureError.audioDeviceUnavailable(reason: "Не найден активный микрофон")
        }

        // Convert to canonical sample rate with matching channel count, then fan out mono -> stereo if needed
        guard let intermediateFormat = AVAudioFormat(
            standardFormatWithSampleRate: targetFormat.sampleRate,
            channels: min(hwFormat.channelCount, 2)
        ), let converter = AVAudioConverter(from: hwFormat, to: intermediateFormat) else {
            throw CaptureError.audioDeviceUnavailable(reason: "Не удалось настроить конвертер формата микрофона")
        }

        let targetFmt = self.targetFormat
        do {
            try inputNode.__installTap(onBus: 0, bufferSize: 1024, format: hwFormat, error: ()) { pcmBuffer, _ in
            guard pcmBuffer.frameLength > 0 else { return }

            let ratio = intermediateFormat.sampleRate / hwFormat.sampleRate
            let outCapacity = AVAudioFrameCount(Double(pcmBuffer.frameLength) * ratio) + 32
            guard let resampled = AVAudioPCMBuffer(pcmFormat: intermediateFormat, frameCapacity: outCapacity) else {
                return
            }

            final class OnceBox: @unchecked Sendable { var consumed = false }
            let box = OnceBox()
            var convError: NSError?
            let status = converter.convert(to: resampled, error: &convError) { _, outStatus in
                if box.consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                box.consumed = true
                outStatus.pointee = .haveData
                return pcmBuffer
            }

            guard (status == .haveData || status == .inputRanDry),
                  resampled.frameLength > 0,
                  let srcChannels = resampled.floatChannelData else {
                return
            }

            if intermediateFormat.channelCount == 2 {
                onBuffer(resampled)
            } else {
                // Duplicate mono microphone cleanly to Left + Right stereo channels
                guard let stereoBuffer = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: resampled.frameLength),
                      let dstChannels = stereoBuffer.floatChannelData else {
                    return
                }
                stereoBuffer.frameLength = resampled.frameLength
                let bytes = Int(resampled.frameLength) * MemoryLayout<Float>.size
                memcpy(dstChannels[0], srcChannels[0], bytes)
                memcpy(dstChannels[1], srcChannels[0], bytes)
                onBuffer(stereoBuffer)
            }
        }
        } catch {
            throw CaptureError.audioDeviceUnavailable(reason: error.localizedDescription)
        }

        newEngine.prepare()
        do {
            try newEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw CaptureError.audioDeviceUnavailable(reason: error.localizedDescription)
        }

        self.engine = newEngine
        self.configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: newEngine,
            queue: nil
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }

        logger.info("Microphone capture started (hwSampleRate=\(hwFormat.sampleRate), channels=\(hwFormat.channelCount))")
    }

    private func teardownEngineUnlocked() {
        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
    }

    private func handleConfigurationChange() {
        // Brief delay allows Bluetooth / AirPods profile switch to settle before re-tapping inputNode
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            defer { self.lock.unlock() }
            guard self.isRunning, let handler = self.onBuffer else { return }
            self.logger.info("Audio input hardware changed; restarting microphone engine...")
            self.teardownEngineUnlocked()
            do {
                try self.setupAndStartEngineUnlocked(onBuffer: handler)
            } catch {
                self.logger.error("Microphone recovery failed after device switch: \(error.localizedDescription)")
            }
        }
    }
}
