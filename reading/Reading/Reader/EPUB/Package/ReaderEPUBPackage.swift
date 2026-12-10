import Foundation

// MARK: - EPUB Path Resolution

nonisolated enum EPUBPathResolver {
    static func directoryPath(of path: String) -> String {
        guard let lastSlash = path.lastIndex(of: "/") else { return "" }
        return String(path[..<lastSlash])
    }

    static func splitFragment(from href: String) -> (path: String, fragment: String?) {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hashIndex = trimmed.firstIndex(of: "#") {
            let pathPart = String(trimmed[..<hashIndex])
            let rawFragment = String(trimmed[trimmed.index(after: hashIndex)...])
            let decodedFragment = (rawFragment.removingPercentEncoding ?? rawFragment)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (pathPart, decodedFragment.isEmpty ? nil : decodedFragment)
        }
        return (trimmed, nil)
    }

    static func resolveRelativePath(_ href: String, baseDirectory: String) -> String {
        let withoutFragment = href.split(separator: "#", maxSplits: 1).first.map(String.init) ?? href
        let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? withoutFragment
        let decoded = withoutQuery.removingPercentEncoding ?? withoutQuery
        let trimmed = decoded.trimmingCharacters(in: .whitespacesAndNewlines)

        let combined: String
        if trimmed.hasPrefix("/") {
            combined = String(trimmed.dropFirst())
        } else if baseDirectory.isEmpty {
            combined = trimmed
        } else {
            combined = "\(baseDirectory)/\(trimmed)"
        }

        var components: [String] = []
        for segment in combined.split(separator: "/") {
            switch segment {
            case "", ".":
                continue
            case "..":
                if !components.isEmpty {
                    components.removeLast()
                }
            default:
                components.append(String(segment))
            }
        }
        return components.joined(separator: "/")
    }
}

// MARK: - EPUB UTF-8 Encoding Normalization

/// Ensures extracted UTF-8 HTML/XHTML/SVG/CSS documents carry a UTF-8 BOM so
/// `WKWebView.loadFileURL` never falls back to the device locale's legacy encoding
/// (e.g., Windows-1251 on Russian iPadOS) when `.html` chapters omit `<meta charset="utf-8">`.
nonisolated enum EPUBTextEncodingNormalizer {
    private static let textDocumentExtensions: Set<String> = [
        "html", "htm", "xhtml", "xht", "svg", "css"
    ]
    private static let utf8BOM = Data([0xEF, 0xBB, 0xBF])

    private static let xmlEncodingRegex = try? NSRegularExpression(
        pattern: #"<\?xml\b[^>]*\bencoding\s*=\s*["']([^"']+)["']"#,
        options: [.caseInsensitive]
    )
    private static let metaCharsetRegex = try? NSRegularExpression(
        pattern: #"<meta\b[^>]*\bcharset\s*=\s*["']?\s*([A-Za-z0-9._-]+)"#,
        options: [.caseInsensitive]
    )
    private static let cssCharsetRegex = try? NSRegularExpression(
        pattern: #"@charset\s+["']([^"']+)["']"#,
        options: [.caseInsensitive]
    )

    static func normalizedDataIfNeeded(_ data: Data, path: String) -> Data {
        let ext = (path as NSString).pathExtension.lowercased()
        guard textDocumentExtensions.contains(ext),
              !data.isEmpty,
              !hasByteOrderMark(data),
              String(data: data, encoding: .utf8) != nil else {
            return data
        }

        let header = String(decoding: data.prefix(4096), as: UTF8.self)
        if declaresNonUTF8Encoding(in: header, isCSS: ext == "css") {
            return data
        }

        var normalized = Data(capacity: utf8BOM.count + data.count)
        normalized.append(utf8BOM)
        normalized.append(data)
        return normalized
    }

    private static func hasByteOrderMark(_ data: Data) -> Bool {
        let prefix = data.prefix(4)
        let start = prefix.startIndex
        if prefix.count >= 3,
           prefix[start] == 0xEF,
           prefix[prefix.index(start, offsetBy: 1)] == 0xBB,
           prefix[prefix.index(start, offsetBy: 2)] == 0xBF {
            return true
        }
        if prefix.count >= 2 {
            let b0 = prefix[start]
            let b1 = prefix[prefix.index(start, offsetBy: 1)]
            if (b0 == 0xFE && b1 == 0xFF) || (b0 == 0xFF && b1 == 0xFE) {
                return true
            }
        }
        if prefix.count >= 4,
           prefix[start] == 0x00,
           prefix[prefix.index(start, offsetBy: 1)] == 0x00,
           prefix[prefix.index(start, offsetBy: 2)] == 0xFE,
           prefix[prefix.index(start, offsetBy: 3)] == 0xFF {
            return true
        }
        return false
    }

    private static func declaresNonUTF8Encoding(in header: String, isCSS: Bool) -> Bool {
        let range = NSRange(header.startIndex..., in: header)
        let regexes: [NSRegularExpression?] = isCSS
            ? [cssCharsetRegex]
            : [xmlEncodingRegex, metaCharsetRegex]

        for regex in regexes {
            guard let match = regex?.firstMatch(in: header, range: range),
                  match.numberOfRanges > 1,
                  let captureRange = Range(match.range(at: 1), in: header) else {
                continue
            }
            let declared = header[captureRange]
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !declared.isEmpty && !isUTF8CharsetName(declared) {
                return true
            }
        }
        return false
    }

    private static func isUTF8CharsetName(_ name: String) -> Bool {
        name == "utf-8" || name == "utf8" || name == "utf_8"
    }
}

// MARK: - EPUB Package Models

nonisolated struct EPUBSpineItem: Identifiable, Hashable, Sendable {
    let index: Int
    let idref: String
    let path: String
    let fileURL: URL
    let fileSizeBytes: Int

    var id: Int { index }
}

nonisolated struct EPUBTOCItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let resolvedPath: String
    let fragment: String?
    let spineIndex: Int?
    let level: Int
}

nonisolated struct ReaderEPUBPackage: Sendable {
    let bookFileName: String
    let extractedRootURL: URL
    let spineItems: [EPUBSpineItem]
    let tableOfContents: [EPUBTOCItem]
    private let spineIndexByLowerPath: [String: Int]

    var hasTableOfContents: Bool {
        !tableOfContents.isEmpty
    }

    var totalEstimatedBytes: Int {
        max(1, spineItems.reduce(0) { $0 + max(1, $1.fileSizeBytes) })
    }

    func spineIndex(forResolvedPath path: String) -> Int? {
        let lower = path.lowercased()
        if let exact = spineIndexByLowerPath[lower] {
            return exact
        }
        if let decoded = path.removingPercentEncoding?.lowercased(),
           let decodedMatch = spineIndexByLowerPath[decoded] {
            return decodedMatch
        }
        let targetFileName = (lower as NSString).lastPathComponent
        guard !targetFileName.isEmpty else { return nil }
        let basenameMatches = spineIndexByLowerPath.filter {
            ($0.key as NSString).lastPathComponent == targetFileName
        }
        if basenameMatches.count == 1 {
            return basenameMatches.values.first
        }
        return nil
    }

    func resolveInternalLink(href: String, relativeToSpineIndex currentSpineIndex: Int) -> EPUBLocation? {
        guard spineItems.indices.contains(currentSpineIndex) else { return nil }
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let (rawPath, fragment) = EPUBPathResolver.splitFragment(from: trimmed)

        if rawPath.isEmpty {
            return EPUBLocation(
                spineIndex: currentSpineIndex,
                progression: 0,
                fragment: fragment
            )
        }

        let currentDirectory = EPUBPathResolver.directoryPath(of: spineItems[currentSpineIndex].path)
        let resolvedPath = EPUBPathResolver.resolveRelativePath(rawPath, baseDirectory: currentDirectory)
        if let targetSpineIndex = spineIndex(forResolvedPath: resolvedPath) {
            return EPUBLocation(
                spineIndex: targetSpineIndex,
                progression: 0,
                fragment: fragment
            )
        }

        // Some EPUB generators emit links relative to archive root without leading slash.
        let rootResolvedPath = EPUBPathResolver.resolveRelativePath(rawPath, baseDirectory: "")
        if let targetSpineIndex = spineIndex(forResolvedPath: rootResolvedPath) {
            return EPUBLocation(
                spineIndex: targetSpineIndex,
                progression: 0,
                fragment: fragment
            )
        }

        return nil
    }

    static func load(from epubFileURL: URL) async -> ReaderEPUBPackage? {
        await Task.detached(priority: .userInitiated) {
            loadSynchronously(from: epubFileURL)
        }.value
    }

    private static let maxExtractedEPUBBytes = 250 * 1024 * 1024

    private static func loadSynchronously(from epubFileURL: URL) -> ReaderEPUBPackage? {
        let bookFileName = epubFileURL.lastPathComponent
        guard let extractedRoot = ReaderEPUBDiskCache.extractedDirectory(forBookFileName: bookFileName),
              let markerURL = ReaderEPUBDiskCache.extractionMarkerURL(forBookFileName: bookFileName) else {
            return nil
        }

        let fileManager = FileManager.default
        if !fileManager.fileExists(atPath: markerURL.path) {
            guard extractArchive(from: epubFileURL, to: extractedRoot, markerURL: markerURL) else {
                return nil
            }
        }

        let containerURL = extractedRoot.appending(path: "META-INF/container.xml", directoryHint: .notDirectory)
        guard let containerData = try? Data(contentsOf: containerURL),
              let opfPath = EPUBContainerParser.parseRootFilePath(from: containerData) else {
            return nil
        }

        let opfURL = extractedRoot.appending(path: opfPath, directoryHint: .notDirectory)
        guard let opfData = try? Data(contentsOf: opfURL),
              let opf = EPUBOPFParser.parse(data: opfData) else {
            return nil
        }

        let opfBaseDirectory = EPUBPathResolver.directoryPath(of: opfPath)
        let linearRefs = opf.spineRefs.filter { $0.isLinear }
        let nonLinearRefs = opf.spineRefs.filter { !$0.isLinear }
        // Keep linear reading order first, then append non-linear spine items (such as footnote documents)
        // so internal links like [11] can navigate to endnote/footnote chapters reliably.
        let selectedRefs = linearRefs + nonLinearRefs

        let normalizedExtractedRoot = extractedRoot.resolvingSymlinksInPath().standardizedFileURL
        var spineItems: [EPUBSpineItem] = []
        var spineIndexByLowerPath: [String: Int] = [:]

        for ref in selectedRefs {
            guard let manifestItem = opf.manifestByID[ref.idref] else { continue }
            let resolvedPath = EPUBPathResolver.resolveRelativePath(
                manifestItem.href,
                baseDirectory: opfBaseDirectory
            )
            let lowerPath = resolvedPath.lowercased()
            guard spineIndexByLowerPath[lowerPath] == nil else { continue }

            let chapterURL = normalizedExtractedRoot
                .appending(path: resolvedPath, directoryHint: .notDirectory)
                .standardizedFileURL

            guard fileManager.fileExists(atPath: chapterURL.path) else { continue }

            let sizeBytes = (try? chapterURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 1024
            let index = spineItems.count
            spineItems.append(
                EPUBSpineItem(
                    index: index,
                    idref: ref.idref,
                    path: resolvedPath,
                    fileURL: chapterURL,
                    fileSizeBytes: max(1, sizeBytes)
                )
            )
            spineIndexByLowerPath[lowerPath] = index
        }

        guard !spineItems.isEmpty else { return nil }

        let tocItems = parseTableOfContents(
            opf: opf,
            opfBaseDirectory: opfBaseDirectory,
            extractedRoot: normalizedExtractedRoot,
            spineIndexByLowerPath: spineIndexByLowerPath
        )

        return ReaderEPUBPackage(
            bookFileName: bookFileName,
            extractedRootURL: normalizedExtractedRoot,
            spineItems: spineItems,
            tableOfContents: tocItems,
            spineIndexByLowerPath: spineIndexByLowerPath
        )
    }

    private static func extractArchive(
        from epubFileURL: URL,
        to destinationRoot: URL,
        markerURL: URL
    ) -> Bool {
        guard let archive = EPUBZipArchive(url: epubFileURL) else {
            return false
        }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: destinationRoot)
        do {
            try fileManager.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        } catch {
            return false
        }

        let standardizedRoot = destinationRoot.standardizedFileURL.path
        var totalBytesWritten = 0

        for path in archive.allPaths {
            guard !path.hasSuffix("/") else { continue }
            let destinationURL = destinationRoot
                .appending(path: path, directoryHint: .notDirectory)
                .standardizedFileURL
            guard destinationURL.path.hasPrefix(standardizedRoot + "/") else { continue }
            guard let rawData = archive.readData(forPath: path) else { continue }
            let data = EPUBTextEncodingNormalizer.normalizedDataIfNeeded(rawData, path: path)

            totalBytesWritten += data.count
            if totalBytesWritten > maxExtractedEPUBBytes {
                break
            }

            let parentDirectory = destinationURL.deletingLastPathComponent()
            try? fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            try? data.write(to: destinationURL, options: .atomic)
        }

        try? Data("ok".utf8).write(to: markerURL, options: .atomic)
        return true
    }

    private static func parseTableOfContents(
        opf: EPUBOPFDocument,
        opfBaseDirectory: String,
        extractedRoot: URL,
        spineIndexByLowerPath: [String: Int]
    ) -> [EPUBTOCItem] {
        // 1. Prefer EPUB 3 Navigation Document
        if let navItem = opf.navManifestItem {
            let navPath = EPUBPathResolver.resolveRelativePath(navItem.href, baseDirectory: opfBaseDirectory)
            let navURL = extractedRoot.appending(path: navPath, directoryHint: .notDirectory)
            if let navData = try? Data(contentsOf: navURL) {
                let navBaseDir = EPUBPathResolver.directoryPath(of: navPath)
                let parsed = EPUBNavTOCParser.parse(
                    data: navData,
                    baseDirectory: navBaseDir,
                    spineIndexByLowerPath: spineIndexByLowerPath
                )
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        // 2. Fallback to EPUB 2 NCX
        if let ncxItem = opf.ncxManifestItem {
            let ncxPath = EPUBPathResolver.resolveRelativePath(ncxItem.href, baseDirectory: opfBaseDirectory)
            let ncxURL = extractedRoot.appending(path: ncxPath, directoryHint: .notDirectory)
            if let ncxData = try? Data(contentsOf: ncxURL) {
                let ncxBaseDir = EPUBPathResolver.directoryPath(of: ncxPath)
                let parsed = EPUBNCXTOCParser.parse(
                    data: ncxData,
                    baseDirectory: ncxBaseDir,
                    spineIndexByLowerPath: spineIndexByLowerPath
                )
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        return []
    }
}
