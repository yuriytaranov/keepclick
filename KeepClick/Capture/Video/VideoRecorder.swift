import AppKit
import AVFoundation
import CoreMedia
import Foundation
import OSLog
import ScreenCaptureKit

/// Records screen video (H.264 / HEVC hardware-encoded `.mp4`) via `ScreenCaptureKit` (`SCStream` + `SCRecordingOutput`).
/// Operates completely independently from `AudioRecorder`.
public final class VideoRecorder: NSObject, @unchecked Sendable {
    public typealias StreamErrorHandler = @Sendable (CaptureError) -> Void

    private let logger = Logger(subsystem: "com.keepclick.app", category: "VideoRecorder")
    private let lock = NSLock()

    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var stopContinuation: CheckedContinuation<Void, Error>?
    private var onUnexpectedStop: StreamErrorHandler?
    private var isStoppingIntentionally = false

    public override init() {
        super.init()
    }

    public func start(
        outputURL: URL,
        settings: VideoSettings,
        onUnexpectedStop: @escaping StreamErrorHandler
    ) async throws {
        let displayTarget = await MainActor.run { () -> (displayID: CGDirectDisplayID, scale: CGFloat)? in
            let mouseLoc = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            guard let screen,
                  let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
                return nil
            }
            return (id, screen.backingScaleFactor)
        }

        guard let displayTarget else {
            throw CaptureError.displayNotFound
        }

        let shareable = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = shareable.displays.first(where: { $0.displayID == displayTarget.displayID })
            ?? shareable.displays.first else {
            throw CaptureError.displayNotFound
        }

        let filter = SCContentFilter(display: scDisplay, excludingWindows: [])
        let scale = max(1.0, CGFloat(filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : displayTarget.scale))

        // Hardware H.264 / HEVC encoders require even pixel dimensions
        let pixelWidth = max(2, Int(CGFloat(scDisplay.width) * scale) & ~1)
        let pixelHeight = max(2, Int(CGFloat(scDisplay.height) * scale) & ~1)

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = pixelWidth
        streamConfig.height = pixelHeight
        streamConfig.captureResolution = .best
        streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.frameRate.rawValue))
        streamConfig.showsCursor = settings.showsCursor
        streamConfig.capturesAudio = settings.capturesSystemAudio
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.sampleRate = 48_000
        streamConfig.channelCount = 2
        streamConfig.captureMicrophone = settings.capturesMicrophone
        if settings.capturesMicrophone, let defaultMic = AVCaptureDevice.default(for: .audio) {
            streamConfig.microphoneCaptureDeviceID = defaultMic.uniqueID
        }

        let recordingConfig = SCRecordingOutputConfiguration()
        recordingConfig.outputURL = outputURL
        recordingConfig.outputFileType = .mp4
        if recordingConfig.availableVideoCodecTypes.contains(settings.codec.avCodecType) {
            recordingConfig.videoCodecType = settings.codec.avCodecType
        } else {
            recordingConfig.videoCodecType = .h264
        }
        recordingConfig.mixesAudioWithMicrophone = true

        let scStream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
        let recOutput = SCRecordingOutput(configuration: recordingConfig, delegate: self)

        do {
            try scStream.addRecordingOutput(recOutput)
        } catch {
            throw CaptureError.writerInitializationFailed(reason: error.localizedDescription)
        }

        lock.withLock {
            self.stream = scStream
            self.recordingOutput = recOutput
            self.onUnexpectedStop = onUnexpectedStop
            self.isStoppingIntentionally = false
        }

        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    self.startContinuation = continuation
                }

                scStream.startCapture { [weak self] error in
                    guard let self else { return }
                    if let error {
                        self.resumeStartContinuation(with: .failure(CaptureError.streamFailed(reason: error.localizedDescription)))
                    }
                }
            }
            logger.info("VideoRecorder started -> \(outputURL.lastPathComponent) (\(pixelWidth)x\(pixelHeight) @ \(settings.frameRate.rawValue)fps, \(settings.codec.rawValue))")
        } catch {
            lock.withLock {
                self.stream = nil
                self.recordingOutput = nil
                self.onUnexpectedStop = nil
            }
            try? await scStream.stopCapture()
            throw error
        }
    }

    public func stop() async throws {
        let (activeStream, _) = prepareForIntentionalStop()
        guard let activeStream else { return }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            lock.withLock {
                self.stopContinuation = continuation
            }

            // Calling stopCapture without removing recordingOutput first lets ScreenCaptureKit
            // cleanly flush and finalize the MP4 trailer before firing recordingOutputDidFinishRecording.
            activeStream.stopCapture { [weak self] error in
                guard let self else { return }
                if let error {
                    self.logger.warning("stopCapture warning: \(error.localizedDescription)")
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak self] in
                    self?.resumeStopContinuation(with: .success(()))
                }
            }
        }

        logger.info("VideoRecorder stopped and MP4 finalized")
    }

    private func prepareForIntentionalStop() -> (SCStream?, SCRecordingOutput?) {
        lock.lock()
        defer { lock.unlock() }
        isStoppingIntentionally = true
        let s = stream
        let o = recordingOutput
        stream = nil
        recordingOutput = nil
        onUnexpectedStop = nil
        return (s, o)
    }

    private func resumeStartContinuation(with result: Result<Void, Error>) {
        lock.lock()
        let cont = startContinuation
        startContinuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }

    private func resumeStopContinuation(with result: Result<Void, Error>) {
        lock.lock()
        let cont = stopContinuation
        stopContinuation = nil
        lock.unlock()
        cont?.resume(with: result)
    }
}

extension VideoRecorder: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        logger.error("SCStream stopped with error: \(error.localizedDescription)")
        let captureError = CaptureError.streamFailed(reason: error.localizedDescription)
        resumeStartContinuation(with: .failure(captureError))

        lock.lock()
        let intentional = isStoppingIntentionally
        let callback = onUnexpectedStop
        self.stream = nil
        self.recordingOutput = nil
        self.onUnexpectedStop = nil
        lock.unlock()

        if intentional {
            resumeStopContinuation(with: .success(()))
        } else {
            callback?(captureError)
        }
    }
}

extension VideoRecorder: SCRecordingOutputDelegate {
    public func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        resumeStartContinuation(with: .success(()))
    }

    public func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        logger.error("SCRecordingOutput failed: \(error.localizedDescription)")
        let captureError = CaptureError.finalizationFailed(reason: error.localizedDescription)
        resumeStartContinuation(with: .failure(captureError))

        lock.lock()
        let intentional = isStoppingIntentionally
        let callback = onUnexpectedStop
        lock.unlock()

        if intentional {
            resumeStopContinuation(with: .failure(captureError))
        } else {
            callback?(captureError)
        }
    }

    public func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        resumeStopContinuation(with: .success(()))
    }
}
