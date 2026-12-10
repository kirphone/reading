import CoreGraphics
import Foundation
import ImageIO
import UIKit

// MARK: - Disk Cache (Previews Only, Global LRU Budget)

nonisolated enum ReaderPDFDiskCache {
    private static let rootDirectoryName = "ReadingPDFCache"
    private static let previewsSubdirectoryName = "previews"
    private static let legacyFullPagesSubdirectoryName = "pages"

    /// Global cap across all cached PDF books. When exceeded, the least-recently-opened
    /// books' preview folders are evicted down to `targetPreviewDiskBytesAfterTrim`.
    private static let maxTotalPreviewDiskBytes: Int64 = 100 * 1024 * 1024
    private static let targetPreviewDiskBytesAfterTrim: Int64 = 80 * 1024 * 1024
    private static let trimCheckWriteInterval = 40

    private static let writeQueue = DispatchQueue(
        label: "reading.pdf.disk.write",
        qos: .utility
    )

    private static let readQueue = DispatchQueue(
        label: "reading.pdf.disk.read",
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Accessed exclusively on `writeQueue`.
    nonisolated(unsafe) private static var writesSinceLastMaintenance = 0

    static func rootDirectoryURL() -> URL? {
        guard let cachesURL = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }

        return cachesURL.appending(path: rootDirectoryName, directoryHint: .isDirectory)
    }

    static func bookDirectory(forBookFileName fileName: String) -> URL? {
        guard let rootURL = rootDirectoryURL() else { return nil }
        let sanitized = sanitizeFolderName(fileName)
        return rootURL.appending(path: sanitized, directoryHint: .isDirectory)
    }

    /// Runs background cleanup on app launch to purge any legacy full-resolution `pages/`
    /// directories and enforce the global preview cache budget.
    static func runStartupMaintenance() {
        writeQueue.async {
            performMaintenanceOnWriteQueue(protecting: nil)
        }
    }

    /// Marks the active book as most-recently-used and triggers background budget/cleanup maintenance.
    static func prepareBookDirectory(_ bookDirectory: URL?) {
        writeQueue.async {
            if let bookDirectory {
                touchDirectoryOnWriteQueue(bookDirectory)
            }
            performMaintenanceOnWriteQueue(protecting: bookDirectory)
        }
    }

    static func removeCache(forBookFileName fileName: String) {
        guard let directory = bookDirectory(forBookFileName: fileName) else { return }
        writeQueue.async {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    static func previewFileURL(
        forPageAt pageIndex: Int,
        in bookDirectory: URL?
    ) -> URL? {
        guard let bookDirectory else { return nil }
        return bookDirectory
            .appending(path: previewsSubdirectoryName, directoryHint: .isDirectory)
            .appending(path: "\(pageIndex).jpg", directoryHint: .notDirectory)
    }

    static func hasCachedPreview(
        forPageAt pageIndex: Int,
        in bookDirectory: URL?
    ) -> Bool {
        guard let url = previewFileURL(forPageAt: pageIndex, in: bookDirectory) else {
            return false
        }
        return FileManager.default.fileExists(atPath: url.path)
    }

    static func loadDecodedPreview(
        forPageAt pageIndex: Int,
        in bookDirectory: URL?
    ) async -> UIImage? {
        guard let url = previewFileURL(forPageAt: pageIndex, in: bookDirectory),
              FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            readQueue.async {
                let image = decodeJPEGImmediately(at: url, scale: 1)
                continuation.resume(returning: image)
            }
        }
    }

    static func savePreviewAsync(
        _ image: UIImage,
        forPageAt pageIndex: Int,
        in bookDirectory: URL?
    ) {
        guard let bookDirectory,
              let url = previewFileURL(forPageAt: pageIndex, in: bookDirectory) else {
            return
        }

        writeQueue.async {
            guard let data = image.jpegData(compressionQuality: 0.72) else {
                return
            }
            let folder = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: folder,
                withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
            touchDirectoryOnWriteQueue(bookDirectory)

            writesSinceLastMaintenance += 1
            if writesSinceLastMaintenance >= trimCheckWriteInterval {
                writesSinceLastMaintenance = 0
                performMaintenanceOnWriteQueue(protecting: bookDirectory)
            }
        }
    }

    private static func decodeJPEGImmediately(at url: URL, scale: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: scale, orientation: .up)
    }

    private static func touchDirectoryOnWriteQueue(_ directoryURL: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directoryURL.path) else { return }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: directoryURL.path)
    }

    private static func performMaintenanceOnWriteQueue(protecting activeBookDirectory: URL?) {
        guard let rootURL = rootDirectoryURL() else { return }
        let fm = FileManager.default
        guard let bookDirectories = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let protectedPath = activeBookDirectory?.standardizedFileURL.path
        var entries: [(url: URL, sizeBytes: Int64, lastUsed: Date, isProtected: Bool)] = []
        var totalBytes: Int64 = 0

        for bookDir in bookDirectories {
            let isDirectory = (try? bookDir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDirectory else {
                try? fm.removeItem(at: bookDir)
                continue
            }

            // Remove any legacy full-resolution `pages/` directory left over from earlier versions.
            let legacyPagesDir = bookDir.appending(
                path: legacyFullPagesSubdirectoryName,
                directoryHint: .isDirectory
            )
            if fm.fileExists(atPath: legacyPagesDir.path) {
                try? fm.removeItem(at: legacyPagesDir)
            }

            let isProtected = (bookDir.standardizedFileURL.path == protectedPath)
            let stats = directoryStatsOnWriteQueue(bookDir)
            if stats.fileCount == 0 && !isProtected {
                try? fm.removeItem(at: bookDir)
                continue
            }

            let dirModDate = (try? bookDir.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            let lastUsed = max(dirModDate, stats.newestFileDate)

            totalBytes += stats.totalBytes
            entries.append((
                url: bookDir,
                sizeBytes: stats.totalBytes,
                lastUsed: lastUsed,
                isProtected: isProtected
            ))
        }

        guard totalBytes > maxTotalPreviewDiskBytes else { return }

        // Evict least-recently-used non-active book caches until within the target budget.
        let evictable = entries
            .filter { !$0.isProtected }
            .sorted { $0.lastUsed < $1.lastUsed }

        for entry in evictable {
            guard totalBytes > targetPreviewDiskBytesAfterTrim else { break }
            try? fm.removeItem(at: entry.url)
            totalBytes -= entry.sizeBytes
        }
    }

    private static func directoryStatsOnWriteQueue(
        _ directoryURL: URL
    ) -> (totalBytes: Int64, fileCount: Int, newestFileDate: Date) {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .totalFileAllocatedSizeKey,
            .fileSizeKey,
            .contentModificationDateKey
        ]
        guard let enumerator = fm.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: Array(resourceKeys),
            options: [.skipsHiddenFiles]
        ) else {
            return (0, 0, .distantPast)
        }

        var totalBytes: Int64 = 0
        var fileCount = 0
        var newestDate = Date.distantPast

        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true else {
                continue
            }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            totalBytes += size
            fileCount += 1
            if let modDate = values.contentModificationDate, modDate > newestDate {
                newestDate = modDate
            }
        }

        return (totalBytes, fileCount, newestDate)
    }

    private static func sanitizeFolderName(_ rawName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let scalars = rawName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let sanitized = String(scalars)
        return sanitized.isEmpty ? "default" : sanitized
    }
}
