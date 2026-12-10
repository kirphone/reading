import CoreGraphics
import Foundation

// MARK: - EPUB Typography Defaults

nonisolated enum ReaderEPUBTypography {
    static let minFontSize: Int = 12
    static let maxFontSize: Int = 30
    static let defaultFontSize: Int = 18
    static let userDefaultsKey = "reading.epub.fontSize"

    static func clamped(_ value: Int) -> Int {
        min(max(value, minFontSize), maxFontSize)
    }
}

// MARK: - EPUB Layout Geometry

nonisolated struct ReaderEPUBSpreadGeometry: Equatable, Sendable {
    let pageMode: ReaderPageMode
    let spreadWidth: Int
    let spreadHeight: Int
    let pageWidth: Int
    let paperWidth: Int
    let paperOriginX: Int
    let pageInsetX: Int
    let pageInsetY: Int

    var pagesPerSpread: Int {
        pageMode.pagesPerSpread
    }

    var columnWidth: Int {
        max(60, pageWidth - pageInsetX * 2)
    }

    var columnGap: Int {
        pageInsetX * 2
    }

    var maxMediaHeight: Int {
        max(80, spreadHeight - pageInsetY * 2 - 4)
    }

    var isValid: Bool {
        spreadWidth >= 120 && spreadHeight >= 120 && paperWidth >= 120
    }

    init(containerSize: CGSize, pageMode: ReaderPageMode = .twoPage) {
        self.pageMode = pageMode

        let rawWidth = max(0, containerSize.width - ReaderSpreadMetrics.horizontalPadding * 2)
        let rawHeight = max(0, containerSize.height - ReaderSpreadMetrics.verticalPadding * 2)
        let spreadH = Int(floor(rawHeight))

        switch pageMode {
        case .twoPage:
            // Ensure even integer spread width so each half-page is an exact integer pixel width.
            let halfW = Int(floor(rawWidth / 2))
            let spreadW = halfW * 2

            let insetX = max(14, min(36, Int(floor(Double(halfW) * 0.085))))
            let insetY = max(16, min(32, Int(floor(Double(spreadH) * 0.04))))

            self.spreadWidth = spreadW
            self.spreadHeight = spreadH
            self.pageWidth = halfW
            self.paperWidth = spreadW
            self.paperOriginX = 0
            self.pageInsetX = insetX
            self.pageInsetY = insetY

        case .singlePage:
            // Use the full container width as the paging viewport so intra-chapter page turns
            // slide the entire screen identically to inter-chapter UIPageViewController transitions
            // and the PDF reader, while keeping a centered book-proportioned paper card.
            let fullW = Int(floor(max(0, containerSize.width)))
            let maxPaperW = Int(floor(rawWidth))
            let idealSingleWidth = max(680.0, floor(rawHeight * 0.82))
            let targetPaperW = Int(floor(min(Double(maxPaperW), idealSingleWidth)))
            let outerMarginX = max(0, (fullW - targetPaperW) / 2)
            let paperW = max(0, fullW - outerMarginX * 2)

            let innerInsetX = max(18, min(44, Int(floor(Double(paperW) * 0.08))))
            let insetY = max(16, min(32, Int(floor(Double(spreadH) * 0.04))))

            self.spreadWidth = fullW
            self.spreadHeight = spreadH
            self.pageWidth = fullW
            self.paperWidth = paperW
            self.paperOriginX = outerMarginX
            self.pageInsetX = outerMarginX + innerInsetX
            self.pageInsetY = insetY
        }
    }
}

// MARK: - Pagination Map

nonisolated struct ReaderEPUBPaginationMap: Equatable, Sendable {
    let columnCounts: [Int]
    let pagesPerSpread: Int
    let isExact: Bool

    init(columnCounts: [Int], pagesPerSpread: Int = 2, isExact: Bool) {
        self.columnCounts = columnCounts
        self.pagesPerSpread = max(1, pagesPerSpread)
        self.isExact = isExact
    }

    var chapterCount: Int {
        columnCounts.count
    }

    func spreadCount(forColumnCount columnCount: Int) -> Int {
        max(1, (max(1, columnCount) + pagesPerSpread - 1) / pagesPerSpread)
    }

    func spreadCount(forSpineIndex spineIndex: Int) -> Int {
        guard columnCounts.indices.contains(spineIndex) else { return 1 }
        return spreadCount(forColumnCount: columnCounts[spineIndex])
    }

    var spreadCounts: [Int] {
        columnCounts.map { spreadCount(forColumnCount: $0) }
    }

    var totalPages: Int {
        max(1, columnCounts.reduce(0) { $0 + max(1, $1) })
    }

    var totalSpreads: Int {
        max(1, spreadCounts.reduce(0, +))
    }

    static func estimated(
        for package: ReaderEPUBPackage,
        pagesPerSpread: Int = 2
    ) -> ReaderEPUBPaginationMap {
        let counts = package.spineItems.map { item in
            max(1, Int((Double(item.fileSizeBytes) / 2400.0).rounded()))
        }
        return ReaderEPUBPaginationMap(
            columnCounts: counts,
            pagesPerSpread: pagesPerSpread,
            isExact: false
        )
    }

    func updating(spineIndex: Int, columnCount: Int) -> ReaderEPUBPaginationMap {
        guard columnCounts.indices.contains(spineIndex) else { return self }
        let clamped = max(1, columnCount)
        guard columnCounts[spineIndex] != clamped else { return self }
        var updated = columnCounts
        updated[spineIndex] = clamped
        return ReaderEPUBPaginationMap(
            columnCounts: updated,
            pagesPerSpread: pagesPerSpread,
            isExact: isExact
        )
    }

    func withPagesPerSpread(_ newPagesPerSpread: Int) -> ReaderEPUBPaginationMap {
        let clamped = max(1, newPagesPerSpread)
        guard pagesPerSpread != clamped else { return self }
        return ReaderEPUBPaginationMap(
            columnCounts: columnCounts,
            pagesPerSpread: clamped,
            isExact: false
        )
    }

    func globalPageIndex(spineIndex: Int, localColumnIndex: Int) -> Int {
        guard !columnCounts.isEmpty else { return 0 }
        let clampedSpine = min(max(0, spineIndex), columnCounts.count - 1)
        var offset = 0
        for idx in 0..<clampedSpine {
            offset += max(1, columnCounts[idx])
        }
        let maxLocalCol = max(0, columnCounts[clampedSpine] - 1)
        return offset + min(max(0, localColumnIndex), maxLocalCol)
    }

    func localColumnIndex(
        for item: EPUBTOCItem,
        fragmentColumnsBySpine: [Int: [String: Int]]
    ) -> Int? {
        guard let spineIndex = item.spineIndex,
              columnCounts.indices.contains(spineIndex) else {
            return nil
        }
        let maxLocalCol = max(0, columnCounts[spineIndex] - 1)
        if let fragment = item.fragment,
           let measuredColumn = fragmentColumnsBySpine[spineIndex]?[fragment] {
            return min(max(0, measuredColumn), maxLocalCol)
        }
        return 0
    }

    func globalPageIndex(
        for item: EPUBTOCItem,
        fragmentColumnsBySpine: [Int: [String: Int]]
    ) -> Int? {
        guard let spineIndex = item.spineIndex,
              let localColumn = localColumnIndex(for: item, fragmentColumnsBySpine: fragmentColumnsBySpine) else {
            return nil
        }
        return globalPageIndex(spineIndex: spineIndex, localColumnIndex: localColumn)
    }

    func globalSpreadIndex(spineIndex: Int, localSpreadIndex: Int) -> Int {
        guard !columnCounts.isEmpty else { return 0 }
        let clampedSpine = min(max(0, spineIndex), columnCounts.count - 1)
        var offset = 0
        for idx in 0..<clampedSpine {
            offset += spreadCount(forColumnCount: columnCounts[idx])
        }
        let chapterSpreads = spreadCount(forColumnCount: columnCounts[clampedSpine])
        return offset + min(max(0, localSpreadIndex), chapterSpreads - 1)
    }

    func pageIndices(
        forSpineIndex spineIndex: Int,
        localSpreadIndex: Int
    ) -> (left: Int, right: Int?) {
        guard columnCounts.indices.contains(spineIndex) else {
            return (0, nil)
        }
        let chapterCols = max(1, columnCounts[spineIndex])
        let chapterSpreads = spreadCount(forColumnCount: chapterCols)
        let clampedSpread = min(max(0, localSpreadIndex), chapterSpreads - 1)
        let leftLocal = min(clampedSpread * pagesPerSpread, chapterCols - 1)
        let leftGlobal = globalPageIndex(spineIndex: spineIndex, localColumnIndex: leftLocal)
        guard pagesPerSpread >= 2 else {
            return (leftGlobal, nil)
        }
        let rightLocal = clampedSpread * pagesPerSpread + 1
        let rightGlobal = rightLocal < chapterCols
            ? globalPageIndex(spineIndex: spineIndex, localColumnIndex: rightLocal)
            : nil
        return (leftGlobal, rightGlobal)
    }

    func target(forGlobalSpreadIndex targetGlobalSpread: Int) -> (spineIndex: Int, localSpreadIndex: Int, progression: Double) {
        guard !columnCounts.isEmpty else {
            return (0, 0, 0)
        }
        let clampedTarget = min(max(0, targetGlobalSpread), totalSpreads - 1)
        var cursor = 0
        for spineIndex in columnCounts.indices {
            let chapterSpreads = spreadCount(forColumnCount: columnCounts[spineIndex])
            if clampedTarget < cursor + chapterSpreads {
                let localSpread = clampedTarget - cursor
                let progression = chapterSpreads > 1
                    ? Double(localSpread) / Double(chapterSpreads - 1)
                    : 0.0
                return (spineIndex, localSpread, progression)
            }
            cursor += chapterSpreads
        }
        let lastSpine = columnCounts.count - 1
        let lastChapterSpreads = spreadCount(forColumnCount: columnCounts[lastSpine])
        return (lastSpine, max(0, lastChapterSpreads - 1), 1.0)
    }

    func location(forGlobalPageIndex targetPage: Int) -> EPUBLocation {
        guard !columnCounts.isEmpty else {
            return EPUBLocation(spineIndex: 0, progression: 0)
        }
        let clampedPage = min(max(0, targetPage), totalPages - 1)
        var cursor = 0
        for spineIndex in columnCounts.indices {
            let chapterCols = max(1, columnCounts[spineIndex])
            if clampedPage < cursor + chapterCols {
                let localCol = clampedPage - cursor
                let chapterSpreads = spreadCount(forColumnCount: chapterCols)
                let localSpread = localCol / pagesPerSpread
                let progression = chapterSpreads > 1
                    ? Double(localSpread) / Double(chapterSpreads - 1)
                    : 0.0
                return EPUBLocation(spineIndex: spineIndex, progression: progression)
            }
            cursor += chapterCols
        }
        return EPUBLocation(spineIndex: columnCounts.count - 1, progression: 1.0)
    }
}
