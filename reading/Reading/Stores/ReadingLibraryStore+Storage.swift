import Foundation
import UIKit

extension ReadingLibraryStore {
    func bookFileURL(for book: Book) -> URL? {
        booksDirectoryURL?.appending(path: book.fileName, directoryHint: .notDirectory)
    }

    /// Stages a temporary copy of the book named after its current library title so share targets receive a readable filename.
    func prepareShareableFileURL(for book: Book, title: String) async -> URL? {
        guard let sourceURL = bookFileURL(for: book) else { return nil }
        let format = book.format
        let fallbackFileName = book.fileName

        return await Task.detached(priority: .userInitiated) {
            let fileManager = FileManager.default
            guard fileManager.fileExists(atPath: sourceURL.path) else {
                return nil
            }

            let shareRootDir = fileManager.temporaryDirectory
                .appending(path: "ReadingShareItems", directoryHint: .isDirectory)
            try? fileManager.createDirectory(at: shareRootDir, withIntermediateDirectories: true)

            if let staleItems = try? fileManager.contentsOfDirectory(
                at: shareRootDir,
                includingPropertiesForKeys: nil
            ) {
                for staleURL in staleItems {
                    try? fileManager.removeItem(at: staleURL)
                }
            }

            let exportDir = shareRootDir.appending(
                path: UUID().uuidString,
                directoryHint: .isDirectory
            )
            try? fileManager.createDirectory(at: exportDir, withIntermediateDirectories: true)

            let shareFileName = Self.shareableBookFileName(
                title: title,
                format: format,
                fallbackFileName: fallbackFileName
            )
            let destinationURL = exportDir.appending(path: shareFileName, directoryHint: .notDirectory)

            if (try? fileManager.copyItem(at: sourceURL, to: destinationURL)) != nil {
                return destinationURL
            }
            return sourceURL
        }.value
    }

    nonisolated private static func shareableBookFileName(
        title: String,
        format: BookFormat,
        fallbackFileName: String
    ) -> String {
        let disallowed = CharacterSet(charactersIn: "/\\:*?\"<>|\0")
            .union(.controlCharacters)
            .union(.newlines)
        let cleanedScalars = title.unicodeScalars.map { disallowed.contains($0) ? " " : Character($0) }
        let collapsed = String(cleanedScalars)
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". "))

        guard !collapsed.isEmpty else {
            return fallbackFileName
        }

        let expectedExtension = format.fileExtension
        if collapsed.lowercased().hasSuffix(".\(expectedExtension.lowercased())") {
            return collapsed
        }
        return "\(collapsed).\(expectedExtension)"
    }

    func bookFileSizeBytes(for book: Book) -> Int64? {
        if let cached = bookFileSizeCache[book.fileName] {
            return cached > 0 ? cached : nil
        }
        guard let fileURL = bookFileURL(for: book) else { return nil }
        let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .totalFileSizeKey])
        let resolvedBytes: Int64?
        if let fileSize = values?.fileSize, fileSize > 0 {
            resolvedBytes = Int64(fileSize)
        } else if let totalSize = values?.totalFileSize, totalSize > 0 {
            resolvedBytes = Int64(totalSize)
        } else if let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let sizeNumber = attrs[.size] as? NSNumber,
                  sizeNumber.int64Value > 0 {
            resolvedBytes = sizeNumber.int64Value
        } else {
            resolvedBytes = nil
        }
        if let resolvedBytes {
            bookFileSizeCache[book.fileName] = resolvedBytes
        }
        return resolvedBytes
    }

    func formattedBookFileSize(for book: Book) -> String? {
        guard let bytes = bookFileSizeBytes(for: book), bytes > 0 else { return nil }
        return bytes.formatted(.byteCount(style: .file))
    }

    func cachedCover(for book: Book) -> UIImage? {
        coverCache.cachedCover(for: book.fileName)
    }

    func loadCover(for book: Book) async -> UIImage? {
        await coverCache.loadCover(for: book, fileURL: bookFileURL(for: book))
    }

    func cachedPageThumbnail(for book: Book, pageIndex: Int) -> UIImage? {
        coverCache.cachedPageThumbnail(for: book.fileName, pageIndex: pageIndex)
    }

    func loadPageThumbnail(for book: Book, pageIndex: Int) async -> UIImage? {
        await coverCache.loadPageThumbnail(
            for: book,
            pageIndex: pageIndex,
            fileURL: bookFileURL(for: book)
        )
    }

    func cachedPartThumbnail(for book: Book, part: BookPart) -> UIImage? {
        coverCache.cachedPartThumbnail(for: book, part: part)
    }

    func loadPartThumbnail(for book: Book, part: BookPart) async -> UIImage? {
        await coverCache.loadPartThumbnail(
            for: book,
            part: part,
            fileURL: bookFileURL(for: book)
        )
    }

    func storeBookFile(_ stagedFile: StagedBookFile, as storedFileName: String) throws {
        if let booksDirectoryURL {
            try FileManager.default.createDirectory(
                at: booksDirectoryURL,
                withIntermediateDirectories: true
            )
            let destinationURL = booksDirectoryURL.appending(
                path: storedFileName,
                directoryHint: .notDirectory
            )
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
            try FileManager.default.copyItem(at: stagedFile.temporaryURL, to: destinationURL)
            try? FileManager.default.removeItem(at: stagedFile.temporaryURL)
        } else if libraryFileURL != nil {
            throw ReadingLibraryError.storageUnavailable
        }
    }

    func removeStoredBookFile(named storedFileName: String) {
        bookFileSizeCache.removeValue(forKey: storedFileName)
        guard let booksDirectoryURL else { return }
        let storedURL = booksDirectoryURL.appending(
            path: storedFileName,
            directoryHint: .notDirectory
        )
        try? FileManager.default.removeItem(at: storedURL)
    }

    func removeStoredAssets(for book: Book) {
        bookFileSizeCache.removeValue(forKey: book.fileName)
        if let fileURL = bookFileURL(for: book) {
            try? FileManager.default.removeItem(at: fileURL)
        }
        coverCache.removeCover(for: book.fileName)
        switch book.format {
        case .pdf, .djvu:
            ReaderPDFDiskCache.removeCache(forBookFileName: book.fileName)
        case .epub:
            ReaderEPUBDiskCache.removeCache(forBookFileName: book.fileName)
        }
    }

    /// Copies a security-scoped picked file into a temporary staging location on a background task.
    nonisolated static func stagePickedFile(from url: URL) async throws -> StagedBookFile {
        try await Task.detached(priority: .userInitiated) {
            let didStartAccessing = url.startAccessingSecurityScopedResource()
            defer {
                if didStartAccessing {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            guard let format = BookFormat(url: url) else {
                throw ReadingLibraryError.unsupportedFormat
            }

            let originalFileName = url.lastPathComponent
            let suggestedTitle = url.deletingPathExtension().lastPathComponent
            let stagingDirectory = FileManager.default.temporaryDirectory
                .appending(path: "ReadingBookStaging", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(
                at: stagingDirectory,
                withIntermediateDirectories: true
            )

            let stagedURL = stagingDirectory.appending(
                path: "\(UUID().uuidString).\(format.fileExtension)",
                directoryHint: .notDirectory
            )

            var coordinatorError: NSError?
            var copyError: Error?
            let coordinator = NSFileCoordinator()

            coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
                do {
                    try FileManager.default.copyItem(at: coordinatedURL, to: stagedURL)
                } catch {
                    copyError = error
                }
            }

            if let coordinatorError {
                throw coordinatorError
            }
            if let copyError {
                throw copyError
            }

            return StagedBookFile(
                temporaryURL: stagedURL,
                originalFileName: originalFileName,
                suggestedTitle: suggestedTitle,
                format: format
            )
        }.value
    }

    nonisolated static func removeStagedFile(_ stagedFile: StagedBookFile?) {
        guard let stagedFile else { return }
        try? FileManager.default.removeItem(at: stagedFile.temporaryURL)
    }

    func persist(notifyCrossProcess: Bool = true) {
        guard let libraryFileURL else { return }
        do {
            try FileManager.default.createDirectory(
                at: libraryFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let document = ReadingLibraryDocument(tabs: tabs)
            let data = try encoder.encode(document)
            try data.write(to: libraryFileURL, options: .atomic)
            if notifyCrossProcess {
                ReadingLibrarySharedStorage.postCrossProcessLibraryChangedNotification()
            }
        } catch {
            assertionFailure("Failed to persist reading library: \(error)")
        }
    }

    static func loadTabs(from url: URL) -> [ReadingTab]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let data = try Data(contentsOf: url)
            if let document = try? JSONDecoder().decode(ReadingLibraryDocument.self, from: data) {
                return document.tabs
            }
            if let legacyNodes = try? JSONDecoder().decode([LibraryNode].self, from: data) {
                return [
                    ReadingTab(
                        id: ReadingCatalog.defaultPhilosophyTabID,
                        title: "Philosophy",
                        systemImage: ReadingTabIconCatalog.defaultIcon,
                        nodes: legacyNodes
                    )
                ]
            }
            return nil
        } catch {
            return nil
        }
    }

    /// Removes rendered PDF/DjVu previews and extracted EPUB disk caches.
    nonisolated static func clearReaderDiskCaches() async {
        await Task.detached(priority: .utility) {
            let fileManager = FileManager.default
            guard let cachesURL = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else {
                return
            }
            for folderName in ["ReadingPDFCache", "ReadingEPUBCache"] {
                let target = cachesURL.appending(path: folderName, directoryHint: .isDirectory)
                try? fileManager.removeItem(at: target)
            }
        }.value
    }
}
