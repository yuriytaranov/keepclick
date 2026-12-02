import Foundation
import OSLog

public struct ActiveRecordingSession: Codable, Equatable, Sendable {
    public let id: UUID
    public let category: MediaCategory
    public let stagingPath: String
    public let finalPath: String
    public let startedAt: Date

    public init(
        id: UUID = UUID(),
        category: MediaCategory,
        stagingPath: String,
        finalPath: String,
        startedAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.stagingPath = stagingPath
        self.finalPath = finalPath
        self.startedAt = startedAt
    }
}

public struct RecoveredRecording: Equatable, Sendable {
    public let category: MediaCategory
    public let recoveredURL: URL
}

public final class RecoveryManager: @unchecked Sendable {
    private let manifestURL: URL
    private let fileManager: FileManager
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.keepclick.app", category: "RecoveryManager")

    public init(recoveryDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let baseDir: URL
        if let recoveryDirectory {
            baseDir = recoveryDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
            baseDir = appSupport.appendingPathComponent("KeepClick/Recovery", isDirectory: true)
        }
        try? fileManager.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.manifestURL = baseDir.appendingPathComponent("active_sessions.json", isDirectory: false)
    }

    public func registerSession(_ session: ActiveRecordingSession) {
        lock.lock()
        defer { lock.unlock() }
        var sessions = loadSessionsUnlocked()
        sessions.removeAll { $0.id == session.id || $0.stagingPath == session.stagingPath }
        sessions.append(session)
        saveSessionsUnlocked(sessions)
    }

    public func completeSession(id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        var sessions = loadSessionsUnlocked()
        sessions.removeAll { $0.id == id }
        saveSessionsUnlocked(sessions)
    }

    public func activeSessions() -> [ActiveRecordingSession] {
        lock.lock()
        defer { lock.unlock() }
        return loadSessionsUnlocked()
    }

    /// Scans incomplete sessions after a crash or forced kill and recovers valid partial recordings.
    @discardableResult
    public func recoverInterruptedSessions() -> [RecoveredRecording] {
        lock.lock()
        defer { lock.unlock() }

        let sessions = loadSessionsUnlocked()
        guard !sessions.isEmpty else { return [] }

        var recovered: [RecoveredRecording] = []

        for session in sessions {
            let stagingURL = URL(fileURLWithPath: session.stagingPath)
            let targetURL = URL(fileURLWithPath: session.finalPath)

            guard fileManager.fileExists(atPath: stagingURL.path) else {
                continue
            }

            let fileSize = (try? fileManager.attributesOfItem(atPath: stagingURL.path)[.size] as? NSNumber)?.int64Value ?? 0
            // Empty or headerless stub (< 64 bytes) cannot hold playable frames
            guard fileSize >= 64 else {
                try? fileManager.removeItem(at: stagingURL)
                continue
            }

            let ext = targetURL.pathExtension.lowercased()
            if ext == "wav" {
                Self.repairWAVHeaderIfNeeded(at: stagingURL)
            }

            let recoveredURL = uniqueRecoveredURL(for: targetURL)
            do {
                try fileManager.moveItem(at: stagingURL, to: recoveredURL)
                logger.info("Recovered interrupted recording to \(recoveredURL.path)")
                recovered.append(RecoveredRecording(category: session.category, recoveredURL: recoveredURL))
            } catch {
                logger.error("Failed to move recovered file \(stagingURL.path): \(error.localizedDescription)")
            }
        }

        saveSessionsUnlocked([])
        return recovered
    }

    /// Updates RIFF ChunkSize (offset 4) and data Subchunk2Size (offset 40) to match actual bytes on disk.
    public static func repairWAVHeaderIfNeeded(at url: URL) {
        guard let handle = try? FileHandle(forUpdating: url) else { return }
        defer { try? handle.close() }

        guard let endOffset = try? handle.seekToEnd(), endOffset >= 44 else { return }

        try? handle.seek(toOffset: 0)
        guard let header = try? handle.read(upToCount: 12),
              header.count == 12,
              String(data: header[0..<4], encoding: .ascii) == "RIFF",
              String(data: header[8..<12], encoding: .ascii) == "WAVE" else {
            return
        }

        let clampedEnd = min(endOffset, UInt64(UInt32.max))
        var riffChunkSize = UInt32(clampedEnd - 8).littleEndian
        var dataChunkSize = UInt32(clampedEnd - 44).littleEndian

        try? handle.seek(toOffset: 4)
        try? handle.write(contentsOf: Data(bytes: &riffChunkSize, count: 4))

        try? handle.seek(toOffset: 40)
        try? handle.write(contentsOf: Data(bytes: &dataChunkSize, count: 4))
    }

    private func uniqueRecoveredURL(for originalTarget: URL) -> URL {
        let dir = originalTarget.deletingLastPathComponent()
        let stem = originalTarget.deletingPathExtension().lastPathComponent
        let ext = originalTarget.pathExtension
        var candidate = dir.appendingPathComponent("\(stem)_recovered.\(ext)")
        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(stem)_recovered_\(suffix).\(ext)")
            suffix += 1
        }
        return candidate
    }

    private func loadSessionsUnlocked() -> [ActiveRecordingSession] {
        guard let data = try? Data(contentsOf: manifestURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([ActiveRecordingSession].self, from: data)) ?? []
    }

    private func saveSessionsUnlocked(_ sessions: [ActiveRecordingSession]) {
        if sessions.isEmpty {
            try? fileManager.removeItem(at: manifestURL)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(sessions) {
            try? data.write(to: manifestURL, options: .atomic)
        }
    }
}
