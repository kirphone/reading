import CoreGraphics
import DjVuKit
import Foundation
import ImageIO
import PDFKit
import UIKit

nonisolated enum BookCoverGenerator {
    static let defaultPixelSize = CGSize(width: 136, height: 192)

    private static let maxExtractedEPUBBytes = 40 * 1024 * 1024

    static func generateCover(
        for fileURL: URL,
        format: BookFormat,
        pixelSize: CGSize = defaultPixelSize
    ) async -> UIImage? {
        switch format {
        case .pdf:
            return await generatePDFPageThumbnail(
                for: fileURL,
                pageIndex: 0,
                pixelSize: pixelSize
            )

        case .djvu:
            return await generateDjVuPageThumbnail(
                for: fileURL,
                pageIndex: 0,
                pixelSize: pixelSize
            )

        case .epub:
            return await generateEPUBCover(at: fileURL, pixelSize: pixelSize)
        }
    }

    static func generatePDFPageThumbnail(
        for fileURL: URL,
        pageIndex: Int,
        pixelSize: CGSize = defaultPixelSize
    ) async -> UIImage? {
        let clampedPageIndex = max(0, pageIndex)
        return await Task.detached(priority: .utility) {
            renderPDFPage(at: fileURL, pageIndex: clampedPageIndex, pixelSize: pixelSize)
        }.value
    }

    static func generateDjVuPageThumbnail(
        for fileURL: URL,
        pageIndex: Int,
        pixelSize: CGSize = defaultPixelSize
    ) async -> UIImage? {
        let clampedPageIndex = max(0, pageIndex)
        return await Task.detached(priority: .utility) {
            renderDjVuPage(at: fileURL, pageIndex: clampedPageIndex, pixelSize: pixelSize)
        }.value
    }

    static func generateEPUBPartThumbnail(
        for fileURL: URL,
        location: EPUBLocation,
        pixelSize: CGSize = defaultPixelSize
    ) async -> UIImage? {
        guard let package = await ReaderEPUBPackage.load(from: fileURL),
              package.spineItems.indices.contains(location.spineIndex) else {
            return nil
        }

        let spineItem = package.spineItems[location.spineIndex]
        guard let snapshot = await EPUBPageSnapshotter.snapshot(
            xhtmlURL: spineItem.fileURL,
            readAccessURL: package.extractedRootURL,
            progression: location.progression,
            fragment: location.fragment,
            pixelSize: pixelSize
        ) else {
            return nil
        }
        return normalizeImage(snapshot, to: pixelSize, fill: true)
    }

    // MARK: - PDF

    private static func renderPDFPage(
        at fileURL: URL,
        pageIndex: Int,
        pixelSize: CGSize
    ) -> UIImage? {
        guard let document = PDFDocument(url: fileURL),
              let page = document.page(at: pageIndex) else {
            return nil
        }

        // Request a slightly larger thumbnail from PDFKit so downsampling to exact pixels stays crisp.
        let requestSize = CGSize(width: pixelSize.width * 1.5, height: pixelSize.height * 1.5)
        let pageImage = page.thumbnail(of: requestSize, for: .cropBox)
        guard pageImage.size.width > 0, pageImage.size.height > 0 else {
            return nil
        }

        let aspect = pageImage.size.width / pageImage.size.height
        let shouldFill = aspect >= 0.55 && aspect <= 0.85
        return normalizeImage(pageImage, to: pixelSize, fill: shouldFill)
    }

    // MARK: - DjVu

    private static func renderDjVuPage(
        at fileURL: URL,
        pageIndex: Int,
        pixelSize: CGSize
    ) -> UIImage? {
        guard let document = DjVuDocument(fileURL: fileURL) else {
            return nil
        }

        let requestSize = CGSize(width: pixelSize.width * 1.5, height: pixelSize.height * 1.5)
        guard let pageImage = document.renderPage(
            at: pageIndex,
            targetSlotSize: requestSize,
            renderScale: 1,
            highQuality: true
        ),
        pageImage.size.width > 0,
        pageImage.size.height > 0 else {
            return nil
        }

        let aspect = pageImage.size.width / pageImage.size.height
        let shouldFill = aspect >= 0.55 && aspect <= 0.85
        return normalizeImage(pageImage, to: pixelSize, fill: shouldFill)
    }

    // MARK: - EPUB

    private enum EPUBCoverExtractionResult: Sendable {
        case imageData(Data)
        case firstPageFallback(tempDirectoryURL: URL, xhtmlFileURL: URL)
        case none
    }

    private static func generateEPUBCover(at fileURL: URL, pixelSize: CGSize) async -> UIImage? {
        let extraction = await Task.detached(priority: .utility) {
            extractEPUBCoverOrFirstPage(at: fileURL)
        }.value

        switch extraction {
        case .imageData(let data):
            return await Task.detached(priority: .utility) {
                guard let decoded = decodeThumbnailImage(from: data, maxPixelSize: max(pixelSize.width, pixelSize.height) * 2) else {
                    return nil
                }
                let aspect = decoded.size.width / max(decoded.size.height, 1)
                let shouldFill = aspect >= 0.45 && aspect <= 1.0
                return normalizeImage(decoded, to: pixelSize, fill: shouldFill)
            }.value

        case .firstPageFallback(let tempDirectoryURL, let xhtmlFileURL):
            defer {
                try? FileManager.default.removeItem(at: tempDirectoryURL)
            }
            guard let snapshot = await EPUBPageSnapshotter.snapshot(
                xhtmlURL: xhtmlFileURL,
                readAccessURL: tempDirectoryURL,
                progression: 0,
                fragment: nil,
                pixelSize: pixelSize
            ) else {
                return nil
            }
            return normalizeImage(snapshot, to: pixelSize, fill: true)

        case .none:
            return nil
        }
    }

    private static func extractEPUBCoverOrFirstPage(at fileURL: URL) -> EPUBCoverExtractionResult {
        guard let archive = EPUBZipArchive(url: fileURL) else {
            return .none
        }

        guard let containerData = archive.readData(forPath: "META-INF/container.xml"),
              let opfPath = EPUBContainerParser.parseRootFilePath(from: containerData),
              let opfData = archive.readData(forPath: opfPath),
              let opf = EPUBOPFParser.parse(data: opfData) else {
            if let imageData = findFallbackCoverImageData(in: archive) {
                return .imageData(imageData)
            }
            return .none
        }

        let opfBaseDirectory = EPUBPathResolver.directoryPath(of: opfPath)

        // 1. Try explicit or heuristic cover image items from the OPF manifest.
        for candidateHref in opf.coverImageHrefs() {
            let resolvedPath = EPUBPathResolver.resolveRelativePath(candidateHref, baseDirectory: opfBaseDirectory)
            if let data = archive.readData(forPath: resolvedPath),
               isRasterImageData(data) {
                return .imageData(data)
            }
        }

        // 2. Check if the cover HTML or first spine document simply wraps a cover image.
        let htmlCandidates = opf.coverDocumentHrefs() + opf.firstSpineHrefs(limit: 2)
        for htmlHref in htmlCandidates {
            let resolvedHTMLPath = EPUBPathResolver.resolveRelativePath(htmlHref, baseDirectory: opfBaseDirectory)
            guard let htmlData = archive.readData(forPath: resolvedHTMLPath),
                  let embeddedImageHref = EPUBHTMLImageExtractor.extractLeadImageHref(from: htmlData) else {
                continue
            }
            let htmlDirectory = EPUBPathResolver.directoryPath(of: resolvedHTMLPath)
            let resolvedImagePath = EPUBPathResolver.resolveRelativePath(embeddedImageHref, baseDirectory: htmlDirectory)
            if let imageData = archive.readData(forPath: resolvedImagePath),
               isRasterImageData(imageData) {
                return .imageData(imageData)
            }
        }

        // 3. Fallback: extract the EPUB into a temporary directory and snapshot the first XHTML page.
        if let firstPageHref = (opf.coverDocumentHrefs() + opf.firstSpineHrefs(limit: 1)).first {
            let resolvedPagePath = EPUBPathResolver.resolveRelativePath(firstPageHref, baseDirectory: opfBaseDirectory)
            if let extracted = extractEPUBForWebSnapshot(archive: archive, entryPath: resolvedPagePath) {
                return .firstPageFallback(
                    tempDirectoryURL: extracted.tempRoot,
                    xhtmlFileURL: extracted.pageURL
                )
            }
        }

        return .none
    }

    private static func findFallbackCoverImageData(in archive: EPUBZipArchive) -> Data? {
        let rasterExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif"]
        for path in archive.allPaths {
            let lower = path.lowercased()
            let ext = (lower as NSString).pathExtension
            guard rasterExtensions.contains(ext), lower.contains("cover") else { continue }
            if let data = archive.readData(forPath: path), isRasterImageData(data) {
                return data
            }
        }
        return nil
    }

    private static func extractEPUBForWebSnapshot(
        archive: EPUBZipArchive,
        entryPath: String
    ) -> (tempRoot: URL, pageURL: URL)? {
        guard archive.contains(path: entryPath) else { return nil }

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "EPUBCoverRender-\(UUID().uuidString)", directoryHint: .isDirectory)

        do {
            try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        var totalBytesWritten = 0
        let standardizedRoot = tempRoot.standardizedFileURL.path

        for path in archive.allPaths {
            guard !path.hasSuffix("/") else { continue }
            let destinationURL = tempRoot.appending(path: path, directoryHint: .notDirectory).standardizedFileURL
            guard destinationURL.path.hasPrefix(standardizedRoot + "/") else { continue }

            guard let rawEntryData = archive.readData(forPath: path) else { continue }
            let entryData = EPUBTextEncodingNormalizer.normalizedDataIfNeeded(rawEntryData, path: path)
            totalBytesWritten += entryData.count
            if totalBytesWritten > maxExtractedEPUBBytes {
                break
            }

            let parentDirectory = destinationURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
            try? entryData.write(to: destinationURL, options: .atomic)
        }

        let targetURL = tempRoot.appending(path: entryPath, directoryHint: .notDirectory).standardizedFileURL
        guard targetURL.path.hasPrefix(standardizedRoot + "/"),
              FileManager.default.fileExists(atPath: targetURL.path) else {
            try? FileManager.default.removeItem(at: tempRoot)
            return nil
        }

        return (tempRoot, targetURL)
    }

    // MARK: - Image Helpers

    private static func isRasterImageData(_ data: Data) -> Bool {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return false
        }
        return true
    }

    private static func decodeThumbnailImage(from data: Data, maxPixelSize: CGFloat) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(max(maxPixelSize, 64))
        ]

        if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return UIImage(cgImage: cgImage)
        }
        return UIImage(data: data)
    }

    static func normalizeImage(
        _ image: UIImage,
        to pixelSize: CGSize = defaultPixelSize,
        fill: Bool = true
    ) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: pixelSize, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: pixelSize))

            let sourceSize = image.size
            guard sourceSize.width > 0, sourceSize.height > 0 else { return }

            let widthRatio = pixelSize.width / sourceSize.width
            let heightRatio = pixelSize.height / sourceSize.height
            let scale = fill ? max(widthRatio, heightRatio) : min(widthRatio, heightRatio)

            let drawSize = CGSize(
                width: sourceSize.width * scale,
                height: sourceSize.height * scale
            )
            let drawOrigin = CGPoint(
                x: (pixelSize.width - drawSize.width) * 0.5,
                y: (pixelSize.height - drawSize.height) * 0.5
            )
            image.draw(in: CGRect(origin: drawOrigin, size: drawSize))
        }
    }
}

nonisolated private enum EPUBHTMLImageExtractor {
    /// Extracts an embedded image reference when an XHTML cover page is primarily an image wrapper.
    static func extractLeadImageHref(from data: Data) -> String? {
        guard let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .isoLatin1) else {
            return nil
        }

        let bodyContent = extractBodyOrWhole(from: html)
        let strippedText = stripHTMLTags(from: bodyContent)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard strippedText.count <= 140 else {
            return nil
        }

        let patterns = [
            #"(?i)<img\b[^>]*\bsrc\s*=\s*["']([^"']+)["']"#,
            #"(?i)<image\b[^>]*\b(?:xlink:)?href\s*=\s*["']([^"']+)["']"#
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let range = Range(match.range(at: 1), in: html) {
                let candidate = String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty, !candidate.lowercased().hasPrefix("data:") {
                    return candidate
                }
            }
        }

        return nil
    }

    private static func extractBodyOrWhole(from html: String) -> String {
        guard let bodyStart = html.range(of: "<body", options: .caseInsensitive),
              let bodyOpenEnd = html.range(of: ">", range: bodyStart.upperBound..<html.endIndex) else {
            return html
        }
        if let bodyClose = html.range(of: "</body>", options: .caseInsensitive, range: bodyOpenEnd.upperBound..<html.endIndex) {
            return String(html[bodyOpenEnd.upperBound..<bodyClose.lowerBound])
        }
        return String(html[bodyOpenEnd.upperBound...])
    }

    private static func stripHTMLTags(from text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"<[^>]+>"#) else {
            return text
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
    }
}
