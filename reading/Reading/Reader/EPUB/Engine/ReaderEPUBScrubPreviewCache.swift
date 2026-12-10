import Foundation
import UIKit

// MARK: - Live EPUB Scrubbing Models & Preview Cache

nonisolated struct ReaderEPUBScrubTarget: Equatable, Sendable {
    let spineIndex: Int
    let localSpreadIndex: Int
    let progression: Double
    let isChapterExact: Bool
}

@MainActor
final class ReaderEPUBScrubPreviewCache {
    struct LayoutKey: Equatable {
        let spreadWidth: Int
        let spreadHeight: Int
        let pageMode: ReaderPageMode
        let fontSize: Int
        let isBackgroundVisible: Bool
    }

    struct Entry {
        let image: UIImage
        let columnCount: Int
    }

    private final class Box: NSObject {
        let entry: Entry
        init(_ entry: Entry) {
            self.entry = entry
        }
    }

    private let cache = NSCache<NSString, Box>()
    private var activeLayoutKey: LayoutKey?

    init() {
        cache.countLimit = 180
        cache.totalCostLimit = 36 * 1024 * 1024
    }

    func invalidateIfLayoutChanged(_ key: LayoutKey) {
        if activeLayoutKey != key {
            cache.removeAllObjects()
            activeLayoutKey = key
        }
    }

    func removeAll() {
        cache.removeAllObjects()
        activeLayoutKey = nil
    }

    func entry(
        forSpineIndex spineIndex: Int,
        localSpreadIndex: Int,
        layoutKey: LayoutKey
    ) -> Entry? {
        guard activeLayoutKey == layoutKey else { return nil }
        return cache.object(forKey: cacheKey(spineIndex: spineIndex, localSpreadIndex: localSpreadIndex))?.entry
    }

    func store(
        image: UIImage,
        columnCount: Int,
        spineIndex: Int,
        localSpreadIndex: Int,
        layoutKey: LayoutKey
    ) {
        invalidateIfLayoutChanged(layoutKey)
        let cost = Int(image.size.width * image.scale) * Int(image.size.height * image.scale) * 4
        cache.setObject(
            Box(Entry(image: image, columnCount: max(1, columnCount))),
            forKey: cacheKey(spineIndex: spineIndex, localSpreadIndex: localSpreadIndex),
            cost: max(1, cost)
        )
    }

    private func cacheKey(spineIndex: Int, localSpreadIndex: Int) -> NSString {
        "\(spineIndex)_\(localSpreadIndex)" as NSString
    }
}
