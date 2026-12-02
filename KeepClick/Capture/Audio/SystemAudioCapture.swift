import AVFoundation
import CoreAudio
import Foundation
import OSLog

/// Captures system audio (or a specific app's audio) natively via macOS Core Audio Process Taps (`CATapDescription`).
public final class SystemAudioCapture: @unchecked Sendable {
    public typealias BufferHandler = @Sendable (AVAudioPCMBuffer) -> Void

    private let logger = Logger(subsystem: "com.keepclick.app", category: "SystemAudioCapture")
    private let lock = NSLock()
    private let targetFormat: AVAudioFormat
    private let listenerQueue = DispatchQueue(label: "com.keepclick.audio.systemtap.listener")

    private var processTap: AudioHardwareTap?
    private var aggregateDevice: AudioHardwareAggregateDevice?
    private var ioProcID: AudioDeviceIOProcID?
    private var converter: AVAudioConverter?
    private var isRunning = false
    private var currentBundleIDFilter: String?
    private var onBuffer: BufferHandler?
    private var outputDeviceListenerBlock: AudioObjectPropertyListenerBlock?

    public init(sampleRate: Double = 48_000) {
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            fatalError("Failed to create target stereo format")
        }
        self.targetFormat = fmt
    }

    deinit {
        stop()
    }

    public func start(targetAppBundleID: String? = nil, onBuffer: @escaping BufferHandler) throws {
        lock.lock()
        defer { lock.unlock() }

        if isRunning {
            teardownTapPipelineUnlocked()
        }

        self.currentBundleIDFilter = targetAppBundleID
        self.onBuffer = onBuffer

        try setupTapPipelineUnlocked(targetAppBundleID: targetAppBundleID, onBuffer: onBuffer)
        installOutputDeviceChangeListenerUnlocked()
        isRunning = true
    }

    public func stop() {
        lock.lock()
        defer { lock.unlock() }
        removeOutputDeviceChangeListenerUnlocked()
        teardownTapPipelineUnlocked()
        onBuffer = nil
        isRunning = false
    }

    private func setupTapPipelineUnlocked(targetAppBundleID: String?, onBuffer: @escaping BufferHandler) throws {
        let system = AudioHardwareSystem.shared

        // Exclude our own process from global system audio capture
        var excludedProcessIDs: [AudioObjectID] = []
        if let ownProcess = try? system.process(for: ProcessInfo.processInfo.processIdentifier) {
            excludedProcessIDs.append(ownProcess.id)
        }

        let tapDescription: CATapDescription
        if let bundleID = targetAppBundleID, !bundleID.isEmpty {
            tapDescription = CATapDescription(stereoMixdownOfProcesses: [])
            tapDescription.bundleIDs = [bundleID]
            tapDescription.isExclusive = false
            tapDescription.isProcessRestoreEnabled = true
        } else {
            tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcessIDs)
        }

        let tapUUID = UUID()
        tapDescription.uuid = tapUUID
        tapDescription.name = "KeepClick System Audio Tap"
        tapDescription.isPrivate = true
        tapDescription.muteBehavior = .unmuted

        let tap: AudioHardwareTap
        do {
            guard let createdTap = try system.makeProcessTap(description: tapDescription) else {
                throw CaptureError.systemAudioTapFailed(status: -1, detail: "makeProcessTap вернул nil")
            }
            tap = createdTap
        } catch let error as AudioHardwareError {
            throw CaptureError.systemAudioTapFailed(
                status: error.error,
                detail: "Проверьте разрешение на запись системного звука (\(error.localizedDescription))"
            )
        } catch let error as CaptureError {
            throw error
        } catch {
            throw CaptureError.systemAudioTapFailed(status: -1, detail: error.localizedDescription)
        }

        var tapASBD: AudioStreamBasicDescription
        do {
            tapASBD = try tap.format
        } catch {
            try? system.destroyProcessTap(tap)
            throw CaptureError.systemAudioTapFailed(status: -2, detail: "Не удалось получить формат Core Audio Tap")
        }

        guard let tapSourceFormat = AVAudioFormat(streamDescription: &tapASBD) else {
            try? system.destroyProcessTap(tap)
            throw CaptureError.systemAudioTapFailed(status: -3, detail: "Неподдерживаемый аудиоформат Core Audio Tap")
        }

        let aggregateUID = "com.keepclick.tap.aggregate.\(UUID().uuidString)"
        var aggregateDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "KeepClick Aggregate Tap",
            kAudioAggregateDeviceUIDKey: aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        // Anchor clock to default output device when available for smooth drift compensation
        if let defaultOut = try? system.defaultOutputDevice,
           let outUID = try? defaultOut.uid,
           !outUID.isEmpty {
            aggregateDesc[kAudioAggregateDeviceClockDeviceKey] = outUID
        }

        let aggregate: AudioHardwareAggregateDevice
        do {
            guard let createdAgg = try system.makeAggregateDevice(description: aggregateDesc) else {
                try? system.destroyProcessTap(tap)
                throw CaptureError.systemAudioTapFailed(status: -4, detail: "Не удалось создать агрегатное устройство")
            }
            aggregate = createdAgg
        } catch let error as CaptureError {
            throw error
        } catch {
            try? system.destroyProcessTap(tap)
            throw CaptureError.systemAudioTapFailed(status: -4, detail: error.localizedDescription)
        }

        guard let audioConverter = AVAudioConverter(from: tapSourceFormat, to: targetFormat) else {
            try? system.destroyAggregateDevice(aggregate)
            try? system.destroyProcessTap(tap)
            throw CaptureError.systemAudioTapFailed(status: -5, detail: "Не удалось создать AVAudioConverter")
        }

        let targetFmt = self.targetFormat
        var procID: AudioDeviceIOProcID?
        let createStatus = AudioDeviceCreateIOProcIDWithBlock(
            &procID,
            aggregate.id,
            nil
        ) { _, inInputData, _, _, _ in
            guard let srcBuffer = AVAudioPCMBuffer(
                pcmFormat: tapSourceFormat,
                bufferListNoCopy: inInputData,
                deallocator: nil
            ), srcBuffer.frameLength > 0 else {
                return
            }

            if tapSourceFormat == targetFmt {
                guard let copy = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: srcBuffer.frameLength) else {
                    return
                }
                copy.frameLength = srcBuffer.frameLength
                if let srcCh = srcBuffer.floatChannelData, let dstCh = copy.floatChannelData {
                    let byteCount = Int(srcBuffer.frameLength) * MemoryLayout<Float>.size
                    memcpy(dstCh[0], srcCh[0], byteCount)
                    memcpy(dstCh[1], srcCh[min(1, Int(tapSourceFormat.channelCount) - 1)], byteCount)
                    onBuffer(copy)
                }
                return
            }

            let ratio = targetFmt.sampleRate / tapSourceFormat.sampleRate
            let outCapacity = AVAudioFrameCount(Double(srcBuffer.frameLength) * ratio) + 32
            guard let converted = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: outCapacity) else {
                return
            }

            final class OnceBox: @unchecked Sendable { var consumed = false }
            let box = OnceBox()
            var convError: NSError?
            let status = audioConverter.convert(to: converted, error: &convError) { _, outStatus in
                if box.consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                box.consumed = true
                outStatus.pointee = .haveData
                return srcBuffer
            }
            if (status == .haveData || status == .inputRanDry), converted.frameLength > 0 {
                onBuffer(converted)
            }
        }

        guard createStatus == noErr, let validProcID = procID else {
            try? system.destroyAggregateDevice(aggregate)
            try? system.destroyProcessTap(tap)
            throw CaptureError.systemAudioTapFailed(
                status: createStatus,
                detail: "AudioDeviceCreateIOProcIDWithBlock завершился с ошибкой"
            )
        }

        let startStatus = AudioDeviceStart(aggregate.id, validProcID)
        guard startStatus == noErr else {
            AudioDeviceDestroyIOProcID(aggregate.id, validProcID)
            try? system.destroyAggregateDevice(aggregate)
            try? system.destroyProcessTap(tap)
            throw CaptureError.systemAudioTapFailed(
                status: startStatus,
                detail: "AudioDeviceStart отклонён системой (проверьте разрешение записи системного звука)"
            )
        }

        self.processTap = tap
        self.aggregateDevice = aggregate
        self.ioProcID = validProcID
        self.converter = audioConverter
        logger.info("System audio Core Audio Tap started (sampleRate=\(tapSourceFormat.sampleRate))")
    }

    private func teardownTapPipelineUnlocked() {
        let system = AudioHardwareSystem.shared
        if let aggregate = aggregateDevice {
            if let procID = ioProcID {
                AudioDeviceStop(aggregate.id, procID)
                AudioDeviceDestroyIOProcID(aggregate.id, procID)
            }
            try? system.destroyAggregateDevice(aggregate)
        }
        if let tap = processTap {
            try? system.destroyProcessTap(tap)
        }
        ioProcID = nil
        aggregateDevice = nil
        processTap = nil
        converter = nil
    }

    private func installOutputDeviceChangeListenerUnlocked() {
        guard outputDeviceListenerBlock == nil else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleDefaultOutputDeviceChanged()
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
        if status == noErr {
            outputDeviceListenerBlock = block
        }
    }

    private func removeOutputDeviceChangeListenerUnlocked() {
        guard let block = outputDeviceListenerBlock else { return }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectRemovePropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            listenerQueue,
            block
        )
        outputDeviceListenerBlock = nil
    }

    private func handleDefaultOutputDeviceChanged() {
        lock.lock()
        defer { lock.unlock() }
        guard isRunning, let handler = onBuffer else { return }
        logger.info("Default output audio device changed; re-anchoring system audio tap...")
        teardownTapPipelineUnlocked()
        do {
            try setupTapPipelineUnlocked(targetAppBundleID: currentBundleIDFilter, onBuffer: handler)
        } catch {
            logger.error("Failed to rebuild system audio tap after output device switch: \(error.localizedDescription)")
        }
    }
}
