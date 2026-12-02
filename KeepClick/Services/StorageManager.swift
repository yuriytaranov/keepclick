import Foundation
import OSLog

public enum MediaCategory: String, Codable, CaseIterable, Sendable {
    case audio = "Audio"
    case video = "Video"
    case screenshots = "Screenshots"

    public var subdirectoryName: String { rawValue }
}

public struct StorageDestination: Equatable, Sendable {
    public let finalURL: URL
    public let stagingURL: URL
    public let directoryURL: URL

    public init(finalURL: URL, stagingURL: URL, directoryURL: URL) {
        self.finalURL = finalURL
        self.stagingURL = stagingURL
        self.directoryURL = directoryURL
    }
}

public final class StorageManager: @unchecked Sendable {
    public static let minimumStartFreeMB: Int = 100
    public static let criticalStopFreeMB: Int = 40

    private let fileManager: FileManager
    private let logger = Logger(subsystem: "com.keepclick.app", category: "StorageManager")
    private let lock = NSLock()
    private var activeSecurityScopedURL: URL?

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    deinit {
        stopAccessingSecurityScopedDirectory()
    }

    public static var defaultRootDirectory: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
        return documents.appendingPathComponent("KeepClick", isDirectory: true)
    }

    public func createSecurityScopedBookmark(for url: URL) -> Data? {
        do {
            return try url.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } catch {
            logger.warning("Could not create security-scoped bookmark for \(url.path): \(error.localizedDescription)")
            return nil
        }
    }

    public func resolveBookmark(_ data: Data) -> (url: URL, isStale: Bool)? {
        var isStale = false
        do {
            let url = try URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            beginAccessingSecurityScopedDirectory(url)
            return (url, isStale)
        } catch {
            logger.error("Failed to resolve bookmark: \(error.localizedDescription)")
            return nil
        }
    }

    public func beginAccessingSecurityScopedDirectory(_ url: URL) {
        lock.lock()
        defer { lock.unlock() }
        if activeSecurityScopedURL != url {
            activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
            if url.startAccessingSecurityScopedResource() {
                activeSecurityScopedURL = url
            } else {
                activeSecurityScopedURL = nil
            }
        }
    }

    public func stopAccessingSecurityScopedDirectory() {
        lock.lock()
        defer { lock.unlock() }
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
    }

    public func targetDirectory(
        rootDirectory: URL,
        category: MediaCategory,
        useSubdirectories: Bool
    ) -> URL {
        if useSubdirectories {
            return rootDirectory.appendingPathComponent(category.subdirectoryName, isDirectory: true)
        }
        return rootDirectory
    }

    public func prepareDestination(
        rootDirectory: URL,
        category: MediaCategory,
        fileExtension: String,
        useSubdirectories: Bool,
        date: Date = Date(),
        minimumFreeMB: Int = StorageManager.minimumStartFreeMB
    ) throws -> StorageDestination {
        lock.lock()
        defer { lock.unlock() }

        let dirURL = targetDirectory(
            rootDirectory: rootDirectory,
            category: category,
            useSubdirectories: useSubdirectories
        )

        do {
            try fileManager.createDirectory(at: dirURL, withIntermediateDirectories: true)
        } catch {
            logger.error("Failed to create target directory \(dirURL.path): \(error.localizedDescription)")
            throw CaptureError.storageDirectoryUnavailable(path: dirURL.path)
        }

        guard fileManager.isWritableFile(atPath: dirURL.path) else {
            throw CaptureError.storageDirectoryUnavailable(path: dirURL.path)
        }

        let availableMB = availableDiskSpaceMB(at: dirURL)
        if let availableMB, availableMB < minimumFreeMB {
            throw CaptureError.insufficientDiskSpace(availableMB: availableMB, requiredMB: minimumFreeMB)
        }

        let finalURL = uniqueFileURL(in: dirURL, date: date, fileExtension: fileExtension)
        let baseName = finalURL.deletingPathExtension().lastPathComponent
        let stagingName = ".\(baseName).keepclick-part.\(fileExtension)"
        let stagingURL = dirURL.appendingPathComponent(stagingName, isDirectory: false)

        if fileManager.fileExists(atPath: stagingURL.path) {
            try? fileManager.removeItem(at: stagingURL)
        }

        return StorageDestination(finalURL: finalURL, stagingURL: stagingURL, directoryURL: dirURL)
    }

    /// Atomically moves staging file to final destination, ensuring we never overwrite an existing file.
    @discardableResult
    public func finalizeStagingFile(from stagingURL: URL, to requestedFinalURL: URL) throws -> URL {
        lock.lock()
        defer { lock.unlock() }

        guard fileManager.fileExists(atPath: stagingURL.path) else {
            throw CaptureError.finalizationFailed(reason: "Временный файл записи не найден: \(stagingURL.lastPathComponent)")
        }

        let dir = requestedFinalURL.deletingLastPathComponent()
        guard fileManager.fileExists(atPath: dir.path) else {
            throw CaptureError.storageDirectoryUnavailable(path: dir.path)
        }

        var destinationURL = requestedFinalURL
        if fileManager.fileExists(atPath: destinationURL.path) {
            let ext = requestedFinalURL.pathExtension
            let stem = requestedFinalURL.deletingPathExtension().lastPathComponent
            var counter = 1
            while fileManager.fileExists(atPath: destinationURL.path) {
                destinationURL = dir.appendingPathComponent("\(stem)_\(counter).\(ext)")
                counter += 1
            }
        }

        do {
            try fileManager.moveItem(at: stagingURL, to: destinationURL)
            return destinationURL
        } catch {
            logger.error("Failed moving \(stagingURL.path) to \(destinationURL.path): \(error.localizedDescription)")
            throw CaptureError.finalizationFailed(reason: error.localizedDescription)
        }
    }

    public func uniqueFileURL(in directory: URL, date: Date = Date(), fileExtension: String) -> URL {
        let baseStem = Self.timestampString(for: date)
        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        var candidate = directory.appendingPathComponent("\(baseStem).\(cleanExt)")
        var suffix = 1
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseStem)_\(suffix).\(cleanExt)")
            suffix += 1
        }
        return candidate
    }

    public static func timestampString(for date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: date)
    }

    public func availableDiskSpaceBytes(at url: URL) -> Int64? {
        var probeURL = url
        while !fileManager.fileExists(atPath: probeURL.path) && probeURL.path != "/" {
            probeURL.deleteLastPathComponent()
        }
        if let values = try? probeURL.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ]) {
            if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
                return important
            }
            if let standard = values.volumeAvailableCapacity {
                return Int64(standard)
            }
        }
        if let attrs = try? fileManager.attributesOfFileSystem(forPath: probeURL.path),
           let freeSize = attrs[.systemFreeSize] as? NSNumber {
            return freeSize.int64Value
        }
        return nil
    }

    public func availableDiskSpaceMB(at url: URL) -> Int? {
        guard let bytes = availableDiskSpaceBytes(at: url) else { return nil }
        return Int(bytes / 1_000_000)
    }

    public func isDirectoryAccessible(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        return fileManager.isWritableFile(atPath: url.path)
    }
}
