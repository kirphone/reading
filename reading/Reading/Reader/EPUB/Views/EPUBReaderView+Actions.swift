import Foundation
import SwiftUI

extension EPUBReaderView {
    // MARK: - Chrome & Interactions

    func dismissTransientControls() {
        isPageScrubberVisible = false
        isScrubbingPage = false
        isBackgroundOpacityScrubberVisible = false
        isFontSizeScrubberVisible = false
        isScrubbingFontSize = false
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isAddPartListPopoverMode = false
        isBackgroundPopoverVisible = false
    }

    func handleStartDragging() {
        if isChromeVisible {
            withAnimation(.easeInOut(duration: 0.2)) {
                isChromeVisible = false
            }
        }
    }

    func handlePageTap() {
        if isTableOfContentsSavePopoverVisible {
            isTableOfContentsSavePopoverVisible = false
            return
        }

        if isNotesSavePopoverVisible {
            isNotesSavePopoverVisible = false
            return
        }

        if isAddPartPopoverVisible {
            isAddPartPopoverVisible = false
            return
        }

        if isBackgroundPopoverVisible {
            isBackgroundPopoverVisible = false
            return
        }

        if isBackgroundOpacityScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isBackgroundOpacityScrubberVisible = false
            }
            return
        }

        if isFontSizeScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isFontSizeScrubberVisible = false
                isScrubbingFontSize = false
            }
            return
        }

        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
            return
        }

        withAnimation(.easeInOut(duration: 0.22)) {
            isChromeVisible.toggle()
        }
    }

    func togglePageMode() {
        guard canInteractWithDocument else { return }
        dismissTransientControls()

        let nextMode = pageMode.toggled
        storedPageModeRawValue = nextMode.rawValue
        measuredSpineIndices = []
        measuredFragmentColumnsBySpine = [:]
        paginationMap = paginationMap.withPagesPerSpread(nextMode.pagesPerSpread)
    }

    func toggleFontSizeScrubber() {
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        isPageScrubberVisible = false
        isScrubbingPage = false
        withAnimation(.snappy(duration: 0.22)) {
            isFontSizeScrubberVisible.toggle()
            if !isFontSizeScrubberVisible {
                isScrubbingFontSize = false
            }
        }
    }

    func togglePageScrubber() {
        guard spreadCount > 0 else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        isFontSizeScrubberVisible = false
        isScrubbingFontSize = false
        withAnimation(.snappy(duration: 0.22)) {
            isPageScrubberVisible.toggle()
            if !isPageScrubberVisible {
                isScrubbingPage = false
            }
        }
    }

    func handleBackgroundButtonTap() {
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isFontSizeScrubberVisible = false
        isScrubbingFontSize = false

        if hasAnyBackgroundForCurrentSpread {
            isBackgroundPopoverVisible = false
            isPageScrubberVisible = false
            isScrubbingPage = false
            withAnimation(.snappy(duration: 0.22)) {
                isBackgroundOpacityScrubberVisible.toggle()
            }
        } else {
            isBackgroundOpacityScrubberVisible = false
            if isPageScrubberVisible {
                withAnimation(.snappy(duration: 0.2)) {
                    isPageScrubberVisible = false
                    isScrubbingPage = false
                }
            }
            if activePart != nil {
                isBackgroundPopoverVisible = true
            } else {
                activeBackgroundPickerScope = .book(bookID: bookID)
            }
        }
    }

    func showBackgroundPopover() {
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        if isBackgroundOpacityScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isBackgroundOpacityScrubberVisible = false
            }
        }
        if isFontSizeScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isFontSizeScrubberVisible = false
                isScrubbingFontSize = false
            }
        }
        isBackgroundPopoverVisible = true
    }

    func selectBookBackground() {
        isBackgroundPopoverVisible = false
        activeBackgroundPickerScope = .book(bookID: bookID)
    }

    func selectCurrentPartBackground() {
        isBackgroundPopoverVisible = false
        if let activePart {
            activeBackgroundPickerScope = .part(bookID: bookID, partID: activePart.id)
        } else {
            activeBackgroundPickerScope = .book(bookID: bookID)
        }
    }

    func resetCurrentBackground() {
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        if let activePart, hasActivePartSpecificBackground {
            backgroundStore?.clearBackground(for: .part(bookID: bookID, partID: activePart.id))
        } else {
            backgroundStore?.clearBackground(for: .book(bookID: bookID))
        }
    }

    func showSavedPageSavePopover(for kind: ReaderSavedPageKind) {
        guard canInteractWithDocument else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isAddPartPopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        isFontSizeScrubberVisible = false
        isScrubbingFontSize = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        switch kind {
        case .tableOfContents:
            isTableOfContentsSavePopoverVisible = true
        case .notes:
            isNotesSavePopoverVisible = true
        }
    }

    func saveCurrentPage(as kind: ReaderSavedPageKind) {
        defer {
            switch kind {
            case .tableOfContents:
                isTableOfContentsSavePopoverVisible = false
            case .notes:
                isNotesSavePopoverVisible = false
            }
        }
        guard canInteractWithDocument else { return }
        saveLocation(currentLocation, pageIndex: currentLeftPageIndex ?? 0, as: kind)
    }

    func saveLocation(
        _ location: EPUBLocation,
        pageIndex: Int? = nil,
        as kind: ReaderSavedPageKind
    ) {
        let resolvedPageIndex = pageIndex ?? resolvedGlobalPageIndex(for: location)
        switch kind {
        case .tableOfContents:
            savedTableOfContentsLocation = location
            savedTableOfContentsPageIndex = resolvedPageIndex
            onTableOfContentsLocationChanged(location, resolvedPageIndex)
        case .notes:
            savedNotesLocation = location
            savedNotesPageIndex = resolvedPageIndex
            onNotesLocationChanged(location, resolvedPageIndex)
        }
    }

    func clearSavedTableOfContents() {
        isTableOfContentsSavePopoverVisible = false
        savedTableOfContentsLocation = nil
        savedTableOfContentsPageIndex = nil
        onClearTableOfContents()
    }

    func showAddPartPopover() {
        guard canInteractWithDocument else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        isFontSizeScrubberVisible = false
        isScrubbingFontSize = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        isAddPartListPopoverMode = false
        isAddPartPopoverVisible = true
    }

    func showPartsListActionPopover() {
        guard canInteractWithDocument else { return }
        isTableOfContentsSavePopoverVisible = false
        isNotesSavePopoverVisible = false
        isBackgroundPopoverVisible = false
        isBackgroundOpacityScrubberVisible = false
        isFontSizeScrubberVisible = false
        isScrubbingFontSize = false
        if isPageScrubberVisible {
            withAnimation(.snappy(duration: 0.2)) {
                isPageScrubberVisible = false
                isScrubbingPage = false
            }
        }
        isAddPartListPopoverMode = true
        isAddPartPopoverVisible = true
    }

    func openPartsListOverlay() {
        guard canInteractWithDocument else {
            isAddPartPopoverVisible = false
            return
        }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .partsList
        }
    }

    func openImportPartsOverlay() {
        guard canInteractWithDocument, hasBuiltInTableOfContents else {
            return
        }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .importParts
        }
    }

    func handleInternalLinkActivated(
        sourceLocation: EPUBLocation,
        sourceLocalSpread: Int,
        targetLocation: EPUBLocation
    ) {
        linkReturnTarget = LinkReturnTarget(
            location: sourceLocation,
            localSpreadIndex: sourceLocalSpread,
            fontSize: currentFontSize,
            pageMode: pageMode
        )
        jumpToLocation(
            targetLocation,
            preferredLocalSpread: targetLocation.fragment == nil ? 0 : nil
        )
    }

    func returnToLinkOrigin() {
        guard let target = linkReturnTarget else { return }
        dismissTransientControls()
        let preferredSpread = (target.fontSize == currentFontSize && target.pageMode == pageMode)
            ? target.localSpreadIndex
            : nil
        jumpToLocation(target.location, preferredLocalSpread: preferredSpread)
    }

    func addPartForCurrentSpread(title: String, pageIndex: Int) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, canInteractWithDocument else {
            isAddPartPopoverVisible = false
            return
        }

        let isRightPage = (currentRightPageIndex != nil && pageIndex == currentRightPageIndex)
        let partLocation = bridge.currentPartLocation(isRightPage: isRightPage) ?? currentLocation
        let clampedPageIndex = min(max(0, pageIndex), max(0, totalPages - 1))
        isAddPartPopoverVisible = false

        Task {
            let snapshot = await bridge.snapshotHalfPage(isRightPage: isRightPage)
            onAddPart(trimmedTitle, clampedPageIndex, partLocation, snapshot)
        }
    }

    func openTableOfContentsOverlay() {
        guard canInteractWithDocument else { return }
        guard hasBuiltInTableOfContents || hasSavedTableOfContents else { return }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .tableOfContents
        }
    }

    func openNotesOverlay() {
        guard canInteractWithDocument, hasSavedNotes else { return }
        dismissTransientControls()
        withAnimation(.snappy(duration: 0.22)) {
            activeOverlay = .notes
        }
    }

    func closeActiveOverlay() {
        withAnimation(.snappy(duration: 0.2)) {
            activeOverlay = nil
        }
    }

    func closeReader() {
        dismissTransientControls()
        activeOverlay = nil
        bridge.cancelScrubbing()
        paginator.setPaused(false)
        paginator.cancel()
        persistCurrentPosition()
        dismiss()
    }

    func persistCurrentPosition() {
        guard loadedPackage != nil, paginationMap.chapterCount > 0 else { return }
        let pageIndex = currentLeftPageIndex ?? 0
        onLocationChanged(currentLocation, pageIndex)
    }
}
