import Foundation
import SwiftUI

extension EPUBReaderView {
    // MARK: - Derived Position & Remaining Pages

    var displayedPagePair: (left: Int, right: Int?)? {
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else { return nil }
        if isScrubbingPage {
            let target = paginationMap.target(forGlobalSpreadIndex: currentGlobalSpreadIndex)
            return paginationMap.pageIndices(
                forSpineIndex: target.spineIndex,
                localSpreadIndex: target.localSpreadIndex
            )
        }
        return paginationMap.pageIndices(
            forSpineIndex: currentSpineIndex,
            localSpreadIndex: currentLocalSpreadIndex
        )
    }

    var currentLeftPageIndex: Int? {
        displayedPagePair?.left
    }

    var currentRightPageIndex: Int? {
        displayedPagePair?.right
    }

    var currentProgressionInChapter: Double {
        guard paginationMap.columnCounts.indices.contains(currentSpineIndex) else { return 0 }
        let spreadsInChapter = paginationMap.spreadCount(forSpineIndex: currentSpineIndex)
        guard spreadsInChapter > 1 else { return 0 }
        return min(max(Double(currentLocalSpreadIndex) / Double(spreadsInChapter - 1), 0), 1)
    }

    var currentLocation: EPUBLocation {
        EPUBLocation(
            spineIndex: currentSpineIndex,
            progression: currentProgressionInChapter
        )
    }

    var displayedLocation: EPUBLocation {
        if isScrubbingPage, paginationMap.chapterCount > 0 {
            let target = paginationMap.target(forGlobalSpreadIndex: currentGlobalSpreadIndex)
            return EPUBLocation(
                spineIndex: target.spineIndex,
                progression: target.progression
            )
        }
        return currentLocation
    }

    var remainingPagesText: ReaderRemainingPagesText? {
        guard let package = loadedPackage,
              totalPages > 0,
              let pair = displayedPagePair else {
            return nil
        }

        let chapterStartPages: [Int] = package.tableOfContents.compactMap { item in
            paginationMap.globalPageIndex(
                for: item,
                fragmentColumnsBySpine: measuredFragmentColumnsBySpine
            )
        }
        let chapterRemaining = ReaderRemainingPages.remainingPages(
            currentLeftPageIndex: pair.left,
            totalPages: totalPages,
            sectionStartPages: chapterStartPages
        )
        let partRemaining = ReaderRemainingPages.remainingPages(
            currentLeftPageIndex: pair.left,
            totalPages: totalPages,
            sectionStartPages: bookParts.map { resolvedGlobalPageIndex(for: $0) }
        )

        return ReaderRemainingPages.formattedText(
            chapterRemainingPages: chapterRemaining,
            partRemainingPages: partRemaining
        )
    }

    func resolvedSavedLocation(for kind: ReaderSavedPageKind) -> EPUBLocation? {
        let savedLocation: EPUBLocation?
        let savedPageIndex: Int?
        switch kind {
        case .tableOfContents:
            savedLocation = savedTableOfContentsLocation
            savedPageIndex = savedTableOfContentsPageIndex
        case .notes:
            savedLocation = savedNotesLocation
            savedPageIndex = savedNotesPageIndex
        }
        if let savedLocation {
            return savedLocation
        }
        if let savedPageIndex, paginationMap.chapterCount > 0 {
            return paginationMap.location(forGlobalPageIndex: savedPageIndex)
        }
        return nil
    }

    func resolvedGlobalPageIndex(for location: EPUBLocation) -> Int {
        guard paginationMap.columnCounts.indices.contains(location.spineIndex) else {
            return 0
        }
        if let fragment = location.fragment,
           let measuredColumn = measuredFragmentColumnsBySpine[location.spineIndex]?[fragment] {
            return paginationMap.globalPageIndex(
                spineIndex: location.spineIndex,
                localColumnIndex: measuredColumn
            )
        }
        let chapterCols = max(1, paginationMap.columnCounts[location.spineIndex])
        let localCol = chapterCols > 1
            ? Int((min(max(location.progression, 0), 1) * Double(chapterCols - 1)).rounded())
            : 0
        return paginationMap.globalPageIndex(
            spineIndex: location.spineIndex,
            localColumnIndex: localCol
        )
    }

    func resolvedGlobalPageIndex(for part: BookPart) -> Int {
        if let loc = part.epubLocation,
           paginationMap.columnCounts.indices.contains(loc.spineIndex) {
            return resolvedGlobalPageIndex(for: loc)
        }
        return min(max(0, part.pageIndex), max(0, totalPages - 1))
    }

    // MARK: - Loading & Pagination

    func loadDocument() async {
        bridge.cancelScrubbing()
        paginator.setPaused(false)
        paginator.cancel()
        loadState = .loading
        activeGeometry = nil
        lastPaginatedFontSize = nil
        measuredSpineIndices = []
        measuredFragmentColumnsBySpine = [:]
        isChromeVisible = false
        activeOverlay = nil
        dismissTransientControls()
        linkReturnTarget = nil

        guard let fileURL,
              FileManager.default.fileExists(atPath: fileURL.path),
              let package = await ReaderEPUBPackage.load(from: fileURL),
              !Task.isCancelled else {
            if !Task.isCancelled {
                loadState = .failed
                isChromeVisible = true
            }
            return
        }

        let initialMap = ReaderEPUBPaginationMap.estimated(
            for: package,
            pagesPerSpread: pageMode.pagesPerSpread
        )
        paginationMap = initialMap

        let startLocation: EPUBLocation
        if let initialEPUBLocation {
            let clampedSpine = min(max(0, initialEPUBLocation.spineIndex), package.spineItems.count - 1)
            startLocation = EPUBLocation(
                spineIndex: clampedSpine,
                progression: initialEPUBLocation.progression,
                fragment: initialEPUBLocation.fragment
            )
        } else if initialPageIndex > 0 {
            startLocation = initialMap.location(forGlobalPageIndex: initialPageIndex)
        } else {
            startLocation = EPUBLocation(spineIndex: 0, progression: 0)
        }

        currentSpineIndex = startLocation.spineIndex
        currentLocalSpreadIndex = 0
        currentGlobalSpreadIndex = initialMap.globalSpreadIndex(
            spineIndex: startLocation.spineIndex,
            localSpreadIndex: 0
        )
        navigationCommand = ReaderEPUBNavigationCommand(
            location: startLocation,
            preferredLocalSpread: nil
        )
        loadState = .loaded(package: package)
    }

    func handleGeometryChanged(
        _ newGeometry: ReaderEPUBSpreadGeometry,
        package: ReaderEPUBPackage
    ) {
        guard newGeometry.isValid else { return }
        let hadPreviousGeometry = activeGeometry != nil
        let geometryChanged = activeGeometry != newGeometry
        let fontChanged = lastPaginatedFontSize != currentFontSize
        guard geometryChanged || fontChanged else { return }
        if hadPreviousGeometry {
            measuredSpineIndices = []
            measuredFragmentColumnsBySpine = [:]
        }
        activeGeometry = newGeometry
        startBackgroundPagination(
            for: package,
            geometry: newGeometry,
            fontSize: currentFontSize
        )
    }

    func repaginateForCurrentFontSizeIfNeeded() {
        guard let package = loadedPackage,
              let geometry = activeGeometry,
              geometry.isValid,
              lastPaginatedFontSize != currentFontSize else {
            return
        }
        measuredSpineIndices = []
        measuredFragmentColumnsBySpine = [:]
        startBackgroundPagination(
            for: package,
            geometry: geometry,
            fontSize: currentFontSize
        )
    }

    func startBackgroundPagination(
        for package: ReaderEPUBPackage,
        geometry: ReaderEPUBSpreadGeometry,
        fontSize: Int
    ) {
        lastPaginatedFontSize = fontSize
        paginationMap = paginationMap.withPagesPerSpread(geometry.pagesPerSpread)
        paginator.start(
            package: package,
            geometry: geometry,
            fontSize: fontSize,
            onChapterMeasured: { spineIndex, columnCount, fragmentColumns in
                measuredSpineIndices.insert(spineIndex)
                if !fragmentColumns.isEmpty {
                    measuredFragmentColumnsBySpine[spineIndex] = fragmentColumns
                }
                paginationMap = paginationMap.updating(spineIndex: spineIndex, columnCount: columnCount)
                if !isScrubbingPage {
                    currentGlobalSpreadIndex = paginationMap.globalSpreadIndex(
                        spineIndex: currentSpineIndex,
                        localSpreadIndex: currentLocalSpreadIndex
                    )
                }
            },
            onComplete: { exactCounts, allFragmentColumnsBySpine, isExact in
                if isExact {
                    measuredSpineIndices = Set(exactCounts.indices)
                }
                for (spineIndex, fragmentColumns) in allFragmentColumnsBySpine where !fragmentColumns.isEmpty {
                    measuredFragmentColumnsBySpine[spineIndex] = fragmentColumns
                }
                let mergedCounts: [Int]
                if isExact {
                    mergedCounts = exactCounts
                } else {
                    mergedCounts = exactCounts.indices.map { idx in
                        if measuredSpineIndices.contains(idx),
                           paginationMap.columnCounts.indices.contains(idx) {
                            return paginationMap.columnCounts[idx]
                        }
                        return exactCounts[idx]
                    }
                }
                paginationMap = ReaderEPUBPaginationMap(
                    columnCounts: mergedCounts,
                    pagesPerSpread: geometry.pagesPerSpread,
                    isExact: isExact
                )
                if !isScrubbingPage {
                    currentGlobalSpreadIndex = paginationMap.globalSpreadIndex(
                        spineIndex: currentSpineIndex,
                        localSpreadIndex: currentLocalSpreadIndex
                    )
                }
            }
        )
    }

    func handlePositionChanged(
        spineIndex: Int,
        localSpreadIndex: Int,
        columnCount: Int
    ) {
        measuredSpineIndices.insert(spineIndex)
        paginationMap = paginationMap.updating(spineIndex: spineIndex, columnCount: columnCount)
        currentSpineIndex = spineIndex
        currentLocalSpreadIndex = localSpreadIndex

        if !isScrubbingPage {
            currentGlobalSpreadIndex = paginationMap.globalSpreadIndex(
                spineIndex: spineIndex,
                localSpreadIndex: localSpreadIndex
            )
            persistCurrentPosition()
        }
    }

    func handleFragmentColumnsMeasured(spineIndex: Int, columns: [String: Int]) {
        if columns.isEmpty {
            measuredFragmentColumnsBySpine.removeValue(forKey: spineIndex)
        } else if measuredFragmentColumnsBySpine[spineIndex] != columns {
            measuredFragmentColumnsBySpine[spineIndex] = columns
        }
    }

    // MARK: - Scrubbing & Navigation

    private func isSpineMeasured(_ spineIndex: Int) -> Bool {
        paginationMap.isExact || measuredSpineIndices.contains(spineIndex)
    }

    private func scrubTarget(forGlobalSpreadIndex globalSpreadIndex: Int) -> ReaderEPUBScrubTarget {
        let target = paginationMap.target(forGlobalSpreadIndex: globalSpreadIndex)
        return ReaderEPUBScrubTarget(
            spineIndex: target.spineIndex,
            localSpreadIndex: target.localSpreadIndex,
            progression: target.progression,
            isChapterExact: isSpineMeasured(target.spineIndex)
        )
    }

    func beginLiveScrubbing() {
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else { return }
        paginator.setPaused(true)
        bridge.beginScrubbing(target: scrubTarget(forGlobalSpreadIndex: currentGlobalSpreadIndex))
    }

    func updateLiveScrubbing(forGlobalSpreadIndex globalSpreadIndex: Int) {
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else { return }
        bridge.updateScrubTarget(scrubTarget(forGlobalSpreadIndex: globalSpreadIndex))
    }

    func commitScrubberPosition() {
        paginator.setPaused(false)
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else {
            bridge.cancelScrubbing()
            return
        }
        let target = scrubTarget(forGlobalSpreadIndex: currentGlobalSpreadIndex)
        if bridge.endScrubbing(commitTarget: target) {
            return
        }
        let destination = EPUBLocation(
            spineIndex: target.spineIndex,
            progression: target.progression
        )
        let preferredSpread: Int? = target.isChapterExact ? target.localSpreadIndex : nil
        jumpToLocation(destination, preferredLocalSpread: preferredSpread)
    }

    func jumpToLocation(
        _ location: EPUBLocation,
        preferredLocalSpread: Int?
    ) {
        guard let package = loadedPackage else { return }
        let clampedSpine = min(max(0, location.spineIndex), package.spineItems.count - 1)
        let clampedLocation = EPUBLocation(
            spineIndex: clampedSpine,
            progression: location.progression,
            fragment: location.fragment
        )
        currentSpineIndex = clampedSpine
        let resolvedLocalSpread: Int
        if let preferredLocalSpread {
            resolvedLocalSpread = preferredLocalSpread
        } else {
            let spreadsInChapter = paginationMap.spreadCount(forSpineIndex: clampedSpine)
            let clampedProgression = min(max(location.progression, 0), 1)
            resolvedLocalSpread = spreadsInChapter > 1
                ? min(spreadsInChapter - 1, Int((clampedProgression * Double(spreadsInChapter - 1)).rounded()))
                : 0
        }
        currentLocalSpreadIndex = resolvedLocalSpread
        currentGlobalSpreadIndex = paginationMap.globalSpreadIndex(
            spineIndex: clampedSpine,
            localSpreadIndex: resolvedLocalSpread
        )
        navigationCommand = ReaderEPUBNavigationCommand(
            location: clampedLocation,
            preferredLocalSpread: preferredLocalSpread
        )
        persistCurrentPosition()
    }
}
