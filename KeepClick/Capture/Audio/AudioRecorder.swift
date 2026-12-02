import AVFoundation
import CoreMedia
import Foundation
import OSLog

/// Streams mixed stereo audio directly to disk in either fragmented `.m4a` (AAC) or lossless `.wav` (16-bit PCM).
public final class AudioRecorder: @unchecked Sendable {
    private let logger = Logger(subsystem: "com.keepclick.app", category: "AudioRecorder")
    private let writerQueue = DispatchQueue(label: "com.keepclick.audio.writer", qos: .userInitiated)
    private let lock = NSLock()

    private var mixer: AudioMixer?
    private var micCapture: MicrophoneCapture?
    private var systemCapture: SystemAudioCapture?
    private var timer: DispatchSourceTimer?

    private var m4aWriter: FragmentedM4AWriter?
    private var wavWriter: StreamingWAVWriter?
    private var activeSettings: AudioSettings?
    private var isRecording = false

    public init() {}

    public func start(outputURL: URL, settings: AudioSettings) throws {
        lock.lock()
        defer { lock.unlock() }

        guard !isRecording else { return }

        let audioMixer = AudioMixer(sampleRate: settings.sampleRate)

        switch settings.format {
        case .m4a:
            let writer = try FragmentedM4AWriter(
                outputURL: outputURL,
                sampleRate: settings.sampleRate,
                channels: settings.channels,
                bitrate: settings.bitrate.bitsPerSecond
            )
            self.m4aWriter = writer
            self.wavWriter = nil
        case .wav:
            let writer = try StreamingWAVWriter(
                outputURL: outputURL,
                sampleRate: Int(settings.sampleRate),
                channels: settings.channels
            )
            self.wavWriter = writer
            self.m4aWriter = nil
        }

        do {
            if settings.source.requiresMicrophone {
                let mic = MicrophoneCapture(sampleRate: settings.sampleRate)
                try mic.start { buffer in
                    audioMixer.pushMicrophone(buffer: buffer)
                }
                self.micCapture = mic
            }

            if settings.source.requiresSystemAudio {
                let sys = SystemAudioCapture(sampleRate: settings.sampleRate)
                let bundleFilter = settings.source == .application ? settings.targetAppBundleID : nil
                try sys.start(targetAppBundleID: bundleFilter) { buffer in
                    audioMixer.pushSystemAudio(buffer: buffer)
                }
                self.systemCapture = sys
            }
        } catch {
            micCapture?.stop()
            systemCapture?.stop()
            micCapture = nil
            systemCapture = nil
            m4aWriter?.cancel()
            wavWriter?.close()
            m4aWriter = nil
            wavWriter = nil
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }

        self.mixer = audioMixer
        self.activeSettings = settings
        self.isRecording = true

        // Drain 20ms chunks (960 frames @ 48 kHz) monotonically onto disk
        let framesPerTick = AVAudioFrameCount(settings.sampleRate * 0.02)
        let includeMic = settings.source.requiresMicrophone
        let includeSys = settings.source.requiresSystemAudio

        let dispatchTimer = DispatchSource.makeTimerSource(flags: .strict, queue: writerQueue)
        dispatchTimer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(2))
        dispatchTimer.setEventHandler { [weak self] in
            self?.drainMixedFrames(
                frameCount: framesPerTick,
                includeMic: includeMic,
                includeSys: includeSys
            )
        }
        dispatchTimer.resume()
        self.timer = dispatchTimer

        logger.info("AudioRecorder started -> \(outputURL.lastPathComponent) (\(settings.format.rawValue))")
    }

    public func stop() async throws {
        let (capturedMic, capturedSys, capturedTimer, capturedM4A, capturedWAV) = takeActiveComponents()

        capturedMic?.stop()
        capturedSys?.stop()

        if let capturedTimer {
            capturedTimer.cancel()
        }

        // Flush any remaining queued ticks on writerQueue before closing container
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async {
                continuation.resume()
            }
        }

        if let capturedM4A {
            try await capturedM4A.finish()
        }
        if let capturedWAV {
            capturedWAV.close()
        }

        logger.info("AudioRecorder stopped and finalized")
    }

    private func takeActiveComponents() -> (
        MicrophoneCapture?,
        SystemAudioCapture?,
        DispatchSourceTimer?,
        FragmentedM4AWriter?,
        StreamingWAVWriter?
    ) {
        lock.lock()
        defer { lock.unlock() }
        isRecording = false
        let result = (micCapture, systemCapture, timer, m4aWriter, wavWriter)
        micCapture = nil
        systemCapture = nil
        timer = nil
        m4aWriter = nil
        wavWriter = nil
        mixer = nil
        activeSettings = nil
        return result
    }

    private func drainMixedFrames(frameCount: AVAudioFrameCount, includeMic: Bool, includeSys: Bool) {
        lock.lock()
        guard isRecording,
              let mixer,
              let pcmBuffer = mixer.renderMixedBuffer(
                  frameCount: frameCount,
                  includeMicrophone: includeMic,
                  includeSystemAudio: includeSys
              ) else {
            lock.unlock()
            return
        }
        let currentM4A = m4aWriter
        let currentWAV = wavWriter
        lock.unlock()

        currentM4A?.append(pcmBuffer: pcmBuffer)
        currentWAV?.append(pcmBuffer: pcmBuffer)
    }
}

// MARK: - Crash-Resilient Fragmented M4A Writer

public final class FragmentedM4AWriter: @unchecked Sendable {
    private let assetWriter: AVAssetWriter
    private let sampleReceiver: AVAssetWriterInput.SampleBufferReceiver
    private var currentSampleOffset: Int64 = 0
    private let sampleRate: Double

    public init(outputURL: URL, sampleRate: Double = 48_000, channels: Int = 2, bitrate: Int = 128_000) throws {
        self.sampleRate = sampleRate
        do {
            self.assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .m4a)
        } catch {
            throw CaptureError.writerInitializationFailed(reason: error.localizedDescription)
        }

        // Write fragmented MP4/M4A movie fragments so partial files remain playable after unexpected termination
        assetWriter.movieFragmentInterval = CMTime(seconds: 5.0, preferredTimescale: CMTimeScale(sampleRate))
        assetWriter.initialMovieFragmentInterval = CMTime(seconds: 1.0, preferredTimescale: CMTimeScale(sampleRate))

        var channelLayout = AudioChannelLayout()
        channelLayout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        let layoutData = Data(bytes: &channelLayout, count: MemoryLayout<AudioChannelLayout>.size)

        let compressionSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVEncoderBitRateKey: bitrate,
            AVChannelLayoutKey: layoutData
        ]

        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: compressionSettings)
        guard assetWriter.canAdd(input) else {
            throw CaptureError.writerInitializationFailed(reason: "AVAssetWriter не поддерживает заданные настройки AAC")
        }
        self.sampleReceiver = assetWriter.inputReceiver(for: input)

        do {
            try assetWriter.start()
        } catch {
            throw CaptureError.writerInitializationFailed(reason: error.localizedDescription)
        }
        assetWriter.startSession(atSourceTime: .zero)
    }

    public func append(pcmBuffer: AVAudioPCMBuffer) {
        guard assetWriter.status == .writing, let ch = pcmBuffer.floatChannelData else { return }
        let frameCount = Int(pcmBuffer.frameLength)
        guard frameCount > 0 else { return }

        let left = Array(UnsafeBufferPointer(start: ch[0], count: frameCount))
        let right = Array(UnsafeBufferPointer(
            start: pcmBuffer.format.channelCount > 1 ? ch[1] : ch[0],
            count: frameCount
        ))
        let presentationTime = CMTime(value: currentSampleOffset, timescale: CMTimeScale(sampleRate))
        guard let readyBuffer = Self.makeReadySampleBuffer(
            sampleRate: sampleRate,
            left: left,
            right: right,
            presentationTime: presentationTime
        ) else {
            return
        }
        if (try? sampleReceiver.appendImmediately(readyBuffer)) == true {
            currentSampleOffset += Int64(frameCount)
        }
    }

    public func finish() async throws {
        guard assetWriter.status == .writing else {
            if let error = assetWriter.error {
                throw CaptureError.finalizationFailed(reason: error.localizedDescription)
            }
            return
        }
        sampleReceiver.finish()
        await assetWriter.finishWriting()
        if assetWriter.status == .failed {
            let reason = assetWriter.error?.localizedDescription ?? "Ошибка закрытия M4A контейнера"
            throw CaptureError.finalizationFailed(reason: reason)
        }
    }

    public func cancel() {
        assetWriter.cancelWriting()
    }

    private static func makeReadySampleBuffer(
        sampleRate: Double,
        left: [Float],
        right: [Float],
        presentationTime: CMTime
    ) -> sending CMReadySampleBuffer<CMSampleBuffer.DynamicContent>? {
        let count = min(left.count, right.count)
        guard count > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2),
              let localPCM = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
              let dst = localPCM.floatChannelData else {
            return nil
        }
        localPCM.frameLength = AVAudioFrameCount(count)
        left.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                memcpy(dst[0], base, count * MemoryLayout<Float>.size)
            }
        }
        right.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                memcpy(dst[1], base, count * MemoryLayout<Float>.size)
            }
        }

        let frameCount = CMItemCount(count)
        var asbd = format.streamDescription.pointee
        var formatDesc: CMAudioFormatDescription?
        let fmtStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
        guard fmtStatus == noErr, let formatDesc else { return nil }

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDesc,
            sampleCount: frameCount,
            presentationTimeStamp: presentationTime,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else { return nil }

        let setStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: localPCM.audioBufferList
        )
        guard setStatus == noErr else { return nil }
        return CMReadySampleBuffer<CMSampleBuffer.DynamicContent>(unsafeBuffer: sampleBuffer)
    }
}

// MARK: - Streaming Lossless 16-bit PCM WAV Writer

public final class StreamingWAVWriter: @unchecked Sendable {
    private let fileHandle: FileHandle
    private let sampleRate: UInt32
    private let channels: UInt16
    private var dataBytesWritten: UInt64 = 0
    private var chunksSinceHeaderFlush: Int = 0
    private var isClosed = false

    public init(outputURL: URL, sampleRate: Int = 48_000, channels: Int = 2) throws {
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        do {
            self.fileHandle = try FileHandle(forWritingTo: outputURL)
        } catch {
            throw CaptureError.writerInitializationFailed(reason: error.localizedDescription)
        }
        self.sampleRate = UInt32(sampleRate)
        self.channels = UInt16(channels)
        writeWAVHeader(dataSize: 0)
    }

    public func append(pcmBuffer: AVAudioPCMBuffer) {
        guard !isClosed, let chData = pcmBuffer.floatChannelData else { return }
        let frames = Int(pcmBuffer.frameLength)
        guard frames > 0 else { return }

        let left = chData[0]
        let right = pcmBuffer.format.channelCount > 1 ? chData[1] : chData[0]

        var interleaved = [Int16](repeating: 0, count: frames * Int(channels))
        for i in 0..<frames {
            let clampedL = max(-1.0, min(1.0, left[i]))
            let clampedR = max(-1.0, min(1.0, right[i]))
            interleaved[i * 2] = Int16(clampedL * Float(Int16.max)).littleEndian
            if channels > 1 {
                interleaved[i * 2 + 1] = Int16(clampedR * Float(Int16.max)).littleEndian
            }
        }

        let byteCount = interleaved.count * MemoryLayout<Int16>.size
        interleaved.withUnsafeBytes { rawPtr in
            try? fileHandle.write(contentsOf: Data(rawPtr))
        }
        dataBytesWritten += UInt64(byteCount)
        chunksSinceHeaderFlush += 1

        // Flush RIFF sizes periodically (~every 2 seconds) for crash resilience
        if chunksSinceHeaderFlush >= 100 {
            chunksSinceHeaderFlush = 0
            flushHeaderSizes()
        }
    }

    public func close() {
        guard !isClosed else { return }
        isClosed = true
        flushHeaderSizes()
        try? fileHandle.synchronize()
        try? fileHandle.close()
    }

    private func writeWAVHeader(dataSize: UInt32) {
        let bitsPerSample: UInt16 = 16
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let byteRate: UInt32 = sampleRate * UInt32(blockAlign)
        let riffSize: UInt32 = 36 &+ dataSize

        var header = Data(capacity: 44)
        header.append(contentsOf: Array("RIFF".utf8))
        header.append(uint32LE: riffSize)
        header.append(contentsOf: Array("WAVE".utf8))
        header.append(contentsOf: Array("fmt ".utf8))
        header.append(uint32LE: 16)            // PCM fmt chunk size
        header.append(uint16LE: 1)             // AudioFormat = 1 (Linear PCM)
        header.append(uint16LE: channels)
        header.append(uint32LE: sampleRate)
        header.append(uint32LE: byteRate)
        header.append(uint16LE: blockAlign)
        header.append(uint16LE: bitsPerSample)
        header.append(contentsOf: Array("data".utf8))
        header.append(uint32LE: dataSize)

        try? fileHandle.seek(toOffset: 0)
        try? fileHandle.write(contentsOf: header)
    }

    private func flushHeaderSizes() {
        let clampedData = UInt32(min(dataBytesWritten, UInt64(UInt32.max - 36)))
        var riffSize = (UInt32(36) &+ clampedData).littleEndian
        var dataSize = clampedData.littleEndian

        try? fileHandle.seek(toOffset: 4)
        try? fileHandle.write(contentsOf: Data(bytes: &riffSize, count: 4))
        try? fileHandle.seek(toOffset: 40)
        try? fileHandle.write(contentsOf: Data(bytes: &dataSize, count: 4))
        _ = try? fileHandle.seekToEnd()
    }
}

private extension Data {
    mutating func append(uint16LE value: UInt16) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func append(uint32LE value: UInt32) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
