import Foundation
import UIKit

@MainActor
final class BookCoverCache {
    private let coversDirectoryURL: URL?
    private let memoryCache = NSCache<NSString, UIImage>()
    private var inFlightTasks: [String: Task<UIImage?, Never>] = [:]
    private var failedFileNames: Set<String> = []

    init(coversDirectoryURL: URL?) {
        self.coversDirectoryURL = coversDirectoryURL
        self.memoryCache.countLimit = 200

        if let coversDirectoryURL {
            try? FileManager.default.createDirectory(
                at: coversDirectoryURL,
                withIntermediateDirectories: true
            )
        }
    }

    func cachedCover(for fileName: String) -> UIImage? {
        cachedPageThumbnail(for: fileName, pageIndex: 0)
    }

    func cachedPageThumbnail(for fileName: String, pageIndex: Int) -> UIImage? {
        let key = cacheKey(for: fileName, pageIndex: pageIndex)
        return memoryCache.object(forKey: key as NSString)
    }

    func cachedPartThumbnail(for book: Book, part: BookPart) -> UIImage? {
        switch book.format {
        case .pdf, .djvu:
            return cachedPageThumbnail(for: book.fileName, pageIndex: part.pageIndex)
        case .epub:
            let key = partCacheKey(for: book.fileName, partID: part.id)
            return memoryCache.object(forKey: key as NSString)
        }
    }

    func storePartThumbnail(_ image: UIImage, for fileName: String, partID: String) {
        let key = partCacheKey(for: fileName, partID: partID)
        let normalized = BookCoverGenerator.normalizeImage(
            image,
            to: BookCoverGenerator.defaultPixelSize,
            fill: true
        )
        failedFileNames.remove(key)
        memoryCache.setObject(normalized, forKey: key as NSString)
        if let cachedFileURL = diskCacheURL(forCacheKey: key) {
            Self.saveImageToDisk(normalized, at: cachedFileURL)
        }
    }

    func removePartThumbnail(for fileName: String, partID: String) {
        let key = partCacheKey(for: fileName, partID: partID)
        inFlightTasks[key]?.cancel()
        inFlightTasks.removeValue(forKey: key)
        memoryCache.removeObject(forKey: key as NSString)
        failedFileNames.remove(key)
        if let cachedFileURL = diskCacheURL(forCacheKey: key) {
            try? FileManager.default.removeItem(at: cachedFileURL)
        }
    }

    func loadCover(for book: Book, fileURL: URL?) async -> UIImage? {
        await loadPageThumbnail(for: book, pageIndex: 0, fileURL: fileURL)
    }

    func loadPartThumbnail(
        for book: Book,
        part: BookPart,
        fileURL: URL?
    ) async -> UIImage? {
        switch book.format {
        case .pdf, .djvu:
            return await loadPageThumbnail(for: book, pageIndex: part.pageIndex, fileURL: fileURL)

        case .epub:
            let key = partCacheKey(for: book.fileName, partID: part.id)
            if let cached = memoryCache.object(forKey: key as NSString) {
                return cached
            }
            if failedFileNames.contains(key) {
                return nil
            }
            if let existingTask = inFlightTasks[key] {
                return await existingTask.value
            }

            let cachedFileURL = diskCacheURL(forCacheKey: key)
            let location = part.epubLocation

            let task = Task<UIImage?, Never> { [weak self] in
                if let cachedFileURL,
                   let diskImage = await Self.loadImageFromDisk(at: cachedFileURL) {
                    guard !Task.isCancelled else { return nil }
                    self?.memoryCache.setObject(diskImage, forKey: key as NSString)
                    return diskImage
                }

                guard let fileURL, let location else {
                    self?.failedFileNames.insert(key)
                    return nil
                }

                guard let generated = await BookCoverGenerator.generateEPUBPartThumbnail(
                    for: fileURL,
                    location: location
                ) else {
                    if !Task.isCancelled {
                        self?.failedFileNames.insert(key)
                    }
                    return nil
                }

                guard !Task.isCancelled else { return nil }
                self?.memoryCache.setObject(generated, forKey: key as NSString)
                if let cachedFileURL {
                    Self.saveImageToDisk(generated, at: cachedFileURL)
                }
                return generated
            }

            inFlightTasks[key] = task
            let result = await task.value
            if inFlightTasks[key] == task {
                inFlightTasks.removeValue(forKey: key)
            }
            return result
        }
    }

    func loadPageThumbnail(for book: Book, pageIndex: Int, fileURL: URL?) async -> UIImage? {
        let clampedPageIndex = max(0, pageIndex)
        let key = cacheKey(for: book.fileName, pageIndex: clampedPageIndex)

        if let cached = memoryCache.object(forKey: key as NSString) {
            return cached
        }

        if failedFileNames.contains(key) {
            return nil
        }

        if let existingTask = inFlightTasks[key] {
            return await existingTask.value
        }

        let cachedFileURL = diskCacheURL(forCacheKey: key)
        let format = book.format

        let task = Task<UIImage?, Never> { [weak self] in
            if let cachedFileURL,
               let diskImage = await Self.loadImageFromDisk(at: cachedFileURL) {
                guard !Task.isCancelled else { return nil }
                self?.memoryCache.setObject(diskImage, forKey: key as NSString)
                return diskImage
            }

            guard let fileURL else {
                self?.failedFileNames.insert(key)
                return nil
            }

            let generated: UIImage?
            if clampedPageIndex == 0 {
                generated = await BookCoverGenerator.generateCover(
                    for: fileURL,
                    format: format
                )
            } else if format == .pdf {
                generated = await BookCoverGenerator.generatePDFPageThumbnail(
                    for: fileURL,
                    pageIndex: clampedPageIndex
                )
            } else if format == .djvu {
                generated = await BookCoverGenerator.generateDjVuPageThumbnail(
                    for: fileURL,
                    pageIndex: clampedPageIndex
                )
            } else {
                generated = nil
            }

            guard let generated else {
                if !Task.isCancelled {
                    self?.failedFileNames.insert(key)
                }
                return nil
            }

            guard !Task.isCancelled else { return nil }
            self?.memoryCache.setObject(generated, forKey: key as NSString)

            if let cachedFileURL {
                Self.saveImageToDisk(generated, at: cachedFileURL)
            }

            return generated
        }

        inFlightTasks[key] = task
        let result = await task.value
        if inFlightTasks[key] == task {
            inFlightTasks.removeValue(forKey: key)
        }
        return result
    }

    func removeCover(for fileName: String) {
        let pagePrefix = "\(fileName)_p"

        let matchingTaskKeys = inFlightTasks.keys.filter { $0 == fileName || $0.hasPrefix(pagePrefix) }
        for key in matchingTaskKeys {
            inFlightTasks[key]?.cancel()
            inFlightTasks.removeValue(forKey: key)
            memoryCache.removeObject(forKey: key as NSString)
        }

        memoryCache.removeObject(forKey: fileName as NSString)
        failedFileNames = failedFileNames.filter { $0 != fileName && !$0.hasPrefix(pagePrefix) }

        if let cachedFileURL = diskCacheURL(forCacheKey: fileName) {
            try? FileManager.default.removeItem(at: cachedFileURL)
        }

        if let coversDirectoryURL,
           let cachedFiles = try? FileManager.default.contentsOfDirectory(
               at: coversDirectoryURL,
               includingPropertiesForKeys: nil
           ) {
            for fileURL in cachedFiles {
                let name = fileURL.lastPathComponent
                if name == "\(fileName).jpg" || name.hasPrefix(pagePrefix) {
                    try? FileManager.default.removeItem(at: fileURL)
                }
            }
        }
    }

    private func cacheKey(for fileName: String, pageIndex: Int) -> String {
        pageIndex <= 0 ? fileName : "\(fileName)_p\(pageIndex)"
    }

    private func partCacheKey(for fileName: String, partID: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let sanitizedPartID = String(partID.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" })
        return "\(fileName)_part_\(sanitizedPartID)"
    }

    private func diskCacheURL(forCacheKey key: String) -> URL? {
        coversDirectoryURL?.appending(path: "\(key).jpg", directoryHint: .notDirectory)
    }

    private static func loadImageFromDisk(at url: URL) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: url.path),
                  let data = try? Data(contentsOf: url) else {
                return nil
            }
            return UIImage(data: data)
        }.value
    }

    private static func saveImageToDisk(_ image: UIImage, at url: URL) {
        let jpegData = image.jpegData(compressionQuality: 0.85)
        guard let jpegData else { return }

        Task.detached(priority: .utility) {
            let directory = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            try? jpegData.write(to: url, options: .atomic)
        }
    }
}
