import AppKit
import Foundation
import Observation
import OSLog

@MainActor
@Observable
public final class CaptureCoordinator {
    public let settings: AppSettings
    public let storageManager: StorageManager
    public let permissionManager: PermissionManager
    public let notificationManager: NotificationManager
    public let recoveryManager: RecoveryManager

    public private(set) var audioState: CaptureState = .idle
    public private(set) var videoState: CaptureState = .idle
    public private(set) var lastError: CaptureError?
    public private(set) var timerDisplayString: String?

    public var onStateChange: (() -> Void)?

    private var audioStateMachine = CaptureStateMachine()
    private var videoStateMachine = CaptureStateMachine()

    private let audioRecorder = AudioRecorder()
    private let videoRecorder = VideoRecorder()
    private let screenshotService = ScreenshotService()
    private let logger = Logger(subsystem: "com.keepclick.app", category: "CaptureCoordinator")

    private struct ActiveSessionContext {
        let sessionID: UUID
        let destination: StorageDestination
        let notifyOnSave: Bool
    }

    private var activeAudioContext: ActiveSessionContext?
    private var activeVideoContext: ActiveSessionContext?
    private var uiTimer: Timer?
    private var healthMonitorTimer: Timer?
    private var systemObservers: [NSObjectProtocol] = []
    private var signalSources: [DispatchSourceSignal] = []

    public init(
        settings: AppSettings,
        storageManager: StorageManager = StorageManager(),
        permissionManager: PermissionManager = PermissionManager(),
        notificationManager: NotificationManager = NotificationManager(),
        recoveryManager: RecoveryManager = RecoveryManager()
    ) {
        self.settings = settings
        self.storageManager = storageManager
        self.permissionManager = permissionManager
        self.notificationManager = notificationManager
        self.recoveryManager = recoveryManager

        performStartupRecovery()
        installSystemLifecycleObservers()
    }

    // MARK: - User Actions

    public func performAction(_ action: CaptureAction) async {
        switch action {
        case .toggleAudio:
            await toggleAudioRecording()
        case .takeScreenshot:
            await takeScreenshot()
        case .toggleVideo:
            await toggleVideoRecording()
        }
    }

    public func toggleAudioRecording() async {
        if audioState.isBusy {
            logger.debug("Ignoring audio toggle while state is busy (\(self.audioState.label))")
            return
        }
        if audioState.isRecording {
            await stopAudioRecording()
        } else {
            await startAudioRecording()
        }
    }

    public func toggleVideoRecording() async {
        if videoState.isBusy {
            logger.debug("Ignoring video toggle while state is busy (\(self.videoState.label))")
            return
        }
        if videoState.isRecording {
            await stopVideoRecording()
        } else {
            await startVideoRecording()
        }
    }

    // MARK: - Audio Recording

    public func startAudioRecording() async {
        do {
            try audioStateMachine.beginStarting()
            syncPublishedState()

            let config = settings.snapshot()

            if config.audio.source.requiresMicrophone {
                let granted = await permissionManager.requestMicrophonePermissionIfNeeded()
                guard granted else {
                    throw CaptureError.permissionDenied(permission: PermissionKind.microphone.rawValue)
                }
            }

            let startedAt = Date()
            let destination = try storageManager.prepareDestination(
                rootDirectory: config.rootDirectory,
                category: .audio,
                fileExtension: config.audio.format.fileExtension,
                useSubdirectories: config.useSubdirectories,
                date: startedAt
            )

            let sessionID = UUID()
            recoveryManager.registerSession(ActiveRecordingSession(
                id: sessionID,
                category: .audio,
                stagingPath: destination.stagingURL.path,
                finalPath: destination.finalURL.path,
                startedAt: startedAt
            ))

            do {
                try audioRecorder.start(outputURL: destination.stagingURL, settings: config.audio)
            } catch {
                recoveryManager.completeSession(id: sessionID)
                try? FileManager.default.removeItem(at: destination.stagingURL)
                throw error
            }

            activeAudioContext = ActiveSessionContext(
                sessionID: sessionID,
                destination: destination,
                notifyOnSave: config.notifyOnSave
            )

            try audioStateMachine.didStartRecording(at: startedAt, fileURL: destination.finalURL)
            lastError = nil
            updateTimers()
            syncPublishedState()
        } catch let error as CaptureError {
            handleCaptureFailure(error, for: .audio)
        } catch {
            handleCaptureFailure(.streamFailed(reason: error.localizedDescription), for: .audio)
        }
    }

    public func stopAudioRecording() async {
        guard audioState.isRecording else { return }

        do {
            try audioStateMachine.beginStopping()
            syncPublishedState()

            let context = activeAudioContext
            activeAudioContext = nil

            try await audioRecorder.stop()

            if let context {
                let savedURL = try storageManager.finalizeStagingFile(
                    from: context.destination.stagingURL,
                    to: context.destination.finalURL
                )
                recoveryManager.completeSession(id: context.sessionID)
                notificationManager.notifyFileSaved(
                    title: "Аудиозапись сохранена",
                    fileURL: savedURL,
                    enabled: context.notifyOnSave
                )
            }

            try audioStateMachine.didStop()
            audioStateMachine.resetErrorToIdle()
            updateTimers()
            syncPublishedState()
        } catch let error as CaptureError {
            handleCaptureFailure(error, for: .audio)
        } catch {
            handleCaptureFailure(.finalizationFailed(reason: error.localizedDescription), for: .audio)
        }
    }

    // MARK: - Video Recording

    public func startVideoRecording() async {
        do {
            try videoStateMachine.beginStarting()
            syncPublishedState()

            let config = settings.snapshot()

            if config.video.capturesMicrophone {
                let micGranted = await permissionManager.requestMicrophonePermissionIfNeeded()
                guard micGranted else {
                    throw CaptureError.permissionDenied(permission: PermissionKind.microphone.rawValue)
                }
            }

            let startedAt = Date()
            let destination = try storageManager.prepareDestination(
                rootDirectory: config.rootDirectory,
                category: .video,
                fileExtension: config.video.fileExtension,
                useSubdirectories: config.useSubdirectories,
                date: startedAt
            )

            let sessionID = UUID()
            recoveryManager.registerSession(ActiveRecordingSession(
                id: sessionID,
                category: .video,
                stagingPath: destination.stagingURL.path,
                finalPath: destination.finalURL.path,
                startedAt: startedAt
            ))

            do {
                try await videoRecorder.start(
                    outputURL: destination.stagingURL,
                    settings: config.video
                ) { [weak self] streamError in
                    Task { @MainActor [weak self] in
                        await self?.handleUnexpectedVideoStreamStop(streamError)
                    }
                }
            } catch {
                recoveryManager.completeSession(id: sessionID)
                try? FileManager.default.removeItem(at: destination.stagingURL)
                throw error
            }

            activeVideoContext = ActiveSessionContext(
                sessionID: sessionID,
                destination: destination,
                notifyOnSave: config.notifyOnSave
            )

            try videoStateMachine.didStartRecording(at: startedAt, fileURL: destination.finalURL)
            lastError = nil
            updateTimers()
            syncPublishedState()
        } catch let error as CaptureError {
            handleCaptureFailure(error, for: .video)
        } catch {
            handleCaptureFailure(CaptureError.mapScreenCaptureError(error), for: .video)
        }
    }

    public func stopVideoRecording() async {
        guard videoState.isRecording else { return }

        do {
            try videoStateMachine.beginStopping()
            syncPublishedState()

            let context = activeVideoContext
            activeVideoContext = nil

            try await videoRecorder.stop()

            if let context {
                let savedURL = try storageManager.finalizeStagingFile(
                    from: context.destination.stagingURL,
                    to: context.destination.finalURL
                )
                recoveryManager.completeSession(id: context.sessionID)
                notificationManager.notifyFileSaved(
                    title: "Видеозапись сохранена",
                    fileURL: savedURL,
                    enabled: context.notifyOnSave
                )
            }

            try videoStateMachine.didStop()
            videoStateMachine.resetErrorToIdle()
            updateTimers()
            syncPublishedState()
        } catch let error as CaptureError {
            handleCaptureFailure(error, for: .video)
        } catch {
            handleCaptureFailure(.finalizationFailed(reason: error.localizedDescription), for: .video)
        }
    }

    private func handleUnexpectedVideoStreamStop(_ error: CaptureError) async {
        if let context = activeVideoContext {
            activeVideoContext = nil
            if FileManager.default.fileExists(atPath: context.destination.stagingURL.path) {
                if let savedURL = try? storageManager.finalizeStagingFile(
                    from: context.destination.stagingURL,
                    to: context.destination.finalURL
                ) {
                    recoveryManager.completeSession(id: context.sessionID)
                    notificationManager.notifyFileSaved(
                        title: "Видеозапись сохранена (поток прерван)",
                        fileURL: savedURL,
                        enabled: context.notifyOnSave
                    )
                }
            }
        }
        handleCaptureFailure(error, for: .video)
    }

    // MARK: - Screenshot

    public func takeScreenshot() async {
        do {
            let config = settings.snapshot()

            let destination = try storageManager.prepareDestination(
                rootDirectory: config.rootDirectory,
                category: .screenshots,
                fileExtension: config.screenshot.format.fileExtension,
                useSubdirectories: config.useSubdirectories,
                date: Date(),
                minimumFreeMB: 20
            )

            do {
                try await screenshotService.captureScreenshot(
                    to: destination.stagingURL,
                    settings: config.screenshot
                )
            } catch {
                try? FileManager.default.removeItem(at: destination.stagingURL)
                throw CaptureError.mapScreenCaptureError(error)
            }

            let savedURL = try storageManager.finalizeStagingFile(
                from: destination.stagingURL,
                to: destination.finalURL
            )

            notificationManager.notifyFileSaved(
                title: "Скриншот сохранён",
                fileURL: savedURL,
                enabled: config.notifyOnSave
            )
        } catch CaptureError.screenshotCancelled {
            logger.debug("Screenshot region selection cancelled by user")
        } catch let error as CaptureError {
            lastError = error
            presentErrorAlert(error)
        } catch {
            let wrapped = CaptureError.streamFailed(reason: error.localizedDescription)
            lastError = wrapped
            presentErrorAlert(wrapped)
        }
    }

    // MARK: - Shutdown & Sleep Safety

    public func stopAllActiveRecordingsForTermination() async {
        if audioState.isRecording {
            await stopAudioRecording()
        }
        if videoState.isRecording {
            await stopVideoRecording()
        }
    }

    public func openRecordingsFolder() {
        let rootURL = settings.storageRootURL
        try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        NSWorkspace.shared.open(rootURL)
    }

    // MARK: - Internal Helpers

    private enum RecordingTrack {
        case audio
        case video
    }

    private func handleCaptureFailure(_ error: CaptureError, for track: RecordingTrack) {
        logger.error("Capture failure (\(String(describing: track))): \(error.localizedDescription)")
        lastError = error
        switch track {
        case .audio:
            audioStateMachine.fail(with: error)
            audioStateMachine.resetErrorToIdle()
        case .video:
            videoStateMachine.fail(with: error)
            videoStateMachine.resetErrorToIdle()
        }
        updateTimers()
        syncPublishedState()
        if error != .busyTransitioning {
            presentErrorAlert(error)
        }
    }

    private func presentErrorAlert(_ error: CaptureError) {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "KeepClick"
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: "ОК")
        if case .permissionDenied(let permissionName) = error {
            alert.addButton(withTitle: "Открыть Системные настройки")
            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            if response == .alertSecondButtonReturn {
                if permissionName == PermissionKind.microphone.rawValue {
                    permissionManager.openSystemSettings(for: .microphone)
                } else if permissionName == PermissionKind.screenRecording.rawValue {
                    permissionManager.openSystemSettings(for: .screenRecording)
                } else {
                    permissionManager.openSystemSettings(for: .systemAudio)
                }
            }
        } else {
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    private func syncPublishedState() {
        audioState = audioStateMachine.state
        videoState = videoStateMachine.state
        refreshTimerLabel()
        onStateChange?()
    }

    private func updateTimers() {
        let anyRecording = audioStateMachine.state.isRecording || videoStateMachine.state.isRecording

        if anyRecording {
            if uiTimer == nil {
                uiTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.refreshTimerLabel()
                        self?.onStateChange?()
                    }
                }
            }
            if healthMonitorTimer == nil {
                healthMonitorTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        await self?.checkDiskHealthDuringRecording()
                    }
                }
            }
        } else {
            uiTimer?.invalidate()
            uiTimer = nil
            healthMonitorTimer?.invalidate()
            healthMonitorTimer = nil
            timerDisplayString = nil
        }
    }

    public func refreshTimerLabel() {
        guard settings.showTimerInMenuBar else {
            timerDisplayString = nil
            return
        }
        let dates = [audioStateMachine.state.activeStartedAt, videoStateMachine.state.activeStartedAt].compactMap { $0 }
        guard let earliest = dates.min() else {
            timerDisplayString = nil
            return
        }
        let elapsed = max(0, Int(Date().timeIntervalSince(earliest)))
        timerDisplayString = Self.formatDuration(seconds: elapsed)
    }

    public static func formatDuration(seconds: Int) -> String {
        let hrs = seconds / 3600
        let mins = (seconds % 3600) / 60
        let secs = seconds % 60
        if hrs > 0 {
            return String(format: "%d:%02d:%02d", hrs, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }

    private func checkDiskHealthDuringRecording() async {
        if let audioCtx = activeAudioContext {
            let dir = audioCtx.destination.directoryURL
            if !storageManager.isDirectoryAccessible(dir) {
                notificationManager.notifyWarning(
                    title: "Диск отключён",
                    message: "Папка аудиозаписи стала недоступна. Запись остановлена."
                )
                await stopAudioRecording()
            } else if let freeMB = storageManager.availableDiskSpaceMB(at: dir),
                      freeMB < StorageManager.criticalStopFreeMB {
                notificationManager.notifyWarning(
                    title: "Мало места на диске",
                    message: "Осталось менее \(freeMB) МБ. Аудиозапись сохранена и остановлена."
                )
                await stopAudioRecording()
            }
        }

        if let videoCtx = activeVideoContext {
            let dir = videoCtx.destination.directoryURL
            if !storageManager.isDirectoryAccessible(dir) {
                notificationManager.notifyWarning(
                    title: "Диск отключён",
                    message: "Папка видеозаписи стала недоступна. Запись остановлена."
                )
                await stopVideoRecording()
            } else if let freeMB = storageManager.availableDiskSpaceMB(at: dir),
                      freeMB < StorageManager.criticalStopFreeMB {
                notificationManager.notifyWarning(
                    title: "Мало места на диске",
                    message: "Осталось менее \(freeMB) МБ. Видеозапись сохранена и остановлена."
                )
                await stopVideoRecording()
            }
        }
    }

    private func performStartupRecovery() {
        let recovered = recoveryManager.recoverInterruptedSessions()
        for item in recovered {
            notificationManager.notifyFileSaved(
                title: "Восстановлена незавершённая запись",
                fileURL: item.recoveredURL,
                enabled: settings.notifyOnSave
            )
        }
    }

    private func installSystemLifecycleObservers() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        // Finalize video recording cleanly if macOS goes to sleep (audio can continue or stop cleanly on sleep)
        let sleepObs = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.videoState.isRecording {
                    self.logger.info("System entering sleep; finalizing active video recording...")
                    await self.stopVideoRecording()
                }
            }
        }
        systemObservers.append(sleepObs)

        // Handle SIGTERM / SIGINT gracefully so kill <pid> flushes recording trailers
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler { [weak self] in
                Task { @MainActor [weak self] in
                    await self?.stopAllActiveRecordingsForTermination()
                    NSApp.terminate(nil)
                }
            }
            src.resume()
            signalSources.append(src)
        }
    }
}
