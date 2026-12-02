import AppKit
import AVFoundation
import Foundation
import Testing
@testable import KeepClick

@Suite("KeepClick Core & Services Tests")
struct KeepClickCoreTests {

    @Test("CaptureStateMachine enforces valid lifecycle transitions and guards rapid clicks")
    func stateMachineTransitions() throws {
        var sm = CaptureStateMachine()
        #expect(sm.state == .idle)

        // Cannot stop before starting
        #expect(throws: CaptureError.self) {
            try sm.beginStopping()
        }

        // Idle -> Starting
        try sm.beginStarting()
        #expect(sm.state == .starting)
        #expect(sm.state.isBusy)

        // Rapid second click while Starting throws busyTransitioning
        #expect(throws: CaptureError.busyTransitioning) {
            try sm.beginStarting()
        }

        // Starting -> Recording
        let url = URL(fileURLWithPath: "/tmp/test.m4a")
        let start = Date()
        try sm.didStartRecording(at: start, fileURL: url)
        #expect(sm.state.isRecording)
        #expect(sm.state.activeFileURL == url)

        // Recording -> Stopping -> Idle
        try sm.beginStopping()
        #expect(sm.state == .stopping)
        try sm.didStop()
        #expect(sm.state == .idle)

        // Error recovery -> Idle -> Starting
        sm.fail(with: .displayNotFound)
        if case .error(let err) = sm.state {
            #expect(err == .displayNotFound)
        } else {
            Issue.record("Expected error state")
        }
        try sm.beginStarting()
        #expect(sm.state == .starting)
    }

    @Test("ShortcutManager detects conflicts and maps NSEvent modifiers accurately")
    func shortcutValidationAndMapping() {
        let manager = ShortcutManager()

        // Default bindings have no conflict
        let defaults = ShortcutBindings.defaults
        #expect(manager.validate(defaults) == nil)
        #expect(manager.action(for: [], bindings: defaults) == .toggleAudio)
        #expect(manager.action(for: [.command], bindings: defaults) == .takeScreenshot)
        #expect(manager.action(for: [.shift], bindings: defaults) == .toggleVideo)
        // Control + click is reserved for context menu
        #expect(manager.action(for: [.control], bindings: defaults) == nil)

        // Conflicting bindings are rejected
        let conflicting = ShortcutBindings(
            audioModifier: .command,
            screenshotModifier: .command,
            videoModifier: .shift
        )
        let conflict = manager.validate(conflicting)
        #expect(conflict != nil)
        #expect(conflict?.modifier == .command)
    }

    @Test("StorageManager creates categorized subdirectories and never overwrites existing files")
    func storageManagerUniqueFilesAndSubdirectories() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeepClickTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let storage = StorageManager()
        let fixedDate = Date(timeIntervalSince1970: 1_796_240_000)

        let dest1 = try storage.prepareDestination(
            rootDirectory: tempRoot,
            category: .audio,
            fileExtension: "m4a",
            useSubdirectories: true,
            date: fixedDate,
            minimumFreeMB: 1
        )
        #expect(dest1.directoryURL.lastPathComponent == "Audio")
        try Data("audio-1".utf8).write(to: dest1.stagingURL)
        let saved1 = try storage.finalizeStagingFile(from: dest1.stagingURL, to: dest1.finalURL)
        #expect(FileManager.default.fileExists(atPath: saved1.path))

        // Second recording at the exact same timestamp gets _1 suffix instead of overwriting
        let dest2 = try storage.prepareDestination(
            rootDirectory: tempRoot,
            category: .audio,
            fileExtension: "m4a",
            useSubdirectories: true,
            date: fixedDate,
            minimumFreeMB: 1
        )
        try Data("audio-2".utf8).write(to: dest2.stagingURL)
        let saved2 = try storage.finalizeStagingFile(from: dest2.stagingURL, to: dest2.finalURL)

        #expect(saved1 != saved2)
        #expect(saved2.lastPathComponent.hasSuffix("_1.m4a"))
        #expect(try String(contentsOf: saved1, encoding: .utf8) == "audio-1")
        #expect(try String(contentsOf: saved2, encoding: .utf8) == "audio-2")
    }

    @Test("AudioMixer synchronizes microphone + system audio and applies soft limiting")
    func audioMixerMixingAndLimiting() throws {
        let mixer = AudioMixer(sampleRate: 48_000)

        let micSamplesL: [Float] = [0.5, 0.7, -0.6, 0.0]
        let micSamplesR: [Float] = [0.5, 0.7, -0.6, 0.0]
        let sysSamplesL: [Float] = [0.2, 0.6, -0.6, 0.25]
        let sysSamplesR: [Float] = [-0.2, 0.6, -0.6, -0.25]

        mixer.pushMicrophoneSamples(left: micSamplesL, right: micSamplesR)
        mixer.pushSystemSamples(left: sysSamplesL, right: sysSamplesR)

        let mixed = try #require(mixer.renderMixedBuffer(
            frameCount: 4,
            includeMicrophone: true,
            includeSystemAudio: true
        ))
        let ch = try #require(mixed.floatChannelData)

        // Linear region (0.5 + 0.2 = 0.7 <= 0.85)
        #expect(abs(ch[0][0] - 0.7) < 0.0001)
        #expect(abs(ch[1][0] - 0.3) < 0.0001)

        // Soft-limited region (0.7 + 0.6 = 1.3 -> smoothly compressed into (0.85, 1.0])
        #expect(ch[0][1] > 0.85 && ch[0][1] <= 1.0)
        #expect(ch[0][2] < -0.85 && ch[0][2] >= -1.0)
    }

    @Test("StreamingWAVWriter and RecoveryManager repair interrupted WAV headers")
    func wavStreamingAndCrashRecovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeepClickRecovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let stagingURL = tempDir.appendingPathComponent(".2026-12-02_22-00-00.keepclick-part.wav")
        let finalURL = tempDir.appendingPathComponent("2026-12-02_22-00-00.wav")

        let writer = try StreamingWAVWriter(outputURL: stagingURL, sampleRate: 48_000, channels: 2)
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let pcm = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        pcm.frameLength = 960
        if let ch = pcm.floatChannelData {
            for i in 0..<960 {
                ch[0][i] = 0.25
                ch[1][i] = -0.25
            }
        }
        writer.append(pcmBuffer: pcm)
        // Simulate crash before writer.close() is called (header sizes still 0 on disk!)

        let recoveryDir = tempDir.appendingPathComponent("Manifest", isDirectory: true)
        let recovery = RecoveryManager(recoveryDirectory: recoveryDir)
        recovery.registerSession(ActiveRecordingSession(
            category: .audio,
            stagingPath: stagingURL.path,
            finalPath: finalURL.path
        ))

        let recovered = recovery.recoverInterruptedSessions()
        #expect(recovered.count == 1)

        let recoveredURL = try #require(recovered.first?.recoveredURL)
        #expect(recoveredURL.lastPathComponent == "2026-12-02_22-00-00_recovered.wav")

        let wavData = try Data(contentsOf: recoveredURL)
        #expect(wavData.count == 44 + 960 * 4)

        let dataChunkSize = wavData.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        #expect(dataChunkSize == UInt32(960 * 4))
    }

    @MainActor
    @Test("AppSettings persists preferences and prevents conflicting shortcuts")
    func appSettingsPersistenceAndShortcuts() {
        let suiteName = "com.keepclick.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettings(defaults: defaults)
        #expect(settings.audio.estimatedHourlySizeMB == 58)

        settings.audio.bitrate = .kbps256
        #expect(settings.audio.estimatedHourlySizeMB == 116)

        // Attempting to set Audio to Command (already used by Screenshot) fails and sets conflict
        let ok = settings.updateShortcut(.command, for: .toggleAudio)
        #expect(!ok)
        #expect(settings.shortcutConflict != nil)
        #expect(settings.shortcuts.audioModifier == .none)

        // Setting Audio to Option succeeds
        let okOption = settings.updateShortcut(.option, for: .toggleAudio)
        #expect(okOption)
        #expect(settings.shortcutConflict == nil)
        #expect(settings.shortcuts.audioModifier == .option)

        // Reload from same UserDefaults suite
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.shortcuts.audioModifier == .option)
        #expect(reloaded.audio.bitrate == .kbps256)
    }

    @Test("FragmentedM4AWriter encodes playable 48 kHz Stereo AAC M4A container")
    func fragmentedM4AEncoding() async throws {
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeepClickM4ATest-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let writer = try FragmentedM4AWriter(outputURL: tempURL, sampleRate: 48_000, channels: 2, bitrate: 128_000)
        let fmt = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 960))
        buffer.frameLength = 960

        if let ch = buffer.floatChannelData {
            for i in 0..<960 {
                let phase = Float(i) * 2.0 * .pi * 440.0 / 48_000.0
                ch[0][i] = 0.25 * sin(phase)
                ch[1][i] = 0.25 * sin(phase)
            }
        }

        // Write 25 chunks (0.5 seconds of 440 Hz stereo tone)
        for _ in 0..<25 {
            writer.append(pcmBuffer: buffer)
        }
        try await writer.finish()

        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        #expect(size > 1024)

        let asset = AVURLAsset(url: tempURL)
        let duration = try await asset.load(.duration)
        #expect(duration.seconds > 0.3)
    }

    @Test("ScreenshotService writes valid PNG and JPEG images via ImageIO")
    func screenshotImageIOEncoding() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeepClickImgTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 64,
            height: 64,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let cgImage = try #require(ctx.makeImage())

        let pngURL = tempDir.appendingPathComponent("test.png")
        try ScreenshotService.writeImage(cgImage, to: pngURL, format: .png)
        #expect(FileManager.default.fileExists(atPath: pngURL.path))

        let jpgURL = tempDir.appendingPathComponent("test.jpg")
        try ScreenshotService.writeImage(cgImage, to: jpgURL, format: .jpeg)
        #expect(FileManager.default.fileExists(atPath: jpgURL.path))
    }
}
