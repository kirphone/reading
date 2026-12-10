import CoreGraphics
import Foundation
import UIKit

// MARK: - Main-Actor Page Cache & Prewarmer

@MainActor
final class ReaderPDFPageCache {
    struct CachedPageImage {
        let image: UIImage
        let isFullResolution: Bool
    }

    private let pool: ReaderPDFRenderPool
    private let bookDiskDirectory: URL?
    let textProvider: ReaderPDFTextProvider
    let liveTextCache = ReaderPDFLiveTextCache()

    private let fullMemoryCache = NSCache<NSString, UIImage>()
    private let previewMemoryCache = NSCache<NSString, UIImage>()
    private let transparentFullMemoryCache = NSCache<NSString, UIImage>()
    private let transparentPreviewMemoryCache = NSCache<NSString, UIImage>()
    private let zoomedMemoryCache = NSCache<NSString, UIImage>()
    private let transparentZoomedMemoryCache = NSCache<NSString, UIImage>()

    private var prefetchTask: Task<Void, Never>?
    private var prewarmTask: Task<Void, Never>?

    init(fileURL: URL, format: BookFormat = .pdf) {
        self.pool = ReaderPDFRenderPool(fileURL: fileURL, format: format)
        self.textProvider = ReaderPDFTextProvider(fileURL: fileURL, format: format)
        self.bookDiskDirectory = ReaderPDFDiskCache.bookDirectory(
            forBookFileName: fileURL.lastPathComponent
        )
        ReaderPDFDiskCache.prepareBookDirectory(self.bookDiskDirectory)

        self.fullMemoryCache.countLimit = 44
        self.fullMemoryCache.totalCostLimit = 180 * 1024 * 1024

        self.previewMemoryCache.countLimit = 320
        self.previewMemoryCache.totalCostLimit = 72 * 1024 * 1024

        self.transparentFullMemoryCache.countLimit = 32
        self.transparentFullMemoryCache.totalCostLimit = 140 * 1024 * 1024

        self.transparentPreviewMemoryCache.countLimit = 160
        self.transparentPreviewMemoryCache.totalCostLimit = 48 * 1024 * 1024

        self.zoomedMemoryCache.countLimit = 4
        self.zoomedMemoryCache.totalCostLimit = 96 * 1024 * 1024

        self.transparentZoomedMemoryCache.countLimit = 4
        self.transparentZoomedMemoryCache.totalCostLimit = 96 * 1024 * 1024
    }

    func loadMetadata() async -> ReaderPDFMetadata? {
        await pool.loadMetadata()
    }

    /// Synchronously returns the sharpest image currently available in RAM (full first, preview fallback).
    func cachedBestImage(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat,
        transparentPaper: Bool = false
    ) -> CachedPageImage? {
        if let fullKey = fullJobKey(forPageAt: index, fitting: slotSize, scale: scale) {
            let ramKey = memoryKey(for: fullKey)
            if transparentPaper {
                if let transparentFull = transparentFullMemoryCache.object(forKey: ramKey) {
                    return CachedPageImage(image: transparentFull, isFullResolution: true)
                }
            } else if let fullImage = fullMemoryCache.object(forKey: ramKey) {
                return CachedPageImage(image: fullImage, isFullResolution: true)
            }
        }

        let previewKey = ReaderPDFRenderJobKey(pageIndex: index, kind: .preview)
        let previewRamKey = memoryKey(for: previewKey)
        if transparentPaper {
            if let transparentPreview = transparentPreviewMemoryCache.object(forKey: previewRamKey) {
                return CachedPageImage(image: transparentPreview, isFullResolution: false)
            }
        } else if let previewImage = previewMemoryCache.object(forKey: previewRamKey) {
            return CachedPageImage(image: previewImage, isFullResolution: false)
        }

        return nil
    }

    func hasFullResolutionCachedInRAM(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat,
        transparentPaper: Bool = false
    ) -> Bool {
        guard let fullKey = fullJobKey(forPageAt: index, fitting: slotSize, scale: scale) else {
            return false
        }
        let ramKey = memoryKey(for: fullKey)
        if transparentPaper, transparentFullMemoryCache.object(forKey: ramKey) != nil {
            return true
        }
        return fullMemoryCache.object(forKey: ramKey) != nil
    }

    func loadPreview(
        at index: Int,
        isVisible: Bool = true,
        transparentPaper: Bool = false
    ) async -> UIImage? {
        let key = ReaderPDFRenderJobKey(pageIndex: index, kind: .preview)
        let ramKey = memoryKey(for: key)

        if transparentPaper, let cachedTransparent = transparentPreviewMemoryCache.object(forKey: ramKey) {
            return cachedTransparent
        }
        if !transparentPaper, let cached = previewMemoryCache.object(forKey: ramKey) {
            return cached
        }

        let baseImage: UIImage
        if let cachedOpaque = previewMemoryCache.object(forKey: ramKey) {
            baseImage = cachedOpaque
        } else if let diskImage = await ReaderPDFDiskCache.loadDecodedPreview(
            forPageAt: index,
            in: bookDiskDirectory
        ) {
            guard !Task.isCancelled else { return nil }
            storeInMemory(diskImage, for: key)
            baseImage = diskImage
        } else {
            guard !Task.isCancelled else { return nil }
            let priority: ReaderPDFRenderPriority = isVisible ? .visiblePreview : .adjacentPreview
            guard let rendered = await pool.render(key: key, priority: priority) else {
                return nil
            }
            storeInMemory(rendered, for: key)
            ReaderPDFDiskCache.savePreviewAsync(rendered, forPageAt: index, in: bookDiskDirectory)
            baseImage = rendered
        }

        guard transparentPaper else {
            return baseImage
        }

        if let cachedTransparent = transparentPreviewMemoryCache.object(forKey: ramKey) {
            return cachedTransparent
        }

        let converted = await Task.detached(priority: .userInitiated) {
            ReaderPDFTransparentPageConverter.makeTransparentPaperImage(from: baseImage)
        }.value

        storeTransparentInMemory(converted, for: key)
        return converted
    }

    func loadFullPage(
        at index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat,
        isVisible: Bool = true,
        transparentPaper: Bool = false
    ) async -> UIImage? {
        guard let key = fullJobKey(forPageAt: index, fitting: slotSize, scale: scale) else {
            return nil
        }
        let ramKey = memoryKey(for: key)

        if transparentPaper, let cachedTransparent = transparentFullMemoryCache.object(forKey: ramKey) {
            return cachedTransparent
        }
        if !transparentPaper, let cached = fullMemoryCache.object(forKey: ramKey) {
            return cached
        }

        let baseImage: UIImage
        if let cachedOpaque = fullMemoryCache.object(forKey: ramKey) {
            baseImage = cachedOpaque
        } else {
            guard !Task.isCancelled else { return nil }
            let priority: ReaderPDFRenderPriority = isVisible ? .visibleFull : .adjacentFull
            guard let rendered = await pool.render(key: key, priority: priority) else {
                return nil
            }
            storeInMemory(rendered, for: key)
            baseImage = rendered
        }

        guard transparentPaper else {
            return baseImage
        }

        if let cachedTransparent = transparentFullMemoryCache.object(forKey: ramKey) {
            return cachedTransparent
        }

        let converted = await Task.detached(priority: .userInitiated) {
            ReaderPDFTransparentPageConverter.makeTransparentPaperImage(from: baseImage)
        }.value

        storeTransparentInMemory(converted, for: key)
        return converted
    }

    /// Synchronously returns a cached high-resolution zoomed page image if already in RAM.
    func cachedZoomedImage(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat,
        zoomMultiplier: CGFloat,
        transparentPaper: Bool = false
    ) -> UIImage? {
        guard let key = zoomedJobKey(
            forPageAt: index,
            fitting: slotSize,
            scale: scale,
            zoomMultiplier: zoomMultiplier
        ) else {
            return nil
        }
        let ramKey = memoryKey(for: key)
        if transparentPaper {
            return transparentZoomedMemoryCache.object(forKey: ramKey)
        }
        return zoomedMemoryCache.object(forKey: ramKey)
    }

    /// Renders a sharp high-resolution page bitmap for zoomed inspection, stored in a dedicated
    /// compact cache so it never evicts normal 1x prefetched pages.
    func loadZoomedPage(
        at index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat,
        zoomMultiplier: CGFloat,
        transparentPaper: Bool = false
    ) async -> UIImage? {
        guard let key = zoomedJobKey(
            forPageAt: index,
            fitting: slotSize,
            scale: scale,
            zoomMultiplier: zoomMultiplier
        ) else {
            return nil
        }
        let ramKey = memoryKey(for: key)

        if transparentPaper, let cachedTransparent = transparentZoomedMemoryCache.object(forKey: ramKey) {
            return cachedTransparent
        }
        if !transparentPaper, let cached = zoomedMemoryCache.object(forKey: ramKey) {
            return cached
        }

        let baseImage: UIImage
        if let cachedOpaque = zoomedMemoryCache.object(forKey: ramKey) {
            baseImage = cachedOpaque
        } else {
            guard !Task.isCancelled else { return nil }
            guard let rendered = await pool.render(key: key, priority: .visibleFull) else {
                return nil
            }
            storeInMemory(rendered, for: key)
            baseImage = rendered
        }

        guard transparentPaper else {
            return baseImage
        }

        if let cachedTransparent = transparentZoomedMemoryCache.object(forKey: ramKey) {
            return cachedTransparent
        }

        guard !Task.isCancelled else { return nil }
        let converted = await Task.detached(priority: .userInitiated) {
            ReaderPDFTransparentPageConverter.makeTransparentPaperImage(from: baseImage)
        }.value

        storeTransparentInMemory(converted, for: key)
        return converted
    }

    func prefetchAdjacentSpreads(
        around spreadIndex: Int,
        pageCount: Int,
        slotSize: CGSize,
        scale: CGFloat,
        pagesPerSpread: Int = 2,
        transparentPaper: Bool = false
    ) {
        guard slotSize.width >= 20, slotSize.height >= 20, pageCount > 0 else { return }
        let stride = max(1, pagesPerSpread)

        prefetchTask?.cancel()
        prefetchTask = Task(priority: .utility) { [weak self] in
            // Let the currently visible spread claim workers first.
            try? await Task.sleep(for: .milliseconds(35))
            guard !Task.isCancelled, let self else { return }

            let fullSpreads = stride == 1
                ? [spreadIndex + 1, spreadIndex - 1, spreadIndex + 2, spreadIndex - 2]
                : [spreadIndex + 1, spreadIndex - 1]
            for candidateSpread in fullSpreads where candidateSpread >= 0 {
                guard !Task.isCancelled else { return }
                let firstPage = candidateSpread * stride
                for offset in 0..<stride {
                    guard !Task.isCancelled else { return }
                    let pageIndex = firstPage + offset
                    if pageIndex < pageCount {
                        _ = await self.loadFullPage(
                            at: pageIndex,
                            fitting: slotSize,
                            scale: scale,
                            isVisible: false,
                            transparentPaper: transparentPaper
                        )
                    }
                }
            }

            let previewSpreads = stride == 1
                ? [spreadIndex + 3, spreadIndex - 3, spreadIndex + 4, spreadIndex - 4]
                : [spreadIndex + 2, spreadIndex - 2, spreadIndex + 3, spreadIndex - 3]
            for candidateSpread in previewSpreads where candidateSpread >= 0 {
                guard !Task.isCancelled else { return }
                let firstPage = candidateSpread * stride
                for offset in 0..<stride {
                    guard !Task.isCancelled else { return }
                    let pageIndex = firstPage + offset
                    if pageIndex < pageCount {
                        _ = await self.loadPreview(
                            at: pageIndex,
                            isVisible: false,
                            transparentPaper: transparentPaper
                        )
                    }
                }
            }
        }
    }

    /// Slowly prewarms low-res previews on disk radiating outward from the opening spread
    /// so scrubbing or jumping to any page in the book responds instantaneously.
    func startBackgroundPreviewPrewarm(
        around initialSpreadIndex: Int,
        pageCount: Int,
        pagesPerSpread: Int = 2
    ) {
        guard pageCount > 0 else { return }
        let stride = max(1, pagesPerSpread)

        prewarmTask?.cancel()
        let pool = self.pool
        let diskDirectory = self.bookDiskDirectory

        prewarmTask = Task(priority: .background) { [weak self] in
            // Wait briefly so the initial spread renders at full speed.
            try? await Task.sleep(for: .milliseconds(450))

            let spreadCount = max(1, (pageCount + stride - 1) / stride)
            let orderedPages = Self.radiatingPageOrder(
                aroundSpread: initialSpreadIndex,
                spreadCount: spreadCount,
                pageCount: pageCount,
                pagesPerSpread: stride
            )

            for (step, pageIndex) in orderedPages.enumerated() {
                guard !Task.isCancelled else { return }

                // Yield whenever interactive rendering is active so reading stays effortless.
                while pool.hasInteractiveWork() {
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                }

                let key = ReaderPDFRenderJobKey(pageIndex: pageIndex, kind: .preview)
                if ReaderPDFDiskCache.hasCachedPreview(forPageAt: pageIndex, in: diskDirectory) {
                    continue
                }

                if let rendered = await pool.render(key: key, priority: .backgroundPrewarm) {
                    guard !Task.isCancelled else { return }
                    ReaderPDFDiskCache.savePreviewAsync(
                        rendered,
                        forPageAt: pageIndex,
                        in: diskDirectory
                    )
                    // Keep the nearest pages hot in RAM as well.
                    if step < 120 {
                        self?.storeInMemory(rendered, for: key)
                    }
                }
            }
        }
    }

    func cancelPrefetch() {
        prefetchTask?.cancel()
        prefetchTask = nil
    }

    /// Returns the cached opaque (white-paper) full-resolution image if in RAM so Live Text OCR
    /// always analyzes crisp dark-on-white text even when a transparent custom background is shown.
    func cachedOpaqueFullImage(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat
    ) -> UIImage? {
        guard let fullKey = fullJobKey(forPageAt: index, fitting: slotSize, scale: scale) else {
            return nil
        }
        return fullMemoryCache.object(forKey: memoryKey(for: fullKey))
    }

    func loadOpaqueFullImage(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat
    ) async -> UIImage? {
        if let cached = cachedOpaqueFullImage(forPageAt: index, fitting: slotSize, scale: scale) {
            return cached
        }
        return await loadFullPage(
            at: index,
            fitting: slotSize,
            scale: scale,
            isVisible: true,
            transparentPaper: false
        )
    }

    func shutdown() {
        prefetchTask?.cancel()
        prefetchTask = nil
        prewarmTask?.cancel()
        prewarmTask = nil
        liveTextCache.clear()
        textProvider.shutdown()
        pool.shutdown()
    }

    private func fullJobKey(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat
    ) -> ReaderPDFRenderJobKey? {
        guard slotSize.width >= 20, slotSize.height >= 20 else { return nil }
        // Cap render scale at 2.0 (native iPad Retina) to keep memory and rasterization lean.
        let clampedScale = min(max(scale, 1), 2)
        return ReaderPDFRenderJobKey(
            pageIndex: index,
            kind: .full(
                slotWidth: Int(slotSize.width.rounded()),
                slotHeight: Int(slotSize.height.rounded()),
                scaleKey: Int((clampedScale * 10).rounded())
            )
        )
    }

    private func zoomedJobKey(
        forPageAt index: Int,
        fitting slotSize: CGSize,
        scale: CGFloat,
        zoomMultiplier: CGFloat
    ) -> ReaderPDFRenderJobKey? {
        guard slotSize.width >= 20, slotSize.height >= 20, zoomMultiplier > 1.05 else {
            return nil
        }
        let baseScale = min(max(scale, 1), 2)
        let longestSlotEdge = max(slotSize.width, slotSize.height)
        // Cap zoomed bitmap long edge (~3600px) so text stays razor-sharp while RAM stays bounded.
        let maxZoomedLongEdgePixels: CGFloat = 3600
        let maxAllowedScale = max(baseScale, maxZoomedLongEdgePixels / longestSlotEdge)
        let targetScale = min(baseScale * zoomMultiplier, maxAllowedScale)
        guard targetScale > baseScale + 0.15 else {
            return nil
        }
        return ReaderPDFRenderJobKey(
            pageIndex: index,
            kind: .zoomed(
                slotWidth: Int(slotSize.width.rounded()),
                slotHeight: Int(slotSize.height.rounded()),
                scaleKey: Int((targetScale * 10).rounded())
            )
        )
    }

    private func memoryKey(for key: ReaderPDFRenderJobKey) -> NSString {
        "\(key.pageIndex)_\(key.kind.cacheKeySuffix)" as NSString
    }

    private func storeInMemory(_ image: UIImage, for key: ReaderPDFRenderJobKey) {
        let cost = Int(image.size.width * image.scale)
            * Int(image.size.height * image.scale)
            * 4
        let ramKey = memoryKey(for: key)
        switch key.kind {
        case .preview:
            previewMemoryCache.setObject(image, forKey: ramKey, cost: cost)
        case .full:
            fullMemoryCache.setObject(image, forKey: ramKey, cost: cost)
        case .zoomed:
            zoomedMemoryCache.setObject(image, forKey: ramKey, cost: cost)
        }
    }

    private func storeTransparentInMemory(_ image: UIImage, for key: ReaderPDFRenderJobKey) {
        let cost = Int(image.size.width * image.scale)
            * Int(image.size.height * image.scale)
            * 4
        let ramKey = memoryKey(for: key)
        switch key.kind {
        case .preview:
            transparentPreviewMemoryCache.setObject(image, forKey: ramKey, cost: cost)
        case .full:
            transparentFullMemoryCache.setObject(image, forKey: ramKey, cost: cost)
        case .zoomed:
            transparentZoomedMemoryCache.setObject(image, forKey: ramKey, cost: cost)
        }
    }

    private static func radiatingPageOrder(
        aroundSpread centerSpread: Int,
        spreadCount: Int,
        pageCount: Int,
        pagesPerSpread: Int
    ) -> [Int] {
        var pages: [Int] = []
        pages.reserveCapacity(pageCount)
        let stride = max(1, pagesPerSpread)

        func appendSpread(_ spread: Int) {
            guard spread >= 0, spread < spreadCount else { return }
            let first = spread * stride
            for offset in 0..<stride {
                let pageIndex = first + offset
                if pageIndex < pageCount {
                    pages.append(pageIndex)
                }
            }
        }

        appendSpread(centerSpread)
        let maxDistance = max(centerSpread, spreadCount - 1 - centerSpread)
        if maxDistance >= 1 {
            for offset in 1...maxDistance {
                appendSpread(centerSpread + offset)
                appendSpread(centerSpread - offset)
            }
        }
        return pages
    }
}
