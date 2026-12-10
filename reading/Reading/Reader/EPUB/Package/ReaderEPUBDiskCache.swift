import Foundation

// MARK: - EPUB Disk Cache

nonisolated struct ReaderEPUBCachedPagination: Codable, Equatable, Sendable {
    let columnCounts: [Int]
    let fragmentColumnsBySpine: [Int: [String: Int]]
}

nonisolated enum ReaderEPUBDiskCache {
    private static let rootDirectoryName = "ReadingEPUBCache"
    private static let extractionMarkerFileName = ".extracted_v2"

    private static let ioQueue = DispatchQueue(
        label: "reading.epub.disk.io",
        qos: .utility
    )

    static func bookDirectory(forBookFileName fileName: String) -> URL? {
        guard let cachesURL = FileManager.default.urls(
            for: .cachesDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }

        let sanitized = sanitizeFolderName(fileName)
        return cachesURL
            .appending(path: rootDirectoryName, directoryHint: .isDirectory)
            .appending(path: sanitized, directoryHint: .isDirectory)
    }

    static func extractedDirectory(forBookFileName fileName: String) -> URL? {
        bookDirectory(forBookFileName: fileName)?
            .appending(path: "extracted", directoryHint: .isDirectory)
    }

    static func extractionMarkerURL(forBookFileName fileName: String) -> URL? {
        extractedDirectory(forBookFileName: fileName)?
            .appending(path: extractionMarkerFileName, directoryHint: .notDirectory)
    }

    static func paginationFileURL(
        forBookFileName fileName: String,
        viewportWidth: Int,
        viewportHeight: Int,
        fontSize: Int,
        pagesPerSpread: Int = 2
    ) -> URL? {
        let modeSuffix = pagesPerSpread == 2 ? "_v5" : "_m\(max(1, pagesPerSpread))_v5"
        return bookDirectory(forBookFileName: fileName)?
            .appending(
                path: "pagination_\(viewportWidth)x\(viewportHeight)_f\(fontSize)\(modeSuffix).json",
                directoryHint: .notDirectory
            )
    }

    static func loadPagination(
        forBookFileName fileName: String,
        viewportWidth: Int,
        viewportHeight: Int,
        fontSize: Int,
        pagesPerSpread: Int = 2
    ) -> ReaderEPUBCachedPagination? {
        guard let url = paginationFileURL(
            forBookFileName: fileName,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            fontSize: fontSize,
            pagesPerSpread: pagesPerSpread
        ),
              FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let cached = try? JSONDecoder().decode(ReaderEPUBCachedPagination.self, from: data),
              !cached.columnCounts.isEmpty else {
            return nil
        }
        return cached
    }

    static func savePagination(
        _ cached: ReaderEPUBCachedPagination,
        forBookFileName fileName: String,
        viewportWidth: Int,
        viewportHeight: Int,
        fontSize: Int,
        pagesPerSpread: Int = 2
    ) {
        guard let url = paginationFileURL(
            forBookFileName: fileName,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            fontSize: fontSize,
            pagesPerSpread: pagesPerSpread
        ) else {
            return
        }
        ioQueue.async {
            guard let data = try? JSONEncoder().encode(cached) else { return }
            let parent = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    static func removeCache(forBookFileName fileName: String) {
        guard let directory = bookDirectory(forBookFileName: fileName) else { return }
        ioQueue.async {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func sanitizeFolderName(_ rawName: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let scalars = rawName.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let sanitized = String(scalars)
        return sanitized.isEmpty ? "default" : sanitized
    }
}
